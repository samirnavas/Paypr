import '../../core/widgets/adaptive_sheet.dart';
import '../providers/company_providers.dart';
import 'widgets/ledger_date_filter.dart';
import '../../core/widgets/app_pull_to_refresh.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/colors.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../data/accounting/voucher_posting_engine.dart'
    show VoucherSettlementSummary;
import '../../data/models/party_model.dart';
import '../../data/models/transaction_model.dart';
import '../../data/models/voucher_model.dart';
import '../home/add_party_dialog.dart';
import '../providers/ledger_providers.dart';
import '../providers/sync_providers.dart';
import '../providers/voucher_providers.dart';
import '../reports/statement_preview_screen.dart';
import 'add_entry_bottom_sheet.dart';
import 'widgets/animated_party_ledger_list.dart';
import '../../core/widgets/adaptive_button.dart';
import 'ledger_workspace_views.dart';
import 'transaction_type_sheet.dart';
import 'voucher_composer_screen.dart';
import 'widgets/ledger_transaction_detail_sheet.dart';
import 'widgets/party_context_menu.dart';
import 'widgets/party_ledger_hero_header.dart';
import 'widgets/party_transaction_voucher_sheet.dart';

class PartyLedgerScreen extends ConsumerStatefulWidget {
  final String partyId;
  final bool embedded;
  final VoidCallback? onDeleted;

  const PartyLedgerScreen({
    super.key,
    required this.partyId,
    this.embedded = false,
    this.onDeleted,
  });

  @override
  ConsumerState<PartyLedgerScreen> createState() => _PartyLedgerScreenState();
}

class _PartyLedgerScreenState extends ConsumerState<PartyLedgerScreen> {
  DateTimeRange? _dates;
  String get partyId => widget.partyId;

  Future<void> _pickDates() async {
    final range = await pickLedgerDates(context, initial: _dates);
    if (mounted && range != null) setState(() => _dates = range);
  }

