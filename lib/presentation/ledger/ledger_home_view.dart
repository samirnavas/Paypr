import 'package:drift/drift.dart' hide Column;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../data/local/database.dart' show JournalTableData, VoucherTableData;
import '../../data/local/ledger_entry_balance.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import 'manual_journal_screen.dart';
import 'voucher_composer_screen.dart';

final ledgerDashboardProvider = FutureProvider.autoDispose((ref) async {
  ref.watch(ledgerFinancialUpdatesProvider);
  final companyId = ref.watch(activeCompanyIdProvider);
  final db = ref.watch(appDatabaseProvider);
  final tradePositions = ref.watch(ledgerTradePositionsProvider.future);
  final liveBalances = await readLedgerAccountBalances(db, companyId);
  final liquidityAccounts =
      await (db.select(db.accounts)..where(
            (account) =>
                account.companyId.equals(companyId) &
                account.type.equals('asset') &
                account.isDeleted.equals(false),
          ))
          .get();
  final cashId = '${companyId}_${DefaultAccounts.cashId}';
  final bankId = '${companyId}_${DefaultAccounts.bankId}';
  final cashName = RegExp(r'\bcash\b', caseSensitive: false);
  final bankName = RegExp(r'\b(bank|upi|wallet)\b', caseSensitive: false);
  var cash = 0;
  var bank = 0;
  for (final account in liquidityAccounts) {
    final amount = liveBalances[account.id] ?? 0;
    if (account.id == bankId || bankName.hasMatch(account.name)) {
      bank += amount;
    } else if (account.id == cashId || cashName.hasMatch(account.name)) {
      cash += amount;
    } else if (account.kind == 'wallet' || account.code.startsWith('10')) {
      bank += amount;
    }
  }

  final journalRows =
      await (db.select(db.journals)
            ..where(
              (t) =>
                  t.companyId.equals(companyId) &
                  t.isDeleted.equals(false) &
                  t.status.equals('posted'),
            )
            ..orderBy([
              (t) => OrderingTerm.desc(t.date),
              (t) => OrderingTerm.desc(t.createdAt),
            ])
            ..limit(6))
          .get();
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
    cashCents: cash,
    bankCents: bank,
    receivablesCents: total((trade) => trade.receivables),
    payablesCents: total((trade) => trade.payables),
    customerAdvances: total((trade) => trade.customerAdvances),
    supplierAdvances: total((trade) => trade.supplierAdvances),
    vouchersById: {for (final voucher in vouchers) voucher.id: voucher},
    recentJournals: journalRows,
  );
});

class LedgerHomeView extends ConsumerWidget {
  const LedgerHomeView({
    super.key,
    this.onViewTransactions,
    this.onSelectTab,
  });

