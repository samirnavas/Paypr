import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_sheet.dart';
import 'widgets/ledger_date_filter.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_icon_surface_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_search_field.dart';
import '../../core/widgets/spring_morphing_fab.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/local/database.dart';
import '../../data/local/ledger_entry_balance.dart';
import '../../data/models/party_model.dart';
import '../../data/models/transaction_model.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/voucher_providers.dart';
import 'add_entry_bottom_sheet.dart';
import 'manual_journal_screen.dart';
import 'voucher_composer_screen.dart';
import 'transaction_type_sheet.dart';
import 'widgets/ledger_transaction_detail_sheet.dart';
import 'widgets/ledger_transaction_tile.dart';
import 'widgets/party_transaction_voucher_sheet.dart';

typedef _ActivityRow = ({Party party, LedgerEntry entry, bool archived});
typedef _ActivityFilter = ({
  int limit,
  bool includeVoids,
  String? partyId,
  EntryType? type,
  DateTime? start,
  DateTime? end,
  String search,
});

final ledgerActivityProvider = StreamProvider.autoDispose<List<_ActivityRow>>((
  ref,
) {
  final company = ref.watch(activeCompanyProvider);
  if (!company.isLedger) return Stream.value(const []);
  return _watchActivity(ref.watch(appDatabaseProvider), company.id, const (
    limit: 5,
    includeVoids: false,
    partyId: null,
    type: null,
    start: null,
    end: null,
    search: '',
  ));
});

final ledgerActivityPageProvider = StreamProvider.autoDispose
    .family<List<_ActivityRow>, _ActivityFilter>((ref, filter) {
      final company = ref.watch(activeCompanyProvider);
      if (!company.isLedger) return Stream.value(const []);
      final db = ref.watch(appDatabaseProvider);
      return _watchActivity(db, company.id, filter);
    });

