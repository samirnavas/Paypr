import 'package:drift/drift.dart' hide Column;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../data/local/ledger_entry_balance.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/voucher_providers.dart';
import '../reports/receivables_payables_screen.dart';
import 'manual_journal_screen.dart';
import 'voucher_composer_screen.dart';

typedef _MonthPoint = ({String label, int incomeCents, int expenseCents});

final ledgerDashboardProvider = FutureProvider.autoDispose((ref) async {
  ref.watch(ledgerUpdatesStreamProvider);
  final companyId = ref.watch(activeCompanyIdProvider);
  final db = ref.watch(appDatabaseProvider);
  final voucherRepo = ref.watch(voucherRepositoryProvider);

  final accountRows = await (db.select(db.accounts)
        ..where((t) => t.companyId.equals(companyId) & t.isDeleted.equals(false)))
      .get();
  final liveBalances = await readLedgerAccountBalances(db, companyId);
  final accounts = [
    for (final r in accountRows)
      AccountModel(
        id: r.id,
        companyId: r.companyId,
        code: r.code,
        name: r.name,
        type: AccountType.values.firstWhere(
          (e) => e.name.toLowerCase() == r.type.toLowerCase(),
          orElse: () => AccountType.asset,
        ),
        parentAccountId: r.parentAccountId,
        isSystem: r.isSystem,
        isActive: r.isActive,
        description: r.description,
        currentBalanceInCents: liveBalances[r.id] ?? r.currentBalanceInCents,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
      ),
  ];

  final journalRows = await (db.select(db.journals)
        ..where((t) =>
            t.companyId.equals(companyId) &
            t.isDeleted.equals(false) &
            t.status.equals('posted'))
        ..orderBy([
          (t) => OrderingTerm.desc(t.date),
          (t) => OrderingTerm.desc(t.createdAt),
        ]))
      .get();
  final lineRows = await (db.select(db.journalLines)
        ..where((t) => t.companyId.equals(companyId) & t.isDeleted.equals(false)))
      .get();
  final linesByJournal = <String, List<JournalLineModel>>{};
  for (final l in lineRows) {
    linesByJournal.putIfAbsent(l.journalId, () => []).add(
          JournalLineModel(
            id: l.id,
            companyId: l.companyId,
            journalId: l.journalId,
            accountId: l.accountId,
            partyId: l.partyId,
            debitInCents: l.debitInCents,
            creditInCents: l.creditInCents,
            narration: l.narration,
            createdAt: l.createdAt,
            updatedAt: l.updatedAt,
          ),
        );
  }
  final journals = [
    for (final j in journalRows)
      JournalModel(
        id: j.id,
        companyId: j.companyId,
        journalNumber: j.journalNumber,
        voucherId: j.voucherId,
        date: j.date,
        narration: j.narration,
        totalAmountInCents: j.totalAmountInCents,
        status: j.status,
        lines: linesByJournal[j.id] ?? const [],
        createdAt: j.createdAt,
        updatedAt: j.updatedAt,
      ),
  ];

  final vouchers = await voucherRepo.getVouchers(status: VoucherStatus.posted);
  final summaries = await voucherRepo.getVoucherSettlementSummaries();

  var cashBankCents = 0;
  var assetsCents = 0;
  var liabilitiesCents = 0;
  var incomeCents = 0;
  var expensesCents = 0;
  var receivablesCents = 0;
  var payablesCents = 0;

  final accountById = {for (final a in accounts) a.id: a};
  for (final a in accounts) {
    final bal = a.currentBalanceInCents;
    switch (a.type) {
      case AccountType.asset:
        assetsCents += bal;
        final n = a.name.toLowerCase();
        if (a.code.startsWith('10') ||
            n.contains('cash') ||
            n.contains('bank') ||
            n.contains('wallet') ||
            n.contains('upi')) {
          cashBankCents += bal;
        }
        if (a.code == '1100' || n.contains('receivable')) {
          receivablesCents += bal;
        }
        break;
      case AccountType.liability:
        liabilitiesCents += bal;
        final n = a.name.toLowerCase();
        if (a.code == '2000' || n.contains('payable')) {
          payablesCents += bal;
        }
        break;
      case AccountType.income:
        incomeCents += bal;
        break;
      case AccountType.expense:
        expensesCents += bal;
        break;
      case AccountType.equity:
        break;
    }
  }

  // Monthly Income vs Expense (last 6 months from posted journal lines)
  final now = DateTime.now();
  final months = List.generate(6, (idx) {
    final d = DateTime(now.year, now.month - (5 - idx), 1);
    return d;
  });
  final incomeByMonth = <String, int>{};
  final expenseByMonth = <String, int>{};
  for (final j in journals) {
    final key = '${j.date.year}-${j.date.month}';
    for (final l in j.lines) {
      final acc = accountById[l.accountId];
      if (acc == null) continue;
      if (acc.type == AccountType.income) {
        incomeByMonth[key] =
            (incomeByMonth[key] ?? 0) + (l.creditInCents - l.debitInCents);
      } else if (acc.type == AccountType.expense) {
        expenseByMonth[key] =
            (expenseByMonth[key] ?? 0) + (l.debitInCents - l.creditInCents);
      }
    }
  }
  final chartPoints = <_MonthPoint>[
    for (final m in months)
      (
        label: DateFormat('MMM').format(m),
        incomeCents: (incomeByMonth['${m.year}-${m.month}'] ?? 0).clamp(0, 1 << 50),
        expenseCents: (expenseByMonth['${m.year}-${m.month}'] ?? 0).clamp(0, 1 << 50),
      ),
  ];

  // Upcoming dues (open sales invoices & purchase bills)
  final openDues = <({VoucherModel voucher, int outstandingCents})>[];
  for (final v in vouchers) {
    if (v.type != VoucherType.sales && v.type != VoucherType.purchase) continue;
    final open = summaries[v.id]?.outstandingInCents ?? v.totalAmountInCents;
    if (open > 0) {
      openDues.add((voucher: v, outstandingCents: open));
    }
  }
  openDues.sort((a, b) => (a.voucher.dueDate ?? a.voucher.date)
      .compareTo(b.voucher.dueDate ?? b.voucher.date));

  return (
    cashBankCents: cashBankCents,
    receivablesCents: receivablesCents,
    payablesCents: payablesCents,
    incomeCents: incomeCents,
    expensesCents: expensesCents,
    assetsCents: assetsCents,
    liabilitiesCents: liabilitiesCents,
    chartPoints: chartPoints,
    upcomingDues: openDues.take(5).toList(),
    recentJournals: journals.take(6).toList(),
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
            _QuickActionsRow(),
            const SizedBox(height: 16),
            _KpiGrid(
              money: money,
              cashBankCents: data.cashBankCents,
              receivablesCents: data.receivablesCents,
              payablesCents: data.payablesCents,
              incomeCents: data.incomeCents,
              expensesCents: data.expensesCents,
              assetsCents: data.assetsCents,
              liabilitiesCents: data.liabilitiesCents,
            ),
            const SizedBox(height: 16),
            _MonthlyChartCard(points: data.chartPoints, money: money),
            const SizedBox(height: 16),
            _SectionHeader(
              title: 'Upcoming dues',
              actionLabel: 'View all',
              onAction: () => Navigator.of(context).push(
                createAdaptivePageRoute(
                  builder: (_) => const ReceivablesPayablesScreen(),
                ),
              ),
            ),
            if (data.upcomingDues.isEmpty)
              const Card(
                elevation: 0,
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No open invoices or bills due.'),
                ),
              )
            else
              for (final due in data.upcomingDues)
                Card(
                  elevation: 0,
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(
                      due.voucher.type == VoucherType.sales
                          ? (isIos
                              ? CupertinoIcons.arrow_down_left
                              : Icons.call_received)
                          : (isIos
                              ? CupertinoIcons.arrow_up_right
                              : Icons.call_made),
                    ),
                    title: Text(
                      '${due.voucher.voucherNumber} · ${due.voucher.partyName ?? 'Party'}',
                    ),
                    subtitle: Text(
                      'Due ${DateFormatter.formatShortDate(due.voucher.dueDate ?? due.voucher.date)}',
                    ),
                    trailing: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) => VoucherComposerScreen(
                            initialType: due.voucher.type == VoucherType.sales
                                ? VoucherType.receipt
                                : VoucherType.payment,
                            initialPartyId: due.voucher.partyId,
                            initialAllocateVoucherId: due.voucher.id,
                          ),
                        ),
                      ),
                      child: Text('Settle ${money(due.outstandingCents)}'),
                    ),
                  ),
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
            else
              for (final JournalModel j in data.recentJournals)
                Card(
                  elevation: 0,
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text(
                      j.narration?.isNotEmpty == true
                          ? j.narration!
                          : j.journalNumber,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${DateFormatter.formatShortDate(j.date)} · ${j.journalNumber}',
                    ),
                    trailing: Text(
                      money(j.totalAmountInCents),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _QuickActionsRow extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    void openVoucher(VoucherType type) => Navigator.of(context).push(
      createAdaptivePageRoute(
        builder: (_) => VoucherComposerScreen(initialType: type),
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ActionChip(
            onPressed: () => openVoucher(VoucherType.receipt),
            avatar: const Icon(Icons.call_received, size: 18),
            label: const Text('Receipt'),
          ),
          const SizedBox(width: 8),
          ActionChip(
            onPressed: () => openVoucher(VoucherType.payment),
            avatar: const Icon(Icons.call_made, size: 18),
            label: const Text('Payment'),
          ),
          const SizedBox(width: 8),
          ActionChip(
            onPressed: () => openVoucher(VoucherType.sales),
            avatar: const Icon(Icons.receipt_outlined, size: 18),
            label: const Text('Invoice'),
          ),
          const SizedBox(width: 8),
          ActionChip(
            onPressed: () => openVoucher(VoucherType.purchase),
            avatar: const Icon(Icons.shopping_bag_outlined, size: 18),
            label: const Text('Bill'),
          ),
          const SizedBox(width: 8),
          ActionChip(
            onPressed: () => openVoucher(VoucherType.contra),
            avatar: const Icon(Icons.swap_horiz, size: 18),
            label: const Text('Contra'),
          ),
          const SizedBox(width: 8),
          ActionChip(
            onPressed: () => Navigator.of(context).push(
              createAdaptivePageRoute(builder: (_) => const ManualJournalScreen()),
            ),
            avatar: const Icon(Icons.menu_book_outlined, size: 18),
            label: const Text('Journal'),
          ),
        ],
      ),
    );
  }
}