  Future<void> _makePhoneCall(BuildContext context, String phoneNumber) async {
    HapticFeedback.lightImpact();
    final cleanNumber = phoneNumber.replaceAll(RegExp(r'\s+'), '');
    final uri = Uri.parse('tel:$cleanNumber');
    final uriWithSlashes = Uri.parse('tel://$cleanNumber');
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else if (await canLaunchUrl(uriWithSlashes)) {
        await launchUrl(uriWithSlashes);
      } else {
        await launchUrl(uriWithSlashes);
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Could not open the phone app. Check that calling is available on this device.',
            ),
          ),
        );
      }
    }
  }

  void _openEditParty(BuildContext context, Party party) {
    HapticFeedback.lightImpact();
    AddPartyDialog.show(context, partyToEdit: party);
  }

  Future<void> _handleDeleteParty(
    BuildContext context,
    WidgetRef ref,
    Party party,
  ) async {
    final trade = ref.read(ledgerTradePositionsProvider).value?[party.id];
    if (trade?.hasOutstanding ?? (party.netBalanceInCents != 0)) {
      final formattedBalance = CurrencyFormatter.format(
        party.netBalanceInCents,
        absolute: true,
      );
      await showAdaptiveInfoDialog(
        context: context,
        title: 'Cannot Archive Party',
        message: trade != null
            ? 'Settle both trade balances and any advances before archiving this entity.'
            : 'Cannot archive a party with an outstanding balance of $formattedBalance. Settle the dues first.',
        buttonLabel: 'OK',
      );
      return;
    }

    // 2. Open Adaptive Confirmation Dialog for 0-balance party
    final shouldDelete = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Archive Party?',
      message:
          'Archive ${party.name}? Their transaction history stays in your ledger.',
      confirmLabel: 'Archive',
      cancelLabel: 'Cancel',
      isDestructive: true,
    );

    if (shouldDelete && context.mounted) {
      try {
        await ref.read(ledgerActionControllerProvider).deleteParty(party.id);
        if (context.mounted) {
          if (widget.embedded) {
            widget.onDeleted?.call();
          } else {
            Navigator.of(context).pop();
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${party.name} archived.'),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              backgroundColor: Theme.of(context).colorScheme.inverseSurface,
            ),
          );
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not archive this party. Try again.')),
          );
        }
      }
    }
  }

  void _openEditEntrySheet(
    BuildContext context,
    Party party,
    LedgerEntry entry,
  ) {
    HapticFeedback.lightImpact();
    showAdaptiveSheet(
      context: context,
      showDragHandle: false,
      elevation: 0,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.3),
      builder: (context) => AddEntryBottomSheet(
        partyId: party.id,
        partyName: party.name,
        initialType: entry.type,
        entryToEdit: entry,
      ),
    );
  }

  Future<void> _handleVoidEntry(
    BuildContext context,
    WidgetRef ref,
    LedgerEntry entry,
    Party party,
  ) async {
    HapticFeedback.lightImpact();
    final confirmed = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Void Transaction?',
      message:
          'The transaction will be excluded from balances and kept in the audit history.',
      confirmLabel: 'Void Entry',
      cancelLabel: 'Cancel',
      isDestructive: true,
    );

    if (confirmed && context.mounted) {
      HapticFeedback.mediumImpact();
      await ref
          .read(ledgerActionControllerProvider)
          .deleteEntry(entry.id, party.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Transaction voided.'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);

    Widget barAction({
      required String tooltip,
      required Widget icon,
      required VoidCallback onPressed,
    }) {
      if (!isIos) {
        return IconButton(tooltip: tooltip, icon: icon, onPressed: onPressed);
      }
      return Semantics(
        label: tooltip,
        button: true,
        child: CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          onPressed: onPressed,
          child: icon,
        ),
      );
    }

    final partyAsync = ref.watch(partyDetailProvider(partyId));
    final entriesAsync = ref.watch(partyLedgerEntriesProvider(partyId));

    return Material(
      type: MaterialType.transparency,
      child: partyAsync.when(
        loading: () => AdaptiveScaffold(
          title: 'Entity details',
          automaticallyImplyLeading: !widget.embedded,
          body: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            itemCount: 6,
            itemBuilder: (context, index) => const SkeletonLedgerTile(),
          ),
        ),
        error: (err, _) => AdaptiveScaffold(
          title: 'Entity details',
          automaticallyImplyLeading: !widget.embedded,
          body: Center(
            child: Text(
              'Could not load this party. Reopen the ledger to retry.',
            ),
          ),
        ),
        data: (party) {
          return AdaptiveScaffold(
            title: party.name,
            automaticallyImplyLeading: !widget.embedded,
            actions: [
              barAction(
                tooltip: 'Filter dates',
                icon: const Icon(Icons.date_range_outlined),
                onPressed: _pickDates,
              ),
              if (_dates != null)
                barAction(
                  tooltip: 'Clear date filter',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _dates = null),
                ),
              // Statement navigation icon
              barAction(
                tooltip: 'Account Statement',
                icon: Icon(
                  isIos ? CupertinoIcons.doc_text : Icons.description_outlined,
                  size: 20,
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  Navigator.of(context).push(
                    createAdaptivePageRoute(
                      builder: (context) => StatementPreviewScreen(
                        partyId: party.id,
                        initialRange: _dates,
                      ),
                      transitionType: SharedAxisTransitionType.horizontal,
                    ),
                  );
                },
              ),
              barAction(
                tooltip: 'Transaction history',
                icon: Icon(
                  isIos
                      ? CupertinoIcons.doc_on_doc
                      : Icons.receipt_long_outlined,
                ),
                onPressed: () => Navigator.of(context).push(
                  createAdaptivePageRoute(
                    builder: (_) => AdaptiveScaffold(
                      title: party.name,
                      body: LedgerTransactionsView(partyId: party.id),
                    ),
                  ),
                ),
              ),
              // Party Context Menu (Edit & Delete)
              barAction(
                tooltip: 'Party Options',
                icon: Icon(
                  isIos ? CupertinoIcons.ellipsis : Icons.more_vert_rounded,
                  size: 20,
                ),
                onPressed: () => showPartyContextMenu(
                  context: context,
                  party: party,
                  onEditParty: () => _openEditParty(context, party),
                  onDeleteParty: () => _handleDeleteParty(context, ref, party),
                ),
              ),
            ],
            body: Column(
              children: [
                // 1. Top Sticky Header: Contact info, Quick Call, and Net Balance
                PartyLedgerHeroHeader(
                  party: party,
                  currencyCode: ref.watch(activeCompanyProvider).currencyCode,
                  balances: ref
                      .watch(ledgerTradePositionsProvider)
                      .value?[party.id],
                  onCall: () => _makePhoneCall(context, party.phoneNumber),
                ),

                _PartyObligationsStrip(
                  partyId: party.id,
                  currencyCode: ref.watch(activeCompanyProvider).currencyCode,
                ),

                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: AppPullToRefresh(
                          onRefresh: () async {
                            ref.invalidate(partyLedgerEntriesProvider(partyId));
                            ref.invalidate(partyByIdProvider(partyId));
                            ref.invalidate(partyListProvider);
                            ref.invalidate(businessSummaryProvider);
                            await ref
                                .read(syncControllerProvider.notifier)
                                .triggerSync();
                          },
                          child: entriesAsync.when(
                            loading: () => ListView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: EdgeInsets.fromLTRB(
                                16,
                                12,
                                16,
                                110 + MediaQuery.paddingOf(context).bottom,
                              ),
                              itemCount: 6,
                              itemBuilder: (context, index) =>
                                  const SkeletonLedgerTile(),
                            ),
                            error: (err, _) => ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                    vertical: 60,
                                  ),
                                  child: Center(
                                    child: Text(
                                      'Could not load entries. Pull down to retry.',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            data: (history) {
                              final range = _dates;
                              final entries = range == null
                                  ? history
                                  : history.where((entry) {
                                      final day = DateUtils.dateOnly(
                                        entry.date.toLocal(),
                                      );
                                      return !day.isBefore(range.start) &&
                                          !day.isAfter(range.end);
                                    }).toList();
                              if (entries.isEmpty) {
                                return ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: EdgeInsets.fromLTRB(
                                    0,
                                    40,
                                    0,
                                    110 + MediaQuery.paddingOf(context).bottom,
                                  ),
                                  children: [
                                    EmptyStateView(
                                      fallbackIcon: isIos
                                          ? CupertinoIcons.doc_plaintext
                                          : Icons.receipt_long_outlined,
                                      title: _dates == null
                                          ? 'No transactions yet'
                                          : 'No transactions in this date range',
                                      subtitle: _dates == null
                                          ? 'Use Add Transaction to record entity activity.'
                                          : 'Clear the date filter to see all transactions.',
                                    ),
                                  ],
                                );
                              }

                              return Column(
                                children: [
                                  // Top List Column Indicator (One indicator for all list)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      6,
                                      16,
                                      6,
                                    ),
                                    child: Row(
                                      children: [
                                        Text(
                                          'ENTRIES',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                            letterSpacing: 0.5,
                                          ),
                                        ),
                                        const Spacer(),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .expense
                                                .withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                          child: Text(
                                            'GAVE',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.expense,
                                              letterSpacing: 0.5,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .income
                                                .withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                          child: Text(
                                            'GOT',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.income,
                                              letterSpacing: 0.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Divider(
                                    height: 1,
                                    thickness: 0.5,
                                    indent: 16,
                                    endIndent: 16,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .outlineVariant
                                        .withValues(
                                          alpha:
                                              Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? 0.2
                                              : 0.35,
                                        ),
                                  ),
                                  Expanded(
                                    child: AnimatedPartyLedgerList(
                                      entries: entries,
                                      isIos: isIos,
                                      onShowReceipt: showReceiptImageDialog,
                                      onOpenVoucher: (ctx, entry) =>
                                          showTransactionDetailSheet(
                                            context: ctx,
                                            entry: entry,
                                            party: party,
                                            currencyCode: ref
                                                .read(activeCompanyProvider)
                                                .currencyCode,
                                            readOnly: entry.id.startsWith(
                                              'open_',
                                            ),
                                            editable: !entry.id.startsWith(
                                              'vch_entry_',
                                            ),
                                            onEditEntry: () =>
                                                _openEditEntrySheet(
                                                  ctx,
                                                  party,
                                                  entry,
                                                ),
                                            onVoidEntry: () => _handleVoidEntry(
                                              ctx,
                                              ref,
                                              entry,
                                              party,
                                            ),
                                            onShowReceipt:
                                                showReceiptImageDialog,
                                          ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                      // Floating Single Add Transaction Button
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: SafeArea(
                          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                          child: AdaptiveButton(
                            onPressed: () async {
                              final type = await showTransactionTypeSheet(
                                context,
                                includeOther: false,
                              );
                              if (type == null || !context.mounted) return;
                              await openAdaptiveContextualPage<void>(
                                context,
                                builder: (_) => VoucherComposerScreen(
                                  initialType: type,
                                  initialPartyId: party.id,
                                ),
                              );
                            },
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_rounded, size: 20),
                                SizedBox(width: 8),
                                Text('Add transaction'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PartyObligationsStrip extends ConsumerStatefulWidget {
  const _PartyObligationsStrip({
    required this.partyId,
    required this.currencyCode,
  });

  final String partyId;
  final String currencyCode;

  @override
  ConsumerState<_PartyObligationsStrip> createState() =>
      _PartyObligationsStripState();
}

class _PartyObligationsStripState
    extends ConsumerState<_PartyObligationsStrip> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final vouchers =
        ref.watch(vouchersListProvider(null)).asData?.value ??
        const <VoucherModel>[];
    final summaries =
        ref.watch(voucherSettlementSummariesProvider).asData?.value ??
        const <String, VoucherSettlementSummary>{};
    final obligations =
        vouchers
            .where(
              (v) =>
                  v.partyId == widget.partyId &&
                  v.status == VoucherStatus.posted &&
                  (v.type == VoucherType.sales ||
                      v.type == VoucherType.purchase) &&
                  v.paymentMode == PaymentMode.credit,
            )
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));

    if (obligations.isEmpty) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: widget.currencyCode);

    final openCount = obligations.where((v) {
      final rem = summaries[v.id]?.outstandingInCents ?? v.totalAmountInCents;
      return rem > 0;
    }).length;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    Icons.assignment_outlined,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Obligations (${obligations.length} total · $openCount open)',
                      style: textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                itemCount: obligations.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final v = obligations[index];
                  final summary = summaries[v.id];
                  final orig = summary?.totalInCents ?? v.totalAmountInCents;
                  final settled = summary?.allocatedInCents ?? 0;
                  final remaining = summary?.outstandingInCents ?? orig;
                  final isOverdue =
                      remaining > 0 &&
                      v.dueDate != null &&
                      v.dueDate!.isBefore(today);
                  final statusLabel = remaining <= 0
                      ? 'Settled'
                      : (isOverdue
                            ? 'Overdue'
                            : (settled > 0 ? 'Partial' : 'Open'));
                  final statusColor = remaining <= 0
                      ? colorScheme.primary
                      : (isOverdue ? colorScheme.error : colorScheme.tertiary);
                  final actionLabel = v.type == VoucherType.sales
                      ? 'To Receive'
                      : 'To Pay';

                  return Material(
                    color: colorScheme.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.65,
                        ),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => showLedgerTransactionDetailSheet(
                        context: context,
                        ref: ref,
                        voucher: v,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 1. Header: Reference + Type & Status Badge
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${v.voucherNumber} · $actionLabel',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: statusColor.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    statusLabel,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: statusColor,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            // 2. Primary Hero: Remaining Balance & Due Date
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Remaining',
                                        style: textTheme.labelSmall?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      Text(
                                        money(remaining),
                                        style: textTheme.titleMedium?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          color: isOverdue
                                              ? colorScheme.error
                                              : colorScheme.onSurface,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (v.dueDate != null)
                                  Text(
                                    isOverdue
                                        ? 'Overdue · ${DateFormatter.formatShortDate(v.dueDate!)}'
                                        : 'Due ${DateFormatter.formatShortDate(v.dueDate!)}',
                                    style: textTheme.labelSmall?.copyWith(
                                      color: isOverdue
                                          ? colorScheme.error
                                          : colorScheme.onSurfaceVariant,
                                      fontWeight: isOverdue
                                          ? FontWeight.w600
                                          : null,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Divider(
                              height: 1,
                              color: colorScheme.outlineVariant.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            // 3. Secondary Breakdown: Original vs Settled
                            Row(
                              children: [
                                Expanded(
                                  child: _ObligationMetric(
                                    label: 'Original',
                                    value: money(orig),
                                  ),
                                ),
                                Expanded(
                                  child: _ObligationMetric(
                                    label: 'Settled',
                                    value: money(settled),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _ObligationMetric extends StatelessWidget {
  const _ObligationMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