Stream<List<_ActivityRow>> _watchActivity(
  AppDatabase db,
  String companyId,
  _ActivityFilter filter,
) {
  return db
      .customSelect(
        '''
    WITH visible AS (
      SELECT e.*, SUM(CASE WHEN e.is_voided THEN 0
          WHEN e.type = 'gave' THEN e.amount_in_cents ELSE -e.amount_in_cents END)
        OVER (PARTITION BY e.party_id ORDER BY e.date, e.created_at, e.id)
        AS running_balance
      FROM ledger_entries e
      WHERE e.company_id = ? AND NOT e.is_deleted
        AND NOT EXISTS (
          SELECT 1 FROM ledger_entries original
          WHERE original.id = CASE
            WHEN substr(e.note, 1, 24) = 'Reversal: Voided entry #'
              THEN substr(e.note, 25)
            WHEN substr(e.note, 1, 22) = 'Offset: Voided entry #' THEN
              CASE WHEN instr(substr(e.note, 23), ' (') > 0 AND substr(e.note, -1) = ')'
                THEN substr(e.note, 23, instr(substr(e.note, 23), ' (') - 1)
                ELSE substr(e.note, 23) END
            END
            AND instr(original.id, ' ') = 0
            AND original.company_id = e.company_id
            AND original.party_id = e.party_id
            AND (original.is_voided OR original.is_deleted)
            AND original.type <> e.type
            AND original.amount_in_cents = e.amount_in_cents
        )
    )
    SELECT visible.*, p.name AS party_name, p.phone_number AS party_phone,
      p.type AS party_type, p.net_balance_in_cents AS party_balance,
      p.last_updated AS party_updated, p.is_deleted AS archived
    FROM visible JOIN parties p ON visible.party_id = p.id AND p.company_id = visible.company_id
    WHERE ${filter.includeVoids ? '1 = 1' : 'NOT visible.is_voided'}
      ${filter.partyId == null ? '' : 'AND visible.party_id = ?'}
      ${filter.type == null ? '' : 'AND visible.type = ?'}
      ${filter.start == null ? '' : 'AND visible.date >= ?'}
      ${filter.end == null ? '' : 'AND visible.date < ?'}
      ${filter.search.isEmpty ? '' : "AND (instr(lower(p.name), ?) > 0 OR instr(lower(coalesce(visible.note, '')), ?) > 0)"}
    ORDER BY visible.date DESC, visible.created_at DESC, visible.id DESC
    LIMIT ?
    ''',
        variables: [
          Variable.withString(companyId),
          if (filter.partyId != null) Variable.withString(filter.partyId!),
          if (filter.type != null) Variable.withString(filter.type!.name),
          if (filter.start != null) Variable.withDateTime(filter.start!),
          if (filter.end != null) Variable.withDateTime(filter.end!),
          if (filter.search.isNotEmpty) ...[
            Variable.withString(filter.search),
            Variable.withString(filter.search),
          ],
          Variable.withInt(filter.limit),
        ],
        readsFrom: {db.ledgerEntries, db.parties, db.journalLines, db.journals},
      )
      .watch()
      .asyncMap((result) async {
        final canonical = await hasLedgerWorkspace(db, companyId);
        final postings = canonical
            ? await readLedgerPartyPostings(
                db,
                companyId,
                partyId: filter.partyId,
              )
            : const <LedgerPartyPosting>[];
        final running = ledgerRunningBalances(postings);
        final projected = ledgerEntryPostings(postings);
        final balances = <String, int>{};
        for (final posting in postings) {
          balances[posting.party] = running[(posting.party, posting.journal)]!;
        }
        return result.map((item) {
          final row = db.ledgerEntries.map(item.data);
          final posting = projected[(row.partyId, row.id)];
          return (
            archived: item.read<bool>('archived'),
            party: Party(
              id: row.partyId,
              name: item.read<String>('party_name'),
              phoneNumber: item.read<String>('party_phone'),
              type: PartyType.values.byName(item.read<String>('party_type')),
              netBalanceInCents: canonical
                  ? balances[row.partyId] ?? 0
                  : item.read<int>('party_balance'),
              lastUpdated: item.read<DateTime>('party_updated'),
            ),
            entry: LedgerEntry(
              id: row.id,
              partyId: row.partyId,
              type: posting == null
                  ? row.type
                  : posting.delta > 0
                  ? EntryType.gave
                  : EntryType.got,
              amountInCents: posting?.delta.abs() ?? row.amountInCents,
              date: row.date,
              note: row.note,
              paymentMethod: LedgerPaymentMethod.fromName(row.paymentMethod),
              kind: row.entryKind,
              receiptPhotoUrl: row.receiptPhotoUrl,
              isVoided: row.isVoided,
              runningBalanceInCents: canonical
                  ? running[(row.partyId, posting?.journal)]
                  : item.read<int>('running_balance'),
            ),
          );
        }).toList();
      });
}

final _transactionParties = StreamProvider.autoDispose<Map<String, String>>((
  ref,
) {
  final company = ref.watch(activeCompanyProvider);
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.parties)
    ..where((p) => p.companyId.equals(company.id))
    ..orderBy([(p) => OrderingTerm.asc(p.name)]);
  return query.watch().map((rows) => {for (final p in rows) p.id: p.name});
});

Future<void> openLedgerTransaction(
  BuildContext context,
  WidgetRef ref, {
  Party? party,
}) async {
  final companyId = ref.read(activeCompanyIdProvider);
  final type = await showTransactionTypeSheet(context);
  if (party != null &&
      (type == VoucherType.contra || type == VoucherType.journal)) {
    return;
  }
  if (type == null ||
      !context.mounted ||
      ref.read(activeCompanyIdProvider) != companyId) {
    return;
  }
  await openAdaptiveContextualPage<void>(
    context,
    builder: (_) => type == VoucherType.journal
        ? const ManualJournalScreen()
        : VoucherComposerScreen(initialType: type, initialPartyId: party?.id),
  );
}

void _entrySheet(BuildContext context, Party party, [LedgerEntry? entry]) {
  showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => AddEntryBottomSheet(
      partyId: party.id,
      partyName: party.name,
      initialType:
          entry?.type ??
          (party.type == PartyType.customer ? EntryType.got : EntryType.gave),
      entryToEdit: entry,
    ),
  );
}

