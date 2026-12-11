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
import '../../core/widgets/adaptive_button.dart';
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
  const LedgerHomeView({super.key, this.onViewTransactions});

  final VoidCallback? onViewTransactions;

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
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          children: [
            _BalanceSection(
              title: 'Balances',
              balances: [
                ('Cash in hand', money(data.cashCents)),
                ('Bank balance', money(data.bankCents)),
                ('Total debtors', money(data.receivablesCents)),
                ('Total creditors', money(data.payablesCents)),
              ],
            ),
            const SizedBox(height: 12),
            for (final pair in [
              [
                ('To Receive', VoucherType.sales),
                ('To Pay', VoucherType.purchase),
              ],
              [
                ('Received', VoucherType.receipt),
                ('Paid', VoucherType.payment),
              ],
            ]) ...[
              Row(
                children: [
                  for (var i = 0; i < pair.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: AdaptiveButton(
                        onPressed: () => Navigator.of(context).push(
                          createAdaptivePageRoute(
                            builder: (_) =>
                                VoucherComposerScreen(initialType: pair[i].$2),
                          ),
                        ),
                        child: Text(pair[i].$1),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (isIos) ...[
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const VoucherComposerScreen(
                          initialType: VoucherType.contra,
                        ),
                      ),
                    ),
                    child: const Text('Transfer'),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const ManualJournalScreen(),
                      ),
                    ),
                    child: const Text('Journal'),
                  ),
                ] else ...[
                  TextButton.icon(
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
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const ManualJournalScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.menu_book_outlined, size: 18),
                    label: const Text('Journal'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            _SectionHeader(
              title: 'Recent transactions',
              actionLabel: onViewTransactions == null ? null : 'See all',
              onAction: onViewTransactions,
            ),
            if (data.recentJournals.isEmpty)
              const Card(
                elevation: 0,
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No posted transactions yet.'),
                ),
              )
            else if (isIos)
              CupertinoListSection.insetGrouped(
                margin: const EdgeInsets.only(top: 8),
                children: [
                  for (final journal in data.recentJournals)
                    CupertinoListTile(
                      title: Text(
                        _recentTitle(
                          journal,
                          data.vouchersById[journal.voucherId],
                        ),
                      ),
                      subtitle: Text(
                        DateFormatter.formatShortDate(journal.date),
                      ),
                      additionalInfo: Text(money(journal.totalAmountInCents)),
                    ),
                ],
              )
            else
              for (final journal in data.recentJournals)
                Card(
                  elevation: 0,
                  child: ListTile(
                    title: Text(
                      _recentTitle(
                        journal,
                        data.vouchersById[journal.voucherId],
                      ),
                    ),
                    subtitle: Text(DateFormatter.formatShortDate(journal.date)),
                    trailing: Text(money(journal.totalAmountInCents)),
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

class _BalanceSection extends StatelessWidget {
  const _BalanceSection({required this.title, required this.balances});
  final String title;
  final List<(String, String)> balances;

  @override
  Widget build(BuildContext context) {
    if (AdaptiveThemeHelper.isIos(context)) {
      return CupertinoListSection.insetGrouped(
        margin: const EdgeInsets.only(bottom: 12),
        header: Text(title),
        children: [
          for (final (label, amount) in balances)
            CupertinoListTile(title: Text(label), additionalInfo: Text(amount)),
        ],
      );
    }
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(title, style: theme.textTheme.titleMedium),
            ),
            for (final (label, amount) in balances)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Expanded(child: Text(label)),
                    const SizedBox(width: 12),
                    Flexible(child: Text(amount, textAlign: TextAlign.end)),
                  ],
                ),
              ),
          ],
        ),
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
