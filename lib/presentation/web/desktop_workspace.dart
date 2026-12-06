import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/constants/colors.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/paypr_logo.dart';
import '../../data/models/company_mode.dart';
import '../../data/models/voucher_model.dart';
import '../expense/accounts_screen.dart';
import '../expense/budgets_screen.dart';
import '../expense/expense_reports_screen.dart';
import '../expense/quick_add_transaction_sheet.dart';
import '../expense/recurring_screen.dart';
import '../expense/transaction_details_screen.dart';
import '../expense/transactions_screen.dart';
import '../home/company_switcher_sheet.dart';
import '../home/sync_settings_sheet.dart';
import '../providers/company_providers.dart';
import '../providers/expense_providers.dart';
import '../settings/settings_screen.dart';
import '../widgets/adaptive_sync_indicator.dart';

enum _Page {
  overview('Overview', Icons.space_dashboard_outlined),
  transactions('Transactions', Icons.receipt_long_outlined),
  wallets('Wallets', Icons.account_balance_wallet_outlined),
  budgets('Budgets', Icons.pie_chart_outline),
  recurring('Recurring', Icons.event_repeat_outlined),
  reports('Reports', Icons.bar_chart_rounded),
  settings('Settings', Icons.settings_outlined);

  const _Page(this.label, this.icon);
  final String label;
  final IconData icon;
}

class DesktopWorkspace extends ConsumerStatefulWidget {
  const DesktopWorkspace({super.key});