Future<void> showArchivedLedgerParties(
  BuildContext context,
  WidgetRef ref,
) async {
  final repo = ref.read(driftLedgerRepositoryProvider);
  final company = ref.read(activeCompanyProvider);
  try {
    final parties = await repo.getParties(archived: true);
    if (!context.mounted || ref.read(activeCompanyProvider).id != company.id) {
      return;
    }
    await showAdaptiveSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => FractionallySizedBox(
        heightFactor: 0.8,
        child: Column(
          children: [
            Text(
              'Archived entities',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            Expanded(
              child: parties.isEmpty
                  ? const Center(child: Text('No archived entities'))
                  : ListView.builder(
                      itemCount: parties.length,
                      itemBuilder: (context, index) {
                        final party = parties[index];
                        return ListTile(
                          title: Text(party.name),
                          subtitle: party.phoneNumber.isEmpty
                              ? null
                              : Text(party.phoneNumber),
                          trailing: TextButton(
                            onPressed: () async {
                              try {
                                await repo.restoreParty(party.id);
                                if (sheetContext.mounted) {
                                  Navigator.of(sheetContext).pop();
                                }
                              } catch (_) {
                                if (sheetContext.mounted) {
                                  ScaffoldMessenger.of(
                                    sheetContext,
                                  ).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not restore the party.',
                                      ),
                                    ),
                                  );
                                }
                              }
                            },
                            child: const Text('Restore'),
                          ),
                          onTap: () => showAdaptiveSheet<void>(
                            context: sheetContext,
                            useSafeArea: true,
                            isScrollControlled: true,
                            showDragHandle: true,
                            builder: (_) => FractionallySizedBox(
                              heightFactor: 0.8,
                              child: FutureBuilder<List<LedgerEntry>>(
                                future: repo.getEntriesForParty(party.id),
                                builder: (_, snapshot) {
                                  if (snapshot.hasError) {
                                    return const Center(
                                      child: Text(
                                        'Could not load transactions.',
                                      ),
                                    );
                                  }
                                  final entries = snapshot.data?.reversed
                                      .toList();
                                  if (entries == null) return const _Loading();
                                  if (entries.isEmpty) {
                                    return const Center(
                                      child: Text('No transactions yet'),
                                    );
                                  }
                                  return ListView.builder(
                                    itemCount: entries.length,
                                    itemBuilder: (_, i) => _TransactionTile(
                                      party: party,
                                      entry: entries[i],
                                      archived: true,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not load archived parties.')),
      );
    }
  }
}

typedef _HistoryRow = ({
  VoucherModel? voucher,
  JournalModel? journal,
  _ActivityRow? legacy,
});

final _transactionHistory = FutureProvider.autoDispose
    .family<List<_HistoryRow>, _ActivityFilter>((ref, filter) async {
      ref.watch(ledgerFinancialUpdatesProvider);
      final db = ref.watch(appDatabaseProvider);
      final id = ref.watch(activeCompanyIdProvider);
      if (!ref.watch(activeCompanyProvider).isLedger) return const [];
      final repo = ref.watch(voucherRepositoryProvider);
      final parties = await ref.watch(_transactionParties.future);
      final vouchers = await repo.getVouchers();
      final journals = await ref.read(journalEntriesProvider.future);
      final represented = <String>{
        for (final voucher in vouchers) "vch_entry_${voucher.id}",
        for (final journal in journals) ...[
          journal.id,
          if (journal.id.startsWith("jnl_entry_")) journal.id.substring(10),
        ],
      };
      final journalIds = journals.map((j) => j.id).toSet();
      final vouchersById = vouchers.map((v) => v.id).toSet();
      // Existing party entries retain receipt images, detail, edit and void actions.
      // Keep each source transaction once, including workspace history without a party.
      final entries = await _watchActivity(db, id, (
        limit: 2147483647,
        includeVoids: true,
        partyId: filter.partyId,
        type: null,
        start: filter.start,
        end: filter.end,
        search: filter.search,
      )).first;
      final legacy = [
        for (final row in entries)
          if (!row.entry.id.startsWith("vch_entry_") ||
              !represented.contains(row.entry.id))
            row,
      ];
      final legacyByJournal = {
        for (final row in legacy) ...[
          row.entry.id,
          "jnl_entry_${row.entry.id}",
        ],
      };
      final partyJournalIds = filter.partyId == null
          ? null
          : (await (db.select(db.journalLines)..where(
                      (line) =>
                          line.companyId.equals(id) &
                          line.partyId.equals(filter.partyId!) &
                          line.isDeleted.equals(false),
                    ))
                    .get())
                .map((line) => line.journalId)
                .toSet();
      bool within(DateTime date) =>
          (filter.start == null || !date.isBefore(filter.start!)) &&
          (filter.end == null || date.isBefore(filter.end!));
      bool matches(String text) => text.toLowerCase().contains(filter.search);
      final seenKeys = <String>{};
      final combined = <_HistoryRow>[];

      String canonicalEntryKey(String entryId) {
        if (entryId.startsWith('vch_entry_')) {
          return 'voucher:${entryId.substring(10)}';
        }
        if (entryId.startsWith('jnl_entry_')) {
          return 'journal:${entryId.substring(10)}';
        }
        if (entryId.startsWith('journal_entry_')) {
          final match = journalIds.where(
            (id) =>
                entryId.startsWith('journal_entry_${id}_') ||
                entryId.endsWith('_$id'),
          );
          if (match.isNotEmpty) return 'journal:${match.first}';
        }
        return 'entry:$entryId';
      }

      for (final v in vouchers) {
        if (!v.type.isOrderOrEstimate &&
            v.status != VoucherStatus.cancelled &&
            (filter.partyId == null || v.partyId == filter.partyId) &&
            within(v.date) &&
            matches(
              "${v.voucherNumber} ${v.partyName ?? parties[v.partyId] ?? ""} ${v.narration ?? ""}",
            )) {
          if (seenKeys.add('voucher:${v.id}')) {
            combined.add((voucher: v, journal: null, legacy: null));
          }
        }
      }
      for (final j in journals) {
        if (!legacyByJournal.contains(j.id) &&
            !vouchersById.contains(j.voucherId) &&
            within(j.date) &&
            (partyJournalIds == null || partyJournalIds.contains(j.id)) &&
            matches("${j.journalNumber} ${j.narration ?? ""}")) {
          final key = j.voucherId != null
              ? 'voucher:${j.voucherId}'
              : 'journal:${j.id}';
          if (seenKeys.add(key)) {
            combined.add((voucher: null, journal: j, legacy: null));
          }
        }
      }
      for (final row in legacy) {
        if (!(row.entry.id.startsWith("open_") ||
                row.entry.id.startsWith("journal_entry_")) ||
            !journalIds.any(
              (id) =>
                  row.entry.id.startsWith("journal_entry_${id}_") ||
                  row.entry.id.endsWith("_$id"),
            )) {
          if (seenKeys.add(canonicalEntryKey(row.entry.id))) {
            combined.add((voucher: null, journal: null, legacy: row));
          }
        }
      }
      combined.sort((a, b) => _historyDate(b).compareTo(_historyDate(a)));
      return combined;
    });

DateTime _historyDate(_HistoryRow row) =>
    row.voucher?.date ?? row.journal?.date ?? row.legacy!.entry.date;

String _transactionLabel(VoucherType type) => ledgerActionLabel(type);

enum _TransactionScope { all, moneyMovement, obligations }

bool _isHistoryObligation(_HistoryRow row) {
  if (row.voucher case final v?) {
    return (v.type == VoucherType.sales || v.type == VoucherType.purchase) &&
        v.paymentMode == PaymentMode.credit;
  }
  if (row.legacy case final legacy?) {
    final e = legacy.entry;
    final isOpening =
        e.id.startsWith('entry_init_') || e.id.startsWith('open_');
    return !isOpening && !e.isPaymentFor(legacy.party.type);
  }
  return false;
}

class LedgerTransactionsView extends ConsumerStatefulWidget {
  const LedgerTransactionsView({
    super.key,
    this.partyId,
    this.isStandalone = false,
  });
  final String? partyId;
  final bool isStandalone;
  @override
  ConsumerState<LedgerTransactionsView> createState() =>
      _LedgerTransactionsViewState();
}

class _LedgerTransactionsViewState
    extends ConsumerState<LedgerTransactionsView> {
  static const _pageSize = 50;
  final _historyScroll = ScrollController();
  final _searchController = TextEditingController();
  int _limit = _pageSize;
  String _query = '';
  String? _partyId;
  VoucherType? _type;
  DateTimeRange? _range;
  _TransactionScope _scope = _TransactionScope.all;
  String? _selectedTransactionId;
  bool _fabExtended = true;

  @override
  void dispose() {
    _searchController.dispose();
    _historyScroll.dispose();
    super.dispose();
  }

  void _returnToTop() {
    if (_historyScroll.hasClients && _historyScroll.offset != 0) {
      _historyScroll.jumpTo(0);
    }
  }

  bool _handleScroll(UserScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        notification.direction != ScrollDirection.idle) {
      final extended = notification.direction == ScrollDirection.forward;
      if (_fabExtended != extended) setState(() => _fabExtended = extended);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final content = Material(
      type: MaterialType.transparency,
      child: _buildHistory(context),
    );
    if (!widget.isStandalone) return content;

    final colorScheme = Theme.of(context).colorScheme;
    return AdaptiveScaffold(
      title: 'Transactions',
      floatingActionButton: SpringMorphingFab(
        key: const Key('ledger_transactions_fab'),
        isExtended:
            _fabExtended && MediaQuery.textScalerOf(context).scale(14) <= 21,
        icon: Icons.add_rounded,
        label: 'Add transaction',
        backgroundColor: colorScheme.primaryContainer,
        foregroundColor: colorScheme.onPrimaryContainer,
        onPressed: () async {
          final type = await showTransactionTypeSheet(context);
          if (!context.mounted || type == null) return;
          await openAdaptiveContextualPage<void>(
            context,
            builder: (_) => type == VoucherType.journal
                ? const ManualJournalScreen()
                : VoucherComposerScreen(initialType: type),
          );
        },
      ),
      body: NotificationListener<UserScrollNotification>(
        onNotification: _handleScroll,
        child: content,
      ),
    );
  }

  Widget _buildHistory(BuildContext context) {
    final parties =
        ref.watch(_transactionParties).asData?.value ??
        const <String, String>{};
    final activeParty =
        widget.partyId ?? (parties.containsKey(_partyId) ? _partyId : null);
    final companyId = ref.watch(activeCompanyIdProvider);
    final end = _range?.end;
    final page = _transactionHistory((
      limit: 2147483647,
      includeVoids: true,
      partyId: activeParty,
      type: null,
      start: _range?.start,
      end: end == null ? null : DateTime(end.year, end.month, end.day + 1),
      search: _query,
    ));
    final result = ref.watch(page);
    final rows = (result.value ?? const <_HistoryRow>[]).where((row) {
      final matchesType =
          _type == null ||
          _type ==
              (row.voucher?.type == VoucherType.transfer
                  ? VoucherType.contra
                  : row.voucher?.type) ||
          (_type == VoucherType.journal && row.journal != null) ||
          (row.legacy != null &&
              _type ==
                  (row.legacy!.entry.type == EntryType.got
                      ? VoucherType.receipt
                      : VoucherType.payment));
      if (!matchesType) return false;
      return switch (_scope) {
        _TransactionScope.all => true,
        _TransactionScope.moneyMovement => !_isHistoryObligation(row),
        _TransactionScope.obligations => _isHistoryObligation(row),
      };
    }).toList();
    final filtered = rows.take(_limit).toList();

    final isIos = AdaptiveThemeHelper.isIos(context);
    final selected = filtered
        .where((row) => _historyId(row) == _selectedTransactionId)
        .firstOrNull;
    final legacy = selected?.legacy;
    return AdaptiveListDetail(
      detail: selected == null
          ? const Center(child: Text('Select a transaction'))
          : legacy != null
          ? PartyTransactionDetails(
              key: PageStorageKey(_selectedTransactionId),
              entry: legacy.entry,
              party: legacy.party,
              readOnly: legacy.archived || legacy.entry.id.startsWith('open_'),
              editable: !legacy.entry.id.startsWith('vch_entry_'),
              currencyCode: ref.watch(activeCompanyProvider).currencyCode,
              inline: true,
              onEditEntry: () =>
                  _entrySheet(context, legacy.party, legacy.entry),
              onVoidEntry: () =>
                  _voidHistoryEntry(context, ref, legacy.entry, legacy.party),
              onShowReceipt: showReceiptImageDialog,
            )
          : LedgerTransactionDetails(
              key: PageStorageKey(_selectedTransactionId),
              voucher: selected.voucher,
              journal: selected.journal,
              inline: true,
            ),
      list: CustomScrollView(
        key: PageStorageKey((companyId, widget.partyId, 'ledger-transactions')),
        controller: _historyScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverFloatingHeader(
            child: Material(
              color:
                  Scaffold.maybeOf(context)?.widget.backgroundColor ??
                  Theme.of(context).scaffoldBackgroundColor,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: AdaptiveSearchField(
                            controller: _searchController,
                            hint: 'Search transactions',
                            onChanged: _search,
                          ),
                        ),
                        const SizedBox(width: 10),
                        AdaptiveIconSurfaceButton(
                          icon: isIos
                              ? CupertinoIcons.slider_horizontal_3
                              : Icons.filter_list_rounded,
                          isActive:
                              activeParty != null ||
                              _type != null ||
                              _range != null,
                          filledActive: true,
                          tooltip:
                              activeParty != null ||
                                  _type != null ||
                                  _range != null
                              ? 'Filters applied'
                              : 'Filters',
                          onTap: () => _showFilters(parties, activeParty),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: isIos
                              ? CupertinoSlidingSegmentedControl<
                                  _TransactionScope
                                >(
                                  groupValue: _scope,
                                  children: const {
                                    _TransactionScope.all: Text('All'),
                                    _TransactionScope.moneyMovement: Text(
                                      'Money',
                                    ),
                                    _TransactionScope.obligations: Text(
                                      'Pending',
                                    ),
                                  },
                                  onValueChanged: (v) {
                                    if (v != null) {
                                      setState(() {
                                        _scope = v;
                                        _limit = _pageSize;
                                      });
                                    }
                                  },
                                )
                              : SegmentedButton<_TransactionScope>(
                                  showSelectedIcon: false,
                                  segments: const [
                                    ButtonSegment(
                                      value: _TransactionScope.all,
                                      label: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('All', maxLines: 1),
                                      ),
                                    ),
                                    ButtonSegment(
                                      value: _TransactionScope.moneyMovement,
                                      label: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          'Money Movement',
                                          maxLines: 1,
                                        ),
                                      ),
                                    ),
                                    ButtonSegment(
                                      value: _TransactionScope.obligations,
                                      label: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('Pending', maxLines: 1),
                                      ),
                                    ),
                                  ],
                                  selected: {_scope},
                                  onSelectionChanged: (s) => setState(() {
                                    _scope = s.first;
                                    _limit = _pageSize;
                                  }),
                                ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                ],
              ),
            ),
          ),
          if (result.isLoading && !result.hasValue)
            const SliverFillRemaining(hasScrollBody: false, child: _Loading())
          else if (result.hasError)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _Retry(onRetry: () => ref.invalidate(page)),
            )
          else if (filtered.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(
                  activeParty == null &&
                          _type == null &&
                          _range == null &&
                          _query.isEmpty
                      ? 'No transactions yet'
                      : 'No matching transactions',
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 104),
              sliver: SliverList.separated(
                itemCount: filtered.length + (rows.length > _limit ? 1 : 0),
                separatorBuilder: (_, _) =>
                    const Divider(height: 1, indent: 64),
                itemBuilder: (context, index) => index == filtered.length
                    ? TextButton(
                        onPressed: () => setState(() => _limit += _pageSize),
                        child: const Text('Load more'),
                      )
                    : _historyTile(context, filtered[index]),
              ),
            ),
        ],
      ),
    );
  }

  void _search(String value) {
    setState(() {
      _query = value.trim().toLowerCase();
      _limit = _pageSize;
    });
    _returnToTop();
  }

  void _showFilters(Map<String, String> parties, String? activeParty) async {
    var party = activeParty;
    var type = _type;
    var range = _range;
    final apply = await showAdaptiveSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                "Filter transactions",
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (widget.partyId == null)
                DropdownButton<String>(
                  value: party ?? "",
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(
                      value: "",
                      child: Text("All entities"),
                    ),
                    for (final item in parties.entries)
                      DropdownMenuItem(
                        value: item.key,
                        child: Text(item.value),
                      ),
                  ],
                  onChanged: (value) =>
                      update(() => party = value == "" ? null : value),
                ),
              DropdownButton<VoucherType>(
                value: type,
                isExpanded: true,
                hint: const Text("All transaction types"),
                items: [
                  for (final value in [
                    VoucherType.receipt,
                    VoucherType.payment,
                    VoucherType.sales,
                    VoucherType.purchase,
                    VoucherType.contra,
                    VoucherType.journal,
                    VoucherType.income,
                    VoucherType.expense,
                  ])
                    DropdownMenuItem(
                      value: value,
                      child: Text(_transactionLabel(value)),
                    ),
                ],
                onChanged: (value) => update(() => type = value),
              ),
              ListTile(
                title: Text(
                  range == null
                      ? "All dates"
                      : "${DateFormatter.formatShortDate(range!.start)} \u2013 ${DateFormatter.formatShortDate(range!.end)}",
                ),
                leading: const Icon(Icons.calendar_today_outlined),
                onTap: () async {
                  final picked = await pickLedgerDates(context, initial: range);
                  if (context.mounted && picked != null) {
                    update(() => range = picked);
                  }
                },
              ),
              OverflowBar(
                children: [
                  TextButton(
                    onPressed: () => update(() {
                      party = null;
                      type = null;
                      range = null;
                    }),
                    child: const Text("Reset"),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(sheet, true),
                    child: const Text("Apply filters"),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (apply == true && mounted) {
      setState(() {
        _partyId = party;
        _type = type;
        _range = range;
        _limit = _pageSize;
      });
      _returnToTop();
    }
  }

  Widget _historyTile(BuildContext context, _HistoryRow row) {
    if (row.legacy case final legacy?) {
      return _TransactionTile(
        party: legacy.party,
        entry: legacy.entry,
        archived: legacy.archived,
        onSelect: AdaptiveListDetail.isSplit(context)
            ? () => setState(() => _selectedTransactionId = _historyId(row))
            : null,
      );
    }
    final v = row.voucher;
    final j = row.journal;
    final currency = ref.watch(activeCompanyProvider).currencyCode;
    final title = v == null
        ? (j!.narration?.trim().isNotEmpty == true
              ? j.narration!
              : j.journalNumber)
        : (v.partyName ??
              (v.narration?.trim().isNotEmpty == true
                  ? v.narration!
                  : v.voucherNumber));
    final actionLabel = v == null ? 'Journal' : _transactionLabel(v.type);
    final isIncoming =
        v != null &&
        (v.type == VoucherType.receipt ||
            v.type == VoucherType.income ||
            v.type == VoucherType.sales);
    final isTransfer =
        v == null ||
        v.type == VoucherType.contra ||
        v.type == VoucherType.transfer ||
        v.type == VoucherType.journal;
    final isObligation =
        v != null &&
        (v.type == VoucherType.sales || v.type == VoucherType.purchase) &&
        v.paymentMode == PaymentMode.credit;
    final isVoided = v?.status == VoucherStatus.voided || j?.status == 'voided';
    final isDraft = v?.status == VoucherStatus.draft;
    final amountCents = v?.totalAmountInCents ?? j!.totalAmountInCents;
    final summaries =
        ref.watch(voucherSettlementSummariesProvider).asData?.value ??
        const <String, VoucherSettlementSummary>{};
    String? statusBadge;
    if (v != null && isObligation && !isVoided && !isDraft) {
      final summary = summaries[v.id];
      final outstanding = summary?.outstandingInCents ?? v.totalAmountInCents;
      final settled = summary?.allocatedInCents ?? 0;
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final isOverdue =
          outstanding > 0 && v.dueDate != null && v.dueDate!.isBefore(today);
      if (outstanding <= 0) {
        statusBadge = 'Paid';
      } else if (isOverdue) {
        statusBadge = 'Overdue';
      } else if (settled > 0) {
        statusBadge = 'Partially paid';
      } else {
        statusBadge = 'Unpaid';
      }
    }

    return LedgerTransactionRow(
      title: title,
      actionLabel: actionLabel,
      date: v?.date ?? j!.date,
      amountInCents: amountCents,
      currencyCode: currency,
      isIncoming: isIncoming,
      isObligation: isObligation,
      voucherType: v?.type ?? (j != null ? VoucherType.journal : null),
      isTransfer: isTransfer,
      isVoided: isVoided,
      isDraft: isDraft,
      statusBadge: statusBadge,
      onTap: () {
        if (AdaptiveListDetail.isSplit(context)) {
          setState(() => _selectedTransactionId = _historyId(row));
          return;
        }
        showLedgerTransactionDetailSheet(
          context: context,
          ref: ref,
          voucher: v,
          journal: j,
        );
      },
    );
  }
}

class _TransactionTile extends ConsumerWidget {
  const _TransactionTile({
    required this.party,
    required this.entry,
    required this.archived,
    this.onSelect,
  });
  final Party party;
  final LedgerEntry entry;
  final bool archived;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currency = ref.watch(activeCompanyProvider).currencyCode;
    final gave = entry.type == EntryType.gave;
    final isOpening =
        entry.id.startsWith("entry_init_") || entry.id.startsWith("open_");
    final isObligation = !isOpening && !entry.isPaymentFor(party.type);
    final direction = switch ((
      entry.isPaymentFor(party.type),
      party.type,
      gave,
    )) {
      _ when isOpening => "Opening balance",
      (true, _, true) => "Paid",
      (true, _, false) => "Received",
      (false, PartyType.customer, true) => "To Receive",
      (false, PartyType.supplier, false) => "To Pay",
      _ => "Adjustment",
    };
    return LedgerTransactionRow(
      title: party.name,
      actionLabel: direction,
      date: entry.date,
      amountInCents: entry.amountInCents,
      currencyCode: currency,
      isIncoming: !gave,
      isObligation: isObligation,
      isVoided: entry.isVoided,
      onTap:
          onSelect ??
          () {
            showTransactionDetailSheet(
              context: context,
              entry: entry,
              party: party,
              readOnly: archived || entry.id.startsWith('open_'),
              editable: !entry.id.startsWith('vch_entry_'),
              currencyCode: currency,
              onEditEntry: () => _entrySheet(context, party, entry),
              onVoidEntry: () => _voidHistoryEntry(context, ref, entry, party),
              onShowReceipt: showReceiptImageDialog,
            );
          },
    );
  }
}

String _historyId(_HistoryRow row) {
  if (row.legacy case final legacy?) return 'legacy-${legacy.entry.id}';
  if (row.voucher case final voucher?) return 'voucher-${voucher.id}';
  return 'journal-${row.journal!.id}';
}

Future<void> _voidHistoryEntry(
  BuildContext context,
  WidgetRef ref,
  LedgerEntry entry,
  Party party,
) async {
  final confirmed = await showAdaptiveConfirmDialog(
    context: context,
    title: 'Void transaction?',
    message:
        'The transaction will be excluded from balances and kept in the audit history.',
    confirmLabel: 'Void transaction',
    cancelLabel: 'Cancel',
    isDestructive: true,
  );
  if (!confirmed || !context.mounted) return;
  try {
    await ref
        .read(ledgerActionControllerProvider)
        .deleteEntry(entry.id, party.id);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not void the transaction. Please try again.'),
        ),
      );
    }
  }
}

class _Loading extends StatelessWidget {
  const _Loading();
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator.adaptive()),
  );
}

class _Retry extends StatelessWidget {
  const _Retry({required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Center(
    child: TextButton.icon(
      onPressed: onRetry,
      icon: const Icon(Icons.refresh),
      label: const Text('Could not load data. Retry'),
    ),
  );
}
