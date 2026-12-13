import 'package:flutter/cupertino.dart';
import '../../core/widgets/adaptive_layout.dart';
import '../../core/theme/adaptive_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_search_field.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/voucher_providers.dart';
import 'account_ledger_screen.dart';
import 'ledger_home_view.dart';
import 'widgets/account_form_dialog.dart';
import 'widgets/account_detail_sheet.dart';

final _chart = FutureProvider.autoDispose((ref) async {
  ref.watch(ledgerFinancialUpdatesProvider);
  final ledger = ref.watch(driftLedgerRepositoryProvider);
  final accounts = await ledger.getAccounts();
  final openings = await ledger.getOpeningHistory();
  final companyId = ref.watch(activeCompanyIdProvider);
  final db = ref.watch(appDatabaseProvider);
  final historical =
      await (db.selectOnly(db.journalLines, distinct: true)
            ..addColumns([db.journalLines.accountId])
            ..where(db.journalLines.companyId.equals(companyId)))
          .map((row) => row.read(db.journalLines.accountId)!)
          .get();
  final visible = accounts
      .where(
        (account) =>
            account.currentBalanceInCents != 0 ||
            !DefaultAccounts.isOptionalSystemAccount(companyId, account.id) ||
            historical.contains(account.id),
      )
      .where(
        (account) =>
            account.id !=
            '${companyId}_${DefaultAccounts.openingBalanceEquityId}',
      )
      .toList();
  return (accounts: visible, openings: openings);
});

class ChartOfAccountsScreen extends ConsumerStatefulWidget {
  const ChartOfAccountsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<ChartOfAccountsScreen> createState() =>
      _ChartOfAccountsScreenState();
}

class _ChartOfAccountsScreenState extends ConsumerState<ChartOfAccountsScreen> {
  String _query = "";
  bool _showArchived = false;
  bool _showCodes = false;
  String? _selectedAccountId;