  @override
  ConsumerState<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends ConsumerState<DesktopWorkspace> {
  final _search = FocusNode(debugLabel: 'Search transactions');
  _Page _page = _Page.overview;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _openSearch() {
    setState(() => _page = _Page.transactions);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _search.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final colors = Theme.of(context).colorScheme;
    final pages = [
      _Page.overview,
      _Page.transactions,
      _Page.wallets,
      if (company.isModuleEnabled(AppModule.budgets)) _Page.budgets,
      if (company.isModuleEnabled(AppModule.recurring)) _Page.recurring,
      _Page.reports,
      _Page.settings,
    ];
    final page = pages.contains(_page) ? _page : _Page.overview;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): _openSearch,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 220,
                child: Material(
                  color: colors.surfaceContainerLow,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                        child: Row(
                          children: [
                            const PayprLogo(size: 32),
                            const SizedBox(width: 12),
                            Text(
                              'Paypr',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Tooltip(
                          message: 'Switch workspace',
                          child: OutlinedButton.icon(
                            onPressed: () => CompanySwitcherSheet.show(context),
                            icon: const Icon(Icons.swap_horiz),
                            label: Text(
                              company.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Expanded(
                        child: NavigationDrawer(
                          backgroundColor: colors.surfaceContainerLow,
                          selectedIndex: pages.indexOf(page),
                          onDestinationSelected: (index) =>
                              setState(() => _page = pages[index]),
                          children: [
                            for (final item in pages)
                              NavigationDrawerDestination(
                                icon: Icon(item.icon),
                                label: Text(item.label),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: AdaptiveSyncIndicator(
                            onTap: () => SyncSettingsSheet.show(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: switch (page) {
                  _Page.overview => _Overview(
                    onViewTransactions: () =>
                        setState(() => _page = _Page.transactions),
                  ),
                  _Page.transactions => _Transactions(searchFocus: _search),
                  _Page.wallets => const _DesktopModule(ExpenseAccountsScreen()),
                  _Page.budgets => const _DesktopModule(BudgetsScreen()),
                  _Page.recurring => const _DesktopModule(RecurringScreen()),
                  _Page.reports => const _DesktopModule(ExpenseReportsScreen()),
                  _Page.settings => const _DesktopModule(SettingsScreen()),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopModule extends StatelessWidget {
  const _DesktopModule(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 960),
      child: SizedBox.expand(child: child),
    ),
  );
}

class _WorkspaceContent extends StatelessWidget {
  const _WorkspaceContent({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1400),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    ),
  );
}

class _WorkspaceHeader extends StatelessWidget {
  const _WorkspaceHeader(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.headlineMedium),
        ),
      ),
      FilledButton.icon(
        onPressed: () => QuickAddTransactionSheet.show(context),
        icon: const Icon(Icons.add),
        label: const Text('New transaction'),
      ),
    ],
  );
}

class _MonthControl extends ConsumerWidget {
  const _MonthControl();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(selectedMonthProvider);
    void move(int delta) => ref
        .read(selectedMonthProvider.notifier)
        .setMonth(DateTime(month.year, month.month + delta));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Previous month',
          onPressed: () => move(-1),
          icon: const Icon(Icons.chevron_left),
        ),
        Text(DateFormat.yMMMM().format(month)),
        IconButton(
          tooltip: 'Next month',
          onPressed: () => move(1),
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }
}

class _Overview extends ConsumerWidget {
  const _Overview({required this.onViewTransactions});
  final VoidCallback onViewTransactions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currency = ref.watch(
      activeCompanyProvider.select((c) => c.currencyCode),
    );
    final categories = ref.watch(categoriesProvider).asData?.value ?? [];
    final summary = ref.watch(monthSummaryProvider);
    final recent = ref.watch(dashboardRecentTransactionsProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    String amount(int value) =>
        CurrencyFormatter.format(value, currencyCode: currency);
    return _WorkspaceContent(
      children: [
        const _WorkspaceHeader('Overview'),
        const SizedBox(height: 12),
        const Align(alignment: Alignment.centerLeft, child: _MonthControl()),
        const SizedBox(height: 16),
        summary.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(monthSummaryProvider),
            child: const Text('Retry monthly summary'),
          ),
          data: (data) {
            final totals = data.expenseCategoryTotalsInCents.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value));
            final names = {
              for (final category in categories) category.id: category.name,
            };
            return Column(
              children: [
                Row(
                  children: [
                    for (final (label, value, icon, color) in [
                      (
                        'Net cash flow',
                        data.net,
                        Icons.account_balance_outlined,
                        colors.primary,
                      ),
                      ('Income', data.income, Icons.south_west, colors.income),
                      (
                        'Expenses',
                        data.expense,
                        Icons.north_east,
                        colors.expense,
                      ),
                    ])
                      Expanded(
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(icon, color: color),
                                const SizedBox(height: 12),
                                Text(label),
                                const SizedBox(height: 4),
                                Text(
                                  amount(value),
                                  style: theme.textTheme.headlineSmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final chart = _Panel(
                      title: 'Spending by category',
                      children: [
                        if (totals.isEmpty)
                          const Text('No spending this month.'),
                        for (final entry in totals.take(6)) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 12, bottom: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    names[entry.key] ?? 'Uncategorized',
                                  ),
                                ),
                                Text(amount(entry.value)),
                              ],
                            ),
                          ),
                          LinearProgressIndicator(
                            value: data.expense <= 0
                                ? 0
                                : (entry.value / data.expense).clamp(0.0, 1.0),
                            minHeight: 7,
                            borderRadius: BorderRadius.circular(8),
                            semanticsLabel: 'Share of monthly spending',
                          ),
                        ],
                      ],
                    );
                    final activity = _Panel(
                      title: 'Recent transactions',
                      action: TextButton(
                        onPressed: onViewTransactions,
                        child: const Text('View all'),
                      ),
                      children: [
                        recent.when(
                          loading: () => const LinearProgressIndicator(),
                          error: (_, _) => TextButton(
                            onPressed: () => ref.invalidate(
                              dashboardRecentTransactionsProvider,
                            ),
                            child: const Text('Retry recent transactions'),
                          ),
                          data: (rows) => rows.isEmpty
                              ? const Text('No transactions this month.')
                              : Column(
                                  children: [
                                    for (final transaction in rows.take(6))
                                      ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        title: Text(
                                          _description(transaction),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          DateFormat.MMMd().format(
                                            transaction.date,
                                          ),
                                        ),
                                        trailing: Text(
                                          amount(
                                            transaction.totalAmountInCents,
                                          ),
                                        ),
                                        onTap: () =>
                                            TransactionDetailsScreen.show(
                                              context,
                                              transaction,
                                              ref,
                                            ),
                                      ),
                                  ],
                                ),
                        ),
                      ],
                    );
                    if (constraints.maxWidth < 780) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [chart, activity],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: chart),
                        const SizedBox(width: 12),
                        Expanded(child: activity),
                      ],
                    );
                  },
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.title, this.action, required this.children});
  final String title;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              ?action,
            ],
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ),
  );
}

String _description(VoucherModel row) =>
    row.narration?.trim().isNotEmpty == true
    ? row.narration!
    : row.voucherNumber;

class _Transactions extends ConsumerStatefulWidget {
  const _Transactions({required this.searchFocus});
  final FocusNode searchFocus;

  @override
  ConsumerState<_Transactions> createState() => _TransactionsState();
}

