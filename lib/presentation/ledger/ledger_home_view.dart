import 'package:drift/drift.dart' hide Column;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_sheet.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/local/database.dart' show VoucherTableData;
import '../../data/local/ledger_entry_balance.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/voucher_providers.dart';
import '../reports/receivables_payables_screen.dart';
import '../reports/statement_preview_screen.dart';
import 'account_ledger_screen.dart';
import 'widgets/ledger_transaction_detail_sheet.dart';
import 'widgets/ledger_transaction_tile.dart';

typedef MonetaryAccountItem = ({
  String id,
  String name,
  String code,
  int balanceInCents,
  bool isActive,
  bool isRestricted,
  MonetaryAccountGroup group,
});

typedef MonetaryAccountGroupSummary = ({
  MonetaryAccountGroup group,
  String label,
  int totalCents,
  List<MonetaryAccountItem> accounts,
});

final ledgerDashboardProvider = FutureProvider.autoDispose((ref) async {
  ref.watch(ledgerFinancialUpdatesProvider);
  final companyId = ref.watch(activeCompanyIdProvider);
  final db = ref.watch(appDatabaseProvider);
  final tradePositions = ref.watch(ledgerTradePositionsProvider.future);
  final summariesFuture = ref.watch(voucherSettlementSummariesProvider.future);
  final receivablesFuture = ref.watch(receivablesVouchersProvider.future);
  final payablesFuture = ref.watch(payablesVouchersProvider.future);
  final liveBalances = await readLedgerAccountBalances(db, companyId);

  final allJournals = await ref.read(journalEntriesProvider.future);
  final accounts = await ref.watch(accountsListProvider.future);

  var assets = 0;
  var liabilities = 0;
  final accountTypes = <String, String>{};
  final groupedMonetary = <MonetaryAccountGroup, List<MonetaryAccountItem>>{
    MonetaryAccountGroup.cash: [],
    MonetaryAccountGroup.bank: [],
    MonetaryAccountGroup.digitalWallet: [],
  };
  var availableFunds = 0;
  var restrictedFunds = 0;

  for (final model in accounts) {
    if (model.isDeleted) continue;
    final balance = liveBalances[model.id] ?? 0;
    accountTypes[model.id] = model.type.name;
    if (model.type == AccountType.asset) assets += balance;
    if (model.type == AccountType.liability) liabilities += balance;

    if (!model.isMonetaryAsset) continue;
    // Include active accounts and inactive accounts that still hold a balance.
    if (!model.isActive && balance == 0) continue;

    final group = model.monetaryGroup;
    final restricted = model.isRestrictedFunds;
    if (restricted) {
      restrictedFunds += balance;
    } else {
      availableFunds += balance;
    }

    groupedMonetary[group]!.add((
      id: model.id,
      name: model.name,
      code: model.code,
      balanceInCents: balance,
      isActive: model.isActive,
      isRestricted: restricted,
      group: group,
    ));
  }

  String groupLabel(MonetaryAccountGroup group) => switch (group) {
    MonetaryAccountGroup.cash => 'Cash',
    MonetaryAccountGroup.bank => 'Bank',
    MonetaryAccountGroup.digitalWallet => 'Digital Wallets',
  };

  final monetaryGroups = <MonetaryAccountGroupSummary>[
    for (final group in MonetaryAccountGroup.values)
      if (groupedMonetary[group]!.isNotEmpty)
        (
          group: group,
          label: groupLabel(group),
          totalCents: groupedMonetary[group]!.fold<int>(
            0,
            (sum, item) => sum + (item.isRestricted ? 0 : item.balanceInCents),
          ),
          accounts: groupedMonetary[group]!
            ..sort((a, b) => a.code.compareTo(b.code)),
        ),
  ];

  final summaries = await summariesFuture;
  final receivables = await receivablesFuture;
  final payables = await payablesFuture;
  final today = DateTime.now();
  final todayStart = DateTime(today.year, today.month, today.day);
  final dueThrough = todayStart.add(const Duration(days: 7));
  final dues = [
    for (final voucher in [...receivables, ...payables])
      if ((summaries[voucher.id]?.outstandingInCents ??
                  voucher.totalAmountInCents) >
              0 &&
          (voucher.dueDate ?? voucher.date).isBefore(
            dueThrough.add(const Duration(days: 1)),
          ))
        (
          name: voucher.partyName ?? 'Unassigned party',
          number: voucher.voucherNumber,
          dueDate: voucher.dueDate ?? voucher.date,
          amount:
              summaries[voucher.id]?.outstandingInCents ??
              voucher.totalAmountInCents,
          isReceivable: voucher.type == VoucherType.sales,
          overdue: (voucher.dueDate ?? voucher.date).isBefore(todayStart),
        ),
  ]..sort((a, b) => a.dueDate.compareTo(b.dueDate));

  final journalRows = allJournals
      .where((journal) => journal.status == 'posted')
      .take(10)
      .toList(growable: false);

  final now = DateTime.now();
  final monthly = <({String label, int income, int expenses})>[];
  for (var offset = 5; offset >= 0; offset--) {
    final month = DateTime(now.year, now.month - offset, 1);
    var income = 0;
    var expenses = 0;
    for (final journal in allJournals) {
      if (journal.status != 'posted' ||
          journal.date.year != month.year ||
          journal.date.month != month.month) {
        continue;
      }
      for (final line in journal.lines) {
        switch (accountTypes[line.accountId]) {
          case 'income':
            income += line.creditInCents - line.debitInCents;
          case 'expense':
            expenses += line.debitInCents - line.creditInCents;
          default:
            break;
        }
      }
    }
    monthly.add((label: '${month.month}', income: income, expenses: expenses));
  }

  final currentMonth = monthly.isNotEmpty
      ? monthly.last
      : (label: '${now.month}', income: 0, expenses: 0);

  final voucherIds = journalRows.map((j) => j.voucherId).nonNulls.toSet();
  final vouchers = voucherIds.isEmpty
      ? const <VoucherTableData>[]
      : await (db.select(db.vouchers)..where(
              (v) => v.companyId.equals(companyId) & v.id.isIn(voucherIds),
            ))
            .get();
  final positions = (await tradePositions).values;
  int total(int Function(TradeBalances) amount) =>
      positions.fold(0, (total, trade) => total + amount(trade));

  return (
    availableFundsCents: availableFunds,
    restrictedFundsCents: restrictedFunds,
    monetaryGroups: monetaryGroups,
    assetsCents: assets,
    liabilitiesCents: liabilities,
    monthly: monthly,
    monthIncomeCents: currentMonth.income,
    monthExpensesCents: currentMonth.expenses,
    monthNetProfitCents: currentMonth.income - currentMonth.expenses,
    receivablesCents: total((trade) => trade.receivables),
    payablesCents: total((trade) => trade.payables),
    customerAdvances: total((trade) => trade.customerAdvances),
    supplierAdvances: total((trade) => trade.supplierAdvances),
    dues: dues.take(5).toList(growable: false),
    overdueCents: dues
        .where((due) => due.overdue)
        .fold(0, (sum, due) => sum + due.amount),
    overdueCount: dues.where((due) => due.overdue).length,
    vouchersById: {for (final voucher in vouchers) voucher.id: voucher},
    summariesByVoucherId: summaries,
    recentJournals: journalRows,
  );
});