  final VoidCallback? onViewTransactions;
  final ValueChanged<int>? onSelectTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final company = ref.watch(activeCompanyProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final dashAsync = ref.watch(ledgerDashboardProvider);
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return dashAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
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
        final availableCents = data.cashCents + data.bankCents;
        const tabular = [FontFeature.tabularFigures()];

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 88),
          children: [
            // Hero Balance Card (Bento Grid Top)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Available balance',
                    style: textTheme.labelLarge?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    money(availableCents),
                    style: textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: tabular,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _InnerBalancePill(
                          icon: isIos
                              ? CupertinoIcons.money_dollar_circle
                              : Icons.payments_outlined,
                          label: 'Cash in hand',
                          amount: money(data.cashCents),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _InnerBalancePill(
                          icon: isIos
                              ? CupertinoIcons.building_2_fill
                              : Icons.account_balance_outlined,
                          label: 'Bank balance',
                          amount: money(data.bankCents),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // Split Credit Row
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _CreditBentoCard(
                      title: 'Total debtors',
                      amount: money(data.receivablesCents),
                      subtitle: 'To receive',
                      icon: Icons.south_west_rounded,
                      backgroundColor: colorScheme.primaryContainer.withValues(
                        alpha: 0.5,
                      ),
                      iconColor: colorScheme.primary,
                      onTap: onSelectTab == null ? null : () => onSelectTab!(1),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _CreditBentoCard(
                      title: 'Total creditors',
                      amount: money(data.payablesCents),
                      subtitle: 'To pay',
                      icon: Icons.north_east_rounded,
                      backgroundColor: colorScheme.surfaceContainerLow,
                      borderSide: BorderSide(
                        color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      iconColor: colorScheme.onSurfaceVariant,
                      onTap: onSelectTab == null ? null : () => onSelectTab!(2),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // Quick Actions Row (Transfer & Journal)
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const VoucherComposerScreen(
                          initialType: VoucherType.contra,
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('Transfer'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const ManualJournalScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.menu_book_outlined, size: 18),
                    label: const Text('Journal'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _SectionHeader(
              title: 'Recent transactions',
              actionLabel: onViewTransactions == null ? null : 'See all',
              onAction: onViewTransactions,
            ),
            const SizedBox(height: 8),
            if (data.recentJournals.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text('No posted transactions yet.'),
              )
            else
              Container(
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < data.recentJournals.length; i++) ...[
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
                        journal: data.recentJournals[i],
                        voucher:
                            data.vouchersById[data.recentJournals[i].voucherId],
                        money: money,
                      ),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

String _recentTitle(JournalTableData journal, VoucherTableData? voucher) =>
    voucher?.partyName ??
    journal.narration ??
    voucher?.voucherNumber ??
    journal.journalNumber;

class _InnerBalancePill extends StatelessWidget {
  const _InnerBalancePill({
    required this.icon,
    required this.label,
    required this.amount,
  });

  final IconData icon;
  final String label;
  final String amount;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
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
                    fontFeatures: const [FontFeature.tabularFigures()],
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
    this.borderSide,
    this.onTap,
  });

  final String title;
  final String amount;
  final String subtitle;
  final IconData icon;
  final Color backgroundColor;
  final Color iconColor;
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
                style: textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentTransactionRow extends StatelessWidget {
  const _RecentTransactionRow({
    required this.journal,
    required this.voucher,
    required this.money,
  });

  final JournalTableData journal;
  final VoucherTableData? voucher;
  final String Function(int cents) money;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final typeName = voucher?.type ?? '';
    final isIncoming =
        typeName == 'receipt' || typeName == 'income' || typeName == 'sales';
    final isTransfer = typeName == 'contra' || typeName == 'journal';

    final typeLabel = switch (typeName) {
      'sales' => 'To Receive',
      'purchase' => 'To Pay',
      'receipt' => 'Received',
      'payment' => 'Paid',
      'contra' => 'Transfer',
      'journal' => 'Journal',
      'income' => 'Income',
      'expense' => 'Expense',
      _ => 'Entry',
    };

    final icon = isTransfer
        ? Icons.swap_horiz_rounded
        : (isIncoming ? Icons.south_west_rounded : Icons.north_east_rounded);
    final badgeBackground = isIncoming
        ? colorScheme.primaryContainer
        : (isTransfer
              ? colorScheme.tertiary.withValues(alpha: 0.12)
              : colorScheme.onSurfaceVariant.withValues(alpha: 0.12));
    final badgeIconColor = isIncoming
        ? colorScheme.onPrimaryContainer
        : (isTransfer ? colorScheme.tertiary : colorScheme.onSurfaceVariant);
    final amountText = isIncoming
        ? '+ ${money(journal.totalAmountInCents)}'
        : money(journal.totalAmountInCents);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: badgeBackground,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 20, color: badgeIconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _recentTitle(journal, voucher),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${DateFormatter.formatShortDate(journal.date)} · $typeLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            amountText,
            style: textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: isIncoming ? colorScheme.primary : colorScheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.actionLabel, this.onAction});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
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
          TextButton(onPressed: onAction, child: Text(actionLabel!)),
      ],
    );
  }
}