class _TransactionsState extends ConsumerState<_Transactions> {
  late final TextEditingController _search = TextEditingController(
    text: ref.read(transactionFiltersProvider).textQuery ?? '',
  );
  Timer? _debounce;
  int _page = 0;
  ExpenseTransactionSort _sort = ExpenseTransactionSort.newest;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filters = ref.watch(transactionFiltersProvider);
    ref.listen(transactionFiltersProvider, (_, next) {
      setState(() => _page = 0);
      final text = next.textQuery ?? '';
      if (_search.text != text) _search.text = text;
    });
    ref.listen(selectedMonthProvider, (_, _) => setState(() => _page = 0));
    final request = desktopTransactionPageProvider((page: _page, sort: _sort));
    final result = ref.watch(request);
    final categories = ref.watch(categoriesProvider).asData?.value ?? [];
    final categoryNames = {for (final item in categories) item.id: item.name};
    final currency = ref.watch(
      activeCompanyProvider.select((c) => c.currencyCode),
    );
    return _WorkspaceContent(
      children: [
        const _WorkspaceHeader('Transactions'),
        const SizedBox(height: 18),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 260,
              child: TextField(
                controller: _search,
                focusNode: widget.searchFocus,
                decoration: const InputDecoration(
                  labelText: 'Search transactions',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (text) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 250), () {
                    final active = ref.read(transactionFiltersProvider);
                    ref
                        .read(transactionFiltersProvider.notifier)
                        .updateFilters(active.copyWith(textQuery: text));
                  });
                },
              ),
            ),
            OutlinedButton.icon(
              onPressed: () =>
                  ExpenseTransactionsScreen.showFilterModal(context, ref),
              icon: const Icon(Icons.filter_list),
              label: const Text('Filters'),
            ),
            OutlinedButton.icon(
              onPressed: () => ExpenseReportsScreen.showFilteredExportSheet(
                context,
                ref,
              ),
              icon: const Icon(Icons.download_outlined),
              label: const Text('Export'),
            ),
            if (filters.startDate == null && filters.endDate == null)
              const _MonthControl(),
            if (filters.startDate != null || filters.endDate != null)
              TextButton(
                onPressed: () =>
                    ref.read(transactionFiltersProvider.notifier).reset(),
                child: const Text('Reset filters'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Card(
          clipBehavior: Clip.antiAlias,
          child: result.when(
            loading: () => const LinearProgressIndicator(),
            error: (_, _) => TextButton(
              onPressed: () => ref.invalidate(request),
              child: const Text('Retry transactions'),
            ),
            data: (rows) {
              final pageRows = rows.take(transactionPageSize).toList();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (rows.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('No matching transactions.'),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: constraints.maxWidth,
                          ),
                          child: DataTable(
                            columnSpacing: 20,
                            sortColumnIndex:
                                _sort == ExpenseTransactionSort.highestAmount ||
                                    _sort == ExpenseTransactionSort.lowestAmount
                                ? 4
                                : 0,
                            sortAscending:
                                _sort == ExpenseTransactionSort.oldest ||
                                _sort == ExpenseTransactionSort.lowestAmount,
                            columns: [
                              DataColumn(
                                label: const Text('Date'),
                                onSort: (_, ascending) => _changeSort(
                                  ascending
                                      ? ExpenseTransactionSort.oldest
                                      : ExpenseTransactionSort.newest,
                                ),
                              ),
                              const DataColumn(label: Text('Description')),
                              const DataColumn(label: Text('Category')),
                              const DataColumn(label: Text('Type')),
                              DataColumn(
                                numeric: true,
                                label: const Text('Amount'),
                                onSort: (_, ascending) => _changeSort(
                                  ascending
                                      ? ExpenseTransactionSort.lowestAmount
                                      : ExpenseTransactionSort.highestAmount,
                                ),
                              ),
                            ],
                            showCheckboxColumn: false,
                            rows: [
                              for (final row in pageRows)
                                DataRow(
                                  key: ValueKey(row.id),
                                  onSelectChanged: (_) =>
                                      TransactionDetailsScreen.show(
                                        context,
                                        row,
                                        ref,
                                      ),
                                  cells: [
                                    DataCell(
                                      Text(DateFormat.yMMMd().format(row.date)),
                                    ),
                                    DataCell(
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 230,
                                        ),
                                        child: Tooltip(
                                          message: _description(row),
                                          child: Text(
                                            _description(row),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ),
                                    ),
                                    DataCell(
                                      Text(
                                        categoryNames[row.categoryAccountId] ??
                                            '—',
                                      ),
                                    ),
                                    DataCell(Text(row.type.name)),
                                    DataCell(
                                      Text(
                                        CurrencyFormatter.format(
                                          row.totalAmountInCents,
                                          currencyCode: currency,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text('Page ${_page + 1}'),
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: _page > 0
                              ? () => setState(() => _page--)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: rows.length > transactionPageSize
                              ? () => setState(() => _page++)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  void _changeSort(ExpenseTransactionSort sort) => setState(() {
    _sort = sort;
    _page = 0;
  });
}