class _KpiGrid extends StatelessWidget {
  const _KpiGrid({
    required this.money,
    required this.cashBankCents,
    required this.receivablesCents,
    required this.payablesCents,
    required this.incomeCents,
    required this.expensesCents,
    required this.assetsCents,
    required this.liabilitiesCents,
  });

  final String Function(int) money;
  final int cashBankCents;
  final int receivablesCents;
  final int payablesCents;
  final int incomeCents;
  final int expensesCents;
  final int assetsCents;
  final int liabilitiesCents;

  @override
  Widget build(BuildContext context) {
    final items = [
      ('Cash & Bank', money(cashBankCents)),
      ('Receivables', money(receivablesCents)),
      ('Payables', money(payablesCents)),
      ('Income', money(incomeCents)),
      ('Expenses', money(expensesCents)),
      ('Assets', money(assetsCents)),
      ('Liabilities', money(liabilitiesCents)),
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final item in items)
          SizedBox(
            width: 165,
            child: Card(
              elevation: 0,
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.$1,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.$2,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _MonthlyChartCard extends StatelessWidget {
  const _MonthlyChartCard({required this.points, required this.money});

  final List<_MonthPoint> points;
  final String Function(int) money;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    var maxVal = 1;
    for (final p in points) {
      if (p.incomeCents > maxVal) maxVal = p.incomeCents;
      if (p.expenseCents > maxVal) maxVal = p.expenseCents;
    }
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Monthly Income vs Expense',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                _LegendDot(color: scheme.primary, label: 'Income'),
                const SizedBox(width: 10),
                _LegendDot(color: scheme.error, label: 'Expense'),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 110,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final p in points)
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                _Bar(
                                  fraction: p.incomeCents / maxVal,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 4),
                                _Bar(
                                  fraction: p.expenseCents / maxVal,
                                  color: scheme.error,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            p.label,
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.fraction, required this.color});
  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final h = (fraction.clamp(0.0, 1.0) * 76).clamp(4.0, 76.0);
    return Container(
      width: 10,
      height: h,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const Spacer(),
        if (actionLabel != null && onAction != null)
          TextButton(onPressed: onAction, child: Text(actionLabel!)),
      ],
    );
  }
}