  String _groupTitle(AccountType type) => switch (type) {
    AccountType.asset => 'Assets',
    AccountType.liability => 'Liabilities',
    AccountType.equity => 'Equity',
    AccountType.income => 'Income',
    AccountType.expense => 'Expenses',
  };

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final ledger = ref.watch(driftLedgerRepositoryProvider);
    final editable = company.isLedger && company.isActive;
    final dashboard = ref.watch(ledgerDashboardProvider).value;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    String money(int value) =>
        CurrencyFormatter.format(value, currencyCode: company.currencyCode);
    final body = ref
        .watch(_chart)
        .when(
          skipLoadingOnReload: true,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(_chart),
              child: const Text('Reload accounts'),
            ),
          ),
          data: (chart) {
            Future<void> edit([AccountModel? existing]) async {
              final saved = await showAccountFormDialog(
                context: context,
                companyId: company.id,
                currencyCode: company.currencyCode,
                accounts: chart.accounts,
                existing: existing,
                onSave:
                    (
                      account, {
                      int openingBalanceInCents = 0,
                      DateTime? openingDate,
                      bool? openingIsDebit,
                    }) async {
                      if (ref.read(activeCompanyIdProvider) != company.id) {
                        throw StateError('Workspace changed.');
                      }
                      if (existing == null) {
                        await ledger.addAccount(account);
                        if (openingBalanceInCents > 0) {
                          await ledger.postAccountOpeningBalance(
                            accountId: account.id,
                            amountInCents: openingBalanceInCents,
                            date: openingDate ?? DateTime.now(),
                            isDebit: openingIsDebit,
                          );
                        }
                      } else {
                        await ledger.updateAccount(account);
                      }
                    },
                onDelete: existing == null || existing.isSystem
                    ? null
                    : (accountId) async {
                        if (ref.read(activeCompanyIdProvider) != company.id) {
                          throw StateError('Workspace changed.');
                        }
                        await ledger.deleteAccount(accountId);
                      },
              );
              if (saved != null && context.mounted) {
                ref.invalidate(_chart);
                ref.invalidate(accountsListProvider);
              } else if (existing != null && context.mounted) {
                ref.invalidate(_chart);
                ref.invalidate(accountsListProvider);
              }
            }

            Future<void> importOpening([JournalModel? original]) async {
              final saved = await showDialog<bool>(
                context: context,
                builder: (_) => _OpeningDialog(
                  original: original,
                  money: money,
                  preview: (csv, date) {
                    if (ref.read(activeCompanyIdProvider) != company.id) {
                      throw StateError('Workspace changed.');
                    }
                    return ledger.previewOpeningImport(
                      csv,
                      date,
                      replaces: original?.id,
                    );
                  },
                  post: (journal) async {
                    if (ref.read(activeCompanyIdProvider) != company.id) {
                      throw StateError('Workspace changed.');
                    }
                    await ledger.postOpeningImport(
                      journal,
                      replaces: original?.id,
                    );
                  },
                ),
              );
              if (saved == true && context.mounted) ref.invalidate(_chart);
            }

            final isIos = AdaptiveThemeHelper.isIos(context);
            final archivedCount = chart.accounts
                .where((a) => !a.isActive)
                .length;
            final matches = chart.accounts.where((a) {
              if (!_showArchived && !a.isActive) return false;
              if (_query.isEmpty) return true;
              return "${a.code} ${a.name} ${a.description ?? ''}"
                  .toLowerCase()
                  .contains(_query);
            }).toList();
            void search(String value) =>
                setState(() => _query = value.trim().toLowerCase());
            final selected = matches
                .where((account) => account.id == _selectedAccountId)
                .firstOrNull;
            return AdaptiveListDetail(
              detail: selected == null
                  ? const Center(child: Text('Select an account'))
                  : selected.type == AccountType.asset
                  ? AccountDetailView(
                      key: PageStorageKey(selected.id),
                      account: selected,
                      editable: editable,
                      onChanged: () {
                        ref.invalidate(_chart);
                        ref.invalidate(accountsListProvider);
                      },
                    )
                  : AccountLedgerScreen(
                      key: ValueKey(selected.id),
                      accountId: selected.id,
                      accountName: selected.name,
                      embedded: true,
                    ),
              list: CustomScrollView(
                key: PageStorageKey((company.id, 'chart-of-accounts')),
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverFloatingHeader(
                    child: Material(
                      color:
                          Scaffold.maybeOf(context)?.widget.backgroundColor ??
                          Theme.of(context).scaffoldBackgroundColor,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AdaptiveSearchField(
                              hint: 'Search accounts',
                              onChanged: search,
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (editable)
                                  FilledButton.icon(
                                    onPressed: () => edit(),
                                    icon: const Icon(Icons.add),
                                    label: const Text('Add account'),
                                  ),
                                FilterChip(
                                  selected: _showCodes,
                                  label: const Text('Show account codes'),
                                  onSelected: (v) =>
                                      setState(() => _showCodes = v),
                                ),
                                if (archivedCount > 0)
                                  FilterChip(
                                    selected: _showArchived,
                                    label: Text(
                                      'Show archived ($archivedCount)',
                                    ),
                                    onSelected: (v) =>
                                        setState(() => _showArchived = v),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    sliver: SliverList(
                      delegate: SliverChildListDelegate([
                        if (_query.isNotEmpty && matches.isEmpty)
                          const ListTile(title: Text("No matching accounts")),
                        for (final type in AccountType.values)
                          if (_query.isEmpty ||
                              matches.any((a) => a.type == type)) ...[
                            Builder(
                              builder: (context) {
                                final groupAccounts = matches
                                    .where((a) => a.type == type)
                                    .toList();
                                final groupTotal = groupAccounts.fold<int>(
                                  0,
                                  (sum, a) => sum + a.currentBalanceInCents,
                                );
                                return ExpansionTile(
                                  key: ValueKey((type, _query, _showArchived)),
                                  initiallyExpanded:
                                      _query.isNotEmpty ||
                                      type == AccountType.asset,
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${_groupTitle(type)} (${groupAccounts.length})',
                                          style: textTheme.titleSmall?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        money(groupTotal),
                                        style: textTheme.labelLarge?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  children: [
                                    for (final account in groupAccounts)
                                      ListTile(
                                        dense: true,
                                        title: Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                account.name,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (account.isSystem) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: colorScheme
                                                      .surfaceContainerHighest,
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      isIos
                                                          ? CupertinoIcons.lock
                                                          : Icons.lock_outline,
                                                      size: 11,
                                                      color: colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                                    const SizedBox(width: 3),
                                                    Text(
                                                      'System',
                                                      style: textTheme
                                                          .labelSmall
                                                          ?.copyWith(
                                                            color: colorScheme
                                                                .onSurfaceVariant,
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                            if (!account.isActive) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: colorScheme
                                                      .errorContainer
                                                      .withValues(alpha: 0.6),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  'Archived',
                                                  style: textTheme.labelSmall
                                                      ?.copyWith(
                                                        color: colorScheme
                                                            .onErrorContainer,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        subtitle: switch (account.id) {
                                          final id
                                              when id ==
                                                      "${company.id}_${DefaultAccounts.arId}" &&
                                                  dashboard != null &&
                                                  dashboard.customerAdvances !=
                                                      0 =>
                                            Text(
                                              "Receivables ${money(dashboard.receivablesCents)} \nCustomer advances ${money(dashboard.customerAdvances)}",
                                            ),
                                          final id
                                              when id ==
                                                      "${company.id}_${DefaultAccounts.apId}" &&
                                                  dashboard != null &&
                                                  dashboard.supplierAdvances !=
                                                      0 =>
                                            Text(
                                              "Payables ${money(dashboard.payablesCents)} \nSupplier advances ${money(dashboard.supplierAdvances)}",
                                            ),
                                          _ => () {
                                            final desc = account.description
                                                ?.trim();
                                            if (_showCodes) {
                                              return Text(
                                                desc != null && desc.isNotEmpty
                                                    ? '${account.code} · $desc'
                                                    : account.code,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              );
                                            }
                                            if (desc != null &&
                                                desc.isNotEmpty) {
                                              return Text(
                                                desc,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              );
                                            }
                                            return null;
                                          }(),
                                        },
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              money(
                                                account.currentBalanceInCents,
                                              ),
                                              style: const TextStyle(
                                                fontFeatures: [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                            ),
                                            if (editable)
                                              IconButton(
                                                tooltip: "Edit ${account.name}",
                                                icon: Icon(
                                                  isIos
                                                      ? CupertinoIcons.pencil
                                                      : Icons.edit_outlined,
                                                ),
                                                onPressed: () => edit(account),
                                              ),
                                          ],
                                        ),
                                        onTap: () async {
                                          if (AdaptiveListDetail.isSplit(
                                            context,
                                          )) {
                                            setState(
                                              () => _selectedAccountId =
                                                  account.id,
                                            );
                                            return;
                                          }
                                          if (account.type ==
                                              AccountType.asset) {
                                            final changed =
                                                await showAccountDetailSheet(
                                                  context: context,
                                                  account: account,
                                                  editable: editable,
                                                );
                                            if (changed == true &&
                                                context.mounted) {
                                              ref.invalidate(_chart);
                                              ref.invalidate(
                                                accountsListProvider,
                                              );
                                            }
                                          } else {
                                            await Navigator.of(context).push(
                                              createAdaptivePageRoute(
                                                builder: (_) =>
                                                    AccountLedgerScreen(
                                                      accountId: account.id,
                                                      accountName: account.name,
                                                    ),
                                              ),
                                            );
                                          }
                                        },
                                      ),
                                  ],
                                );
                              },
                            ),
                          ],
                        const Divider(height: 32),
                        ListTile(
                          title: const Text('Opening balances'),
                          trailing: editable
                              ? TextButton(
                                  onPressed: () => importOpening(),
                                  child: const Text('Import CSV'),
                                )
                              : null,
                        ),
                        if (chart.openings.isEmpty)
                          const ListTile(
                            subtitle: Text('No opening balances posted.'),
                          ),
                        for (final journal in chart.openings)
                          ListTile(
                            title: Text(DateFormatter.formatFull(journal.date)),
                            subtitle: Text(
                              journal.status == 'voided'
                                  ? 'Adjusted'
                                  : money(journal.totalDebit),
                            ),
                            trailing: editable && journal.status == 'posted'
                                ? TextButton(
                                    onPressed: () => importOpening(journal),
                                    child: const Text('Adjust'),
                                  )
                                : null,
                          ),
                      ]),
                    ),
                  ),
                ],
              ),
            );
          },
        );
    return widget.embedded
        ? body
        : AdaptiveScaffold(title: 'Chart of accounts', body: body);
  }
}

class _OpeningDialog extends StatefulWidget {
  const _OpeningDialog({
    required this.original,
    required this.money,
    required this.preview,
    required this.post,
  });
  final JournalModel? original;
  final String Function(int) money;
  final Future<JournalModel> Function(String, DateTime) preview;
  final Future<void> Function(JournalModel) post;

  @override
  State<_OpeningDialog> createState() => _OpeningDialogState();
}

class _OpeningDialogState extends State<_OpeningDialog> {
  final controller = TextEditingController();
  late DateTime effective = widget.original?.date ?? DateTime.now();
  JournalModel? preview;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (preview case final journal?) {
        await widget.post(journal);
        if (mounted) Navigator.pop(context, true);
      } else {
        final result = await widget.preview(controller.text, effective);
        if (mounted) {
          setState(() {
            preview = result;
            busy = false;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.original == null
          ? 'Import opening balances'
          : 'Adjust opening balances',
    ),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.calendar_today_outlined),
              label: Text(
                'Effective date · ${DateFormatter.formatFull(effective)}',
              ),
              onPressed: busy
                  ? null
                  : () async {
                      final selected = await showDatePicker(
                        context: context,
                        initialDate: effective,
                        firstDate: widget.original?.date ?? DateTime(1900),
                        lastDate: DateTime(2100),
                      );
                      if (selected != null && mounted) {
                        setState(() {
                          effective = selected;
                          preview = null;
                        });
                      }
                    },
            ),
            const Text(
              'Paste CSV with the header Account Code,Debit,Credit,Party ID. Use a party ID only for receivables and payables.',
            ),
            TextField(
              controller: controller,
              enabled: !busy,
              minLines: 4,
              maxLines: 8,
              onChanged: (_) => setState(() => preview = null),
              decoration: const InputDecoration(
                labelText: 'Opening balance CSV',
              ),
            ),
            if (preview case final journal?)
              Text(
                '${journal.lines.length} lines · Debits ${widget.money(journal.totalDebit)} · Credits ${widget.money(journal.totalCredit)}',
              ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : submit,
        child: Text(preview == null ? 'Preview CSV' : 'Post opening balances'),
      ),
    ],
  );
}