class LedgerHomeView extends ConsumerWidget {
  const LedgerHomeView({super.key, this.onViewTransactions, this.onSelectTab});

  final VoidCallback? onViewTransactions;
  final ValueChanged<int>? onSelectTab;

  void _openBalanceSheet(BuildContext context) {
    Navigator.of(context).push(
      createAdaptivePageRoute(
        builder: (_) => const Material(
          type: MaterialType.transparency,
          child: StatementPreviewScreen(
            partyId: '',
            reportId: 'rpt_balance_sheet',
          ),
        ),
      ),
    );
  }

  void _openReceivablesPayables(
    BuildContext context, {
    bool initialIsPayables = false,
  }) {
    Navigator.of(context).push(
      createAdaptivePageRoute(
        builder: (_) =>
            ReceivablesPayablesScreen(initialIsPayables: initialIsPayables),
      ),
    );
  }

  Future<void> _showAllAccountsSheet(
    BuildContext context,
    List<MonetaryAccountGroupSummary> groups,
    int availableFundsCents,
    int restrictedFundsCents,
    String Function(int) money,
  ) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    return showAdaptiveDraggableModal<void>(
      context: context,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.94,
      snapSizes: const [0.65, 0.94],
      builder: (sheetContext, scrollController) {
        final colorScheme = Theme.of(sheetContext).colorScheme;
        final textTheme = Theme.of(sheetContext).textTheme;
        final totalCount = groups.fold<int>(
          0,
          (sum, g) => sum + g.accounts.length,
        );

        IconData groupIcon(MonetaryAccountGroup group) => switch (group) {
          MonetaryAccountGroup.cash =>
            isIos
                ? CupertinoIcons.money_dollar_circle
                : Icons.payments_outlined,
          MonetaryAccountGroup.bank =>
            isIos
                ? CupertinoIcons.building_2_fill
                : Icons.account_balance_outlined,
          MonetaryAccountGroup.digitalWallet =>
            isIos
                ? CupertinoIcons.device_phone_portrait
                : Icons.account_balance_wallet_outlined,
        };

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'All monetary accounts',
                          style: textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Available ${money(availableFundsCents)} · $totalCount ${totalCount == 1 ? 'account' : 'accounts'}',
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!isAdaptiveSideSheet(sheetContext))
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: groups.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No cash, bank, or digital wallet accounts found.',
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  : ListView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      children: [
                        if (restrictedFundsCents != 0)
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.secondaryContainer.withValues(
                                alpha: 0.5,
                              ),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.lock_outline_rounded,
                                  size: 18,
                                  color: colorScheme.onSecondaryContainer,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Restricted funds (${money(restrictedFundsCents)}) are excluded from available funds.',
                                    style: textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSecondaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        for (final group in groups) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                            child: Row(
                              children: [
                                Icon(
                                  groupIcon(group.group),
                                  size: 16,
                                  color: colorScheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${group.label} (${group.accounts.length})',
                                    style: textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                Text(
                                  money(group.totalCents),
                                  style: textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: group.totalCents < 0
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
                          Card(
                            color: colorScheme.surface,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                              side: BorderSide(
                                color: colorScheme.outlineVariant.withValues(
                                  alpha: 0.5,
                                ),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                for (
                                  var i = 0;
                                  i < group.accounts.length;
                                  i++
                                ) ...[
                                  if (i > 0) const Divider(height: 1),
                                  ListTile(
                                    onTap: () {
                                      final acc = group.accounts[i];
                                      Navigator.of(sheetContext).pop();
                                      Navigator.of(context).push(
                                        createAdaptivePageRoute(
                                          builder: (_) => AccountLedgerScreen(
                                            accountId: acc.id,
                                            accountName: acc.name,
                                          ),
                                        ),
                                      );
                                    },
                                    title: Text(
                                      group.accounts[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: Wrap(
                                      spacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          group.accounts[i].code,
                                          style: textTheme.bodySmall?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                        if (!group.accounts[i].isActive)
                                          Text(
                                            '· Inactive',
                                            style: textTheme.bodySmall
                                                ?.copyWith(
                                                  color: colorScheme.tertiary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                        if (group.accounts[i].isRestricted)
                                          Text(
                                            '· Restricted',
                                            style: textTheme.bodySmall
                                                ?.copyWith(
                                                  color: colorScheme.secondary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                      ],
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          money(
                                            group.accounts[i].balanceInCents,
                                          ),
                                          style: textTheme.bodyMedium?.copyWith(
                                            fontWeight: FontWeight.w700,
                                            color:
                                                group
                                                        .accounts[i]
                                                        .balanceInCents <
                                                    0
                                                ? colorScheme.error
                                                : colorScheme.onSurface,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        Icon(
                                          isIos
                                              ? CupertinoIcons.chevron_forward
                                              : Icons.chevron_right_rounded,
                                          size: 18,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final company = ref.watch(activeCompanyProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final dashAsync = ref.watch(ledgerDashboardProvider);
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return dashAsync.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Could not load dashboard: $err'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => ref.invalidate(ledgerDashboardProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (data) {
        final colorScheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        const tabular = [FontFeature.tabularFigures()];

        IconData groupIcon(MonetaryAccountGroup group) => switch (group) {
          MonetaryAccountGroup.cash =>
            isIos
                ? CupertinoIcons.money_dollar_circle
                : Icons.payments_outlined,
          MonetaryAccountGroup.bank =>
            isIos
                ? CupertinoIcons.building_2_fill
                : Icons.account_balance_outlined,
          MonetaryAccountGroup.digitalWallet =>
            isIos
                ? CupertinoIcons.device_phone_portrait
                : Icons.account_balance_wallet_outlined,
        };

        final dateGroups = <({String label, List<JournalModel> items})>[];
        for (final journal in data.recentJournals) {
          final label = _formatDateGroupHeader(journal.date);
          if (dateGroups.isNotEmpty && dateGroups.last.label == label) {
            dateGroups.last.items.add(journal);
          } else {
            dateGroups.add((label: label, items: [journal]));
          }
        }

        final content = ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          children: [
            // 1. Available Funds Hero Card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Available funds',
                          style: textTheme.labelLarge?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _showAllAccountsSheet(
                          context,
                          data.monetaryGroups,
                          data.availableFundsCents,
                          data.restrictedFundsCents,
                          money,
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('View all accounts'),
                            const SizedBox(width: 2),
                            Icon(
                              isIos
                                  ? CupertinoIcons.chevron_forward
                                  : Icons.chevron_right_rounded,
                              size: 16,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    money(data.availableFundsCents),
                    style: textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: data.availableFundsCents < 0
                          ? colorScheme.error
                          : colorScheme.onSurface,
                      fontFeatures: tabular,
                    ),
                  ),
                  if (data.restrictedFundsCents != 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Restricted funds: ${money(data.restrictedFundsCents)}',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontFeatures: tabular,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (data.monetaryGroups.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: colorScheme.outlineVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                      child: Text(
                        'No active cash, bank, or digital wallet accounts yet.',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final count = data.monetaryGroups.length;
                        final useRow =
                            count <= 2 && constraints.maxWidth >= 300;
                        if (useRow) {
                          return Row(
                            children: [
                              for (var i = 0; i < count; i++) ...[
                                if (i > 0) const SizedBox(width: 10),
                                Expanded(
                                  child: _InnerBalancePill(
                                    icon: groupIcon(
                                      data.monetaryGroups[i].group,
                                    ),
                                    label: data.monetaryGroups[i].label,
                                    countLabel:
                                        '${data.monetaryGroups[i].accounts.length} ${data.monetaryGroups[i].accounts.length == 1 ? 'account' : 'accounts'}',
                                    amount: money(
                                      data.monetaryGroups[i].totalCents,
                                    ),
                                    isNegative:
                                        data.monetaryGroups[i].totalCents < 0,
                                  ),
                                ),
                              ],
                            ],
                          );
                        }
                        return Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final group in data.monetaryGroups)
                              SizedBox(
                                width: (constraints.maxWidth - 10) / 2,
                                child: _InnerBalancePill(
                                  icon: groupIcon(group.group),
                                  label: group.label,
                                  countLabel:
                                      '${group.accounts.length} ${group.accounts.length == 1 ? 'account' : 'accounts'}',
                                  amount: money(group.totalCents),
                                  isNegative: group.totalCents < 0,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            AdaptiveCardGrid(
              maxColumns: 2,
              minCardWidth: 430,
              spacing: 10,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 2. Outstanding (To Receive & To Pay)
                    _SectionHeader(
                      title: 'Outstanding',
                      actionLabel: 'Details',
                      onAction: () => _openReceivablesPayables(context),
                    ),
                    const SizedBox(height: 4),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _CreditBentoCard(
                              title: 'To receive',
                              amount: money(data.receivablesCents),
                              subtitle:
                                  data.overdueCount > 0 && data.overdueCents > 0
                                  ? 'Overdue ${money(data.overdueCents)}'
                                  : 'Receivables',
                              subtitleIsAlert:
                                  data.overdueCount > 0 &&
                                  data.overdueCents > 0,
                              icon: isIos
                                  ? CupertinoIcons.arrow_down_left
                                  : Icons.south_west_rounded,
                              backgroundColor: colorScheme.primaryContainer
                                  .withValues(alpha: 0.5),
                              borderSide: BorderSide(
                                color: colorScheme.primary.withValues(
                                  alpha: 0.3,
                                ),
                              ),
                              iconColor: colorScheme.primary,
                              onTap: () => _openReceivablesPayables(context),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _CreditBentoCard(
                              title: 'To pay',
                              amount: money(data.payablesCents),
                              subtitle: 'Payables',
                              icon: isIos
                                  ? CupertinoIcons.arrow_up_right
                                  : Icons.north_east_rounded,
                              backgroundColor: colorScheme.surfaceContainer,
                              borderSide: BorderSide(
                                color: colorScheme.outlineVariant.withValues(
                                  alpha: 0.75,
                                ),
                              ),
                              iconColor: colorScheme.onSurfaceVariant,
                              onTap: () => _openReceivablesPayables(
                                context,
                                initialIsPayables: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 3. Financial Position (Assets & Liabilities -> Balance Sheet)
                    _SectionHeader(
                      title: 'Financial position',
                      actionLabel: 'Balance Sheet',
                      onAction: () => _openBalanceSheet(context),
                    ),
                    const SizedBox(height: 4),
                    Material(
                      color: colorScheme.surfaceContainer,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                        side: BorderSide(
                          color: colorScheme.outlineVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: IntrinsicHeight(
                        child: Row(
                          children: [
                            Expanded(
                              child: _PositionTile(
                                label: 'Assets',
                                amount: money(data.assetsCents),
                                isNegative: data.assetsCents < 0,
                                onTap: () => _openBalanceSheet(context),
                              ),
                            ),
                            VerticalDivider(
                              width: 1,
                              thickness: 1,
                              indent: 12,
                              endIndent: 12,
                              color: colorScheme.outlineVariant.withValues(
                                alpha: 0.75,
                              ),
                            ),
                            Expanded(
                              child: _PositionTile(
                                label: 'Liabilities',
                                amount: money(data.liabilitiesCents),
                                isNegative: data.liabilitiesCents < 0,
                                onTap: () => _openBalanceSheet(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),

            // 4. Business Performance
            _SectionHeader(
              title: 'Business performance',
              actionLabel: onSelectTab == null ? null : 'Reports',
              onAction: onSelectTab == null ? null : () => onSelectTab!(4),
            ),
            const SizedBox(height: 4),
            Card(
              color: colorScheme.surfaceContainer,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        children: [
                          Expanded(
                            child: _PerformanceMetric(
                              label: 'Income',
                              amount: money(data.monthIncomeCents),
                              color: colorScheme.primary,
                            ),
                          ),
                          VerticalDivider(
                            width: 16,
                            thickness: 1,
                            color: colorScheme.outlineVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                          Expanded(
                            child: _PerformanceMetric(
                              label: 'Expenses',
                              amount: money(data.monthExpensesCents),
                              color: colorScheme.tertiary,
                            ),
                          ),
                          VerticalDivider(
                            width: 16,
                            thickness: 1,
                            color: colorScheme.outlineVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                          Expanded(
                            child: _PerformanceMetric(
                              label: 'Net profit',
                              amount: money(data.monthNetProfitCents),
                              color: data.monthNetProfitCents < 0
                                  ? colorScheme.error
                                  : colorScheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _CompactMonthlyBars(months: data.monthly),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),

            // 5. Upcoming Dues
            _SectionHeader(
              title: data.overdueCents > 0
                  ? 'Upcoming dues · overdue ${money(data.overdueCents)}'
                  : 'Upcoming dues',
              actionLabel: 'View all',
              onAction: () => _openReceivablesPayables(context),
            ),
            const SizedBox(height: 4),
            if (data.dues.isEmpty)
              Card(
                color: colorScheme.surfaceContainerLow,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                  ),
                ),
                child: const ListTile(title: Text('No upcoming dues')),
              )
            else
              Card(
                color: colorScheme.surfaceContainerLow,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < data.dues.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      ListTile(
                        dense: true,
                        onTap: () => _openReceivablesPayables(context),
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: data.dues[i].overdue
                              ? colorScheme.errorContainer
                              : colorScheme.surfaceContainerHighest,
                          child: Icon(
                            data.dues[i].isReceivable
                                ? Icons.south_west_rounded
                                : Icons.north_east_rounded,
                            size: 16,
                            color: data.dues[i].overdue
                                ? colorScheme.onErrorContainer
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                        title: Text(
                          data.dues[i].name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${data.dues[i].number} · ${data.dues[i].overdue ? 'Overdue' : 'Due ${DateFormatter.formatShortDate(data.dues[i].dueDate)}'}',
                          style: TextStyle(
                            color: data.dues[i].overdue
                                ? colorScheme.error
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: Text(
                          money(data.dues[i].amount),
                          style: TextStyle(
                            color: data.dues[i].overdue
                                ? colorScheme.error
                                : colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                            fontFeatures: tabular,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 10),

            // 6. Recent Transactions (Grouped by Date)
            _SectionHeader(
              title: 'Recent transactions',
              actionLabel: onViewTransactions == null ? null : 'See all',
              onAction: onViewTransactions,
            ),
            const SizedBox(height: 4),
            if (data.recentJournals.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                  ),
                ),
                child: const Text('No posted transactions yet.'),
              )
            else
              for (final group in dateGroups) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                  child: Text(
                    group.label,
                    style: textTheme.labelMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.75),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < group.items.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 68,
                            endIndent: 16,
                            color: colorScheme.outlineVariant.withValues(
                              alpha: 0.4,
                            ),
                          ),
                        _RecentTransactionRow(
                          journal: group.items[i],
                          voucher: data.vouchersById[group.items[i].voucherId],
                          summary: data
                              .summariesByVoucherId[group.items[i].voucherId],
                          currencyCode: company.currencyCode,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
          ],
        );
        return AdaptiveContentWidth(maxWidth: 1040, child: content);
      },
    );
  }
}

String _formatDateGroupHeader(DateTime date) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(date.year, date.month, date.day);
  final diff = today.difference(target).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return DateFormatter.formatShortDate(date);
}

String _recentTitle(JournalModel journal, VoucherTableData? voucher) =>
    voucher?.partyName ??
    journal.narration ??
    voucher?.voucherNumber ??
    journal.journalNumber;

class _InnerBalancePill extends StatelessWidget {
  const _InnerBalancePill({
    required this.icon,
    required this.label,
    required this.countLabel,
    required this.amount,
    this.isNegative = false,
  });

  final IconData icon;
  final String label;
  final String countLabel;
  final String amount;
  final bool isNegative;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.75),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  amount,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: isNegative
                        ? colorScheme.error
                        : colorScheme.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  countLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CreditBentoCard extends StatelessWidget {
  const _CreditBentoCard({
    required this.title,
    required this.amount,
    required this.subtitle,
    required this.icon,
    required this.backgroundColor,
    required this.iconColor,
    this.subtitleIsAlert = false,
    this.borderSide,
    this.onTap,
  });

  final String title;
  final String amount;
  final String subtitle;
  final IconData icon;
  final Color backgroundColor;
  final Color iconColor;
  final bool subtitleIsAlert;
  final BorderSide? borderSide;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: backgroundColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: borderSide ?? BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(icon, size: 18, color: iconColor),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                amount,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.labelSmall?.copyWith(
                  color: subtitleIsAlert
                      ? colorScheme.error
                      : colorScheme.onSurfaceVariant,
                  fontWeight: subtitleIsAlert ? FontWeight.w600 : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentTransactionRow extends ConsumerWidget {
  const _RecentTransactionRow({
    required this.journal,
    required this.voucher,
    required this.summary,
    required this.currencyCode,
  });

  final JournalModel journal;
  final VoucherTableData? voucher;
  final VoucherSettlementSummary? summary;
  final String currencyCode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final typeName = voucher?.type ?? '';
    final parsedType = VoucherType.values
        .where((t) => t.name == typeName)
        .firstOrNull;
    final isIncoming =
        typeName == 'receipt' || typeName == 'income' || typeName == 'sales';
    final isTransfer =
        voucher == null || typeName == 'contra' || typeName == 'journal';
    final isObligation =
        (typeName == 'sales' || typeName == 'purchase') &&
        voucher?.paymentMode == 'credit';

    final typeLabel = switch (typeName) {
      'sales' => 'To Receive',
      'purchase' => 'To Pay',
      'receipt' => 'Received',
      'payment' => 'Paid',
      'contra' => 'Transfer',
      'journal' => 'Journal',
      'income' => 'Income',
      'expense' => 'Expense',
      _ => 'Journal',
    };

    String? statusBadge;
    if (voucher != null && isObligation) {
      final outstanding =
          summary?.outstandingInCents ?? voucher!.totalAmountInCents;
      final settled = summary?.allocatedInCents ?? 0;
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final isOverdue =
          outstanding > 0 &&
          voucher!.dueDate != null &&
          voucher!.dueDate!.isBefore(today);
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
      title: _recentTitle(journal, voucher),
      actionLabel: typeLabel,
      date: journal.date,
      amountInCents: journal.totalAmountInCents,
      currencyCode: currencyCode,
      isIncoming: isIncoming,
      isObligation: isObligation,
      voucherType: parsedType ?? VoucherType.journal,
      isTransfer: isTransfer,
      statusBadge: statusBadge,
      onTap: () {
        final vouchers =
            ref.read(vouchersListProvider(null)).asData?.value ??
            const <VoucherModel>[];
        final matchedVoucher = voucher == null
            ? null
            : vouchers.where((v) => v.id == voucher!.id).firstOrNull;
        showLedgerTransactionDetailSheet(
          context: context,
          ref: ref,
          voucher: matchedVoucher,
          journal: matchedVoucher == null ? journal : null,
        );
      },
    );
  }
}

class _PositionTile extends StatelessWidget {
  const _PositionTile({
    required this.label,
    required this.amount,
    this.isNegative = false,
    this.onTap,
  });

  final String label;
  final String amount;
  final bool isNegative;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            Text(
              amount,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: isNegative ? colors.error : colors.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PerformanceMetric extends StatelessWidget {
  const _PerformanceMetric({
    required this.label,
    required this.amount,
    required this.color,
  });

  final String label;
  final String amount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(
          amount,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _CompactMonthlyBars extends StatelessWidget {
  const _CompactMonthlyBars({required this.months});
  final List<({String label, int income, int expenses})> months;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final maxValue = months.fold<int>(
      1,
      (maxValue, month) => [
        maxValue,
        month.income,
        month.expenses,
      ].reduce((a, b) => a > b ? a : b),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 84,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final month in months)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: _ChartBar(
                                  value: month.income,
                                  maxValue: maxValue,
                                  color: colors.primary,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Expanded(
                                child: _ChartBar(
                                  value: month.expenses,
                                  maxValue: maxValue,
                                  color: colors.tertiary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          month.label,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          children: [
            _ChartLegend(color: colors.primary, label: 'Income'),
            _ChartLegend(color: colors.tertiary, label: 'Expenses'),
          ],
        ),
      ],
    );
  }
}

class MonthlyIncomeExpenseChart extends StatelessWidget {
  const MonthlyIncomeExpenseChart({
    super.key,
    required this.months,
    required this.money,
  });
  final List<({String label, int income, int expenses})> months;
  final String Function(int) money;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: colors.surfaceContainerLow,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Income & expenses',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            _CompactMonthlyBars(months: months),
            if (months.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Current month · ${money(months.last.income)} income · ${money(months.last.expenses)} expenses',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ChartBar extends StatelessWidget {
  const _ChartBar({
    required this.value,
    required this.maxValue,
    required this.color,
  });
  final int value;
  final int maxValue;
  final Color color;
  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: value == 0 ? 0.02 : (value / maxValue).clamp(0.02, 1.0),
    child: Container(
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
      ),
    ),
  );
}

class _ChartLegend extends StatelessWidget {
  const _ChartLegend({required this.color, required this.label});
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(label, style: Theme.of(context).textTheme.labelSmall),
    ],
  );
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.actionLabel, this.onAction});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (actionLabel != null && onAction != null)
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(actionLabel!),
                const SizedBox(width: 2),
                Icon(
                  isIos
                      ? CupertinoIcons.chevron_forward
                      : Icons.chevron_right_rounded,
                  size: 16,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
