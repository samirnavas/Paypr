import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_surface_card.dart';
import '../../core/constants/colors.dart';
import '../../core/constants/typography.dart';
import '../../core/services/browser_download.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_chip.dart';
import '../../core/widgets/adaptive_controls.dart';
import '../../core/widgets/adaptive_picker.dart';
import '../../core/widgets/adaptive_date_field.dart';
import '../../core/widgets/adaptive_form_sheet.dart';
import '../../core/widgets/adaptive_list_row.dart';
import '../../core/widgets/adaptive_page_entrance.dart';
import '../../core/widgets/adaptive_section_header.dart';

import '../../core/widgets/app_feedback.dart';
import '../../data/models/account_model.dart';
import '../../data/models/voucher_model.dart';
import '../../data/reporting/expense_report_engine.dart';
import '../../data/reporting/report_export_service.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/expense_providers.dart';
import '../settings/delete_account_tile.dart' show exportActiveWorkspaceJson;
import 'wallet_report_screen.dart';
import 'widgets/category_breakdown_card.dart';
import 'widgets/category_icons.dart';

enum ReportDateFilter {
  thisMonth('This Month'),
  last3Months('Last 3 Months'),
  thisYear('This Year'),
  custom('Custom');

  final String label;
  const ReportDateFilter(this.label);
}

/// Comprehensive expense reports, spending trends, income vs expense breakdowns,
/// wallet balance distributions, and CSV/PDF export hub.
class ExpenseReportsScreen extends ConsumerStatefulWidget {
  const ExpenseReportsScreen({super.key});

  static Future<void> showFilteredExportSheet(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final workspace = ref.read(activeCompanyProvider).id;
    final user = ref.read(activeUserIdProvider);
    bool isCurrent() =>
        context.mounted &&
        ref.read(activeCompanyProvider).id == workspace &&
        ref.read(activeUserIdProvider) == user;
    final filters = ref.read(transactionFiltersProvider);
    final month = ref.read(selectedMonthProvider);
    final start = filters.startDate ?? DateTime(month.year, month.month);
    final end =
        filters.endDate ??
        DateTime(
          month.year,
          month.month + 1,
        ).subtract(const Duration(milliseconds: 1));
    try {
      final transactions = await ref.read(transactionsProvider.future);
      if (!isCurrent() || !context.mounted) return;
      await showExportSheet(
        context: context,
        ref: ref,
        transactions: transactions,
        dateRange: (start, end),
      );
    } catch (_) {
      if (isCurrent() && context.mounted) {
        showAppFeedback(
          context,
          'Could not load transactions for export. Try again.',
          isError: true,
        );
      }
    }
  }

  static Future<void> showExportSheet({
    required BuildContext context,
    required WidgetRef ref,
    List<VoucherModel>? transactions,
    (DateTime start, DateTime end)? dateRange,
  }) {
    final workspaceId = ref.read(activeCompanyProvider).id;
    final user = ref.read(activeUserIdProvider);
    bool canExport() =>
        context.mounted &&
        ref.read(activeCompanyProvider).id == workspaceId &&
        ref.read(activeUserIdProvider) == user;
    return showAdaptiveFormSheet<void>(
      context: context,
      title: 'Export Report',
      builder: (sheetContext) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AdaptiveListRow(
              leading: Icon(
                AdaptiveThemeHelper.isIos(sheetContext)
                    ? CupertinoIcons.doc_text
                    : Icons.table_chart_outlined,
              ),
              title: 'Export as CSV',
              subtitle: 'Download transaction spreadsheet',
              onTap: () async {
                Navigator.of(sheetContext).pop();
                if (!canExport()) return;
                await _performExportCsv(context, ref, transactions, dateRange);
              },
            ),
            AdaptiveListRow(
              leading: Icon(
                AdaptiveThemeHelper.isIos(sheetContext)
                    ? CupertinoIcons.doc
                    : Icons.picture_as_pdf_outlined,
              ),
              title: 'Export as PDF',
              subtitle: kIsWeb
                  ? 'Download formatted PDF report'
                  : 'Print or share formatted PDF report',
              onTap: () async {
                Navigator.of(sheetContext).pop();
                if (!canExport()) return;
                await _performExportPdf(context, ref, transactions, dateRange);
              },
            ),
            AdaptiveListRow(
              leading: Icon(
                AdaptiveThemeHelper.isIos(sheetContext)
                    ? CupertinoIcons.arrow_down_doc
                    : Icons.data_object_outlined,
              ),
              title: 'Export as JSON',
              subtitle: 'Save full workspace backup as JSON',
              onTap: () async {
                Navigator.of(sheetContext).pop();
                if (!canExport()) return;
                await exportActiveWorkspaceJson(context: context, ref: ref);
              },
            ),
          ],
        );
      },
    );
  }

  static Future<void> _performExportCsv(
    BuildContext context,
    WidgetRef ref,
    List<VoucherModel>? txns,
    (DateTime start, DateTime end)? range,
  ) async {
    try {
      final company = ref.read(activeCompanyProvider);
      final repo = ref.read(expenseRepositoryProvider);
      final now = DateTime.now();
      final startDate = range?.$1 ?? DateTime(now.year, now.month);
      final endDate =
          range?.$2 ??
          DateTime(
            now.year,
            now.month + 1,
          ).subtract(const Duration(milliseconds: 1));
      final transactions =
          txns ??
          await repo.getTransactions(startDate: startDate, endDate: endDate);
      final categories = await repo.getCategories(includeArchived: true);
      final wallets = await repo.getWallets(includeArchived: true);
      final catNames = {for (final c in categories) c.id: c.name};
      final walNames = {for (final w in wallets) w.id: w.name};

      if (kIsWeb) {
        if (!context.mounted ||
            ref.read(activeCompanyProvider).id != company.id) {
          return;
        }
        final csv = ReportExportService.buildTransactionsCsv(
          transactions: transactions,
          company: company,
          categoryNames: catNames,
          walletNames: walNames,
          startDate: startDate,
          endDate: endDate,
        );
        downloadInBrowser(
          ReportExportService.transactionsCsvFileName(),
          'text/csv;charset=utf-8',
          Uint8List.fromList(utf8.encode(csv)),
        );
        return;
      }

      final file = await ReportExportService.exportTransactionsCsv(
        transactions: transactions,
        company: company,
        categoryNames: catNames,
        walletNames: walNames,
        startDate: startDate,
        endDate: endDate,
      );

      if (context.mounted && ref.read(activeCompanyProvider).id == company.id) {
        await ReportExportService.shareFile(
          file: file,
          subject: '${company.name} Transactions Export',
        );
      }
    } catch (_) {
      if (context.mounted) {
        showAppFeedback(
          context,
          'Could not export the CSV. Try again.',
          isError: true,
        );
      }
    }
  }

  static Future<void> _performExportPdf(
    BuildContext context,
    WidgetRef ref,
    List<VoucherModel>? txns,
    (DateTime start, DateTime end)? range,
  ) async {
    try {
      final company = ref.read(activeCompanyProvider);
      final repo = ref.read(expenseRepositoryProvider);
      final now = DateTime.now();
      final startDate = range?.$1 ?? DateTime(now.year, now.month);
      final endDate =
          range?.$2 ??
          DateTime(
            now.year,
            now.month + 1,
          ).subtract(const Duration(milliseconds: 1));
      final transactions =
          txns ??
          await repo.getTransactions(startDate: startDate, endDate: endDate);
      final categories = await repo.getCategories(includeArchived: true);
      final wallets = await repo.getWallets(includeArchived: true);
      final catNames = {for (final c in categories) c.id: c.name};
      final walNames = {for (final w in wallets) w.id: w.name};

      if (!context.mounted ||
          ref.read(activeCompanyProvider).id != company.id) {
        return;
      }
      if (kIsWeb) {
        final bytes = await ReportExportService.generateTransactionsPdf(
          transactions: transactions,
          company: company,
          categoryNames: catNames,
          walletNames: walNames,
          startDate: startDate,
          endDate: endDate,
        );
        if (context.mounted &&
            ref.read(activeCompanyProvider).id == company.id) {
          downloadInBrowser('Paypr-transactions.pdf', 'application/pdf', bytes);
        }
        return;
      }
      await ReportExportService.printTransactions(
        transactions: transactions,
        company: company,
        categoryNames: catNames,
        walletNames: walNames,
        startDate: startDate,
        endDate: endDate,
      );
    } catch (_) {
      if (context.mounted) {
        showAppFeedback(
          context,
          'Could not export the PDF. Try again.',
          isError: true,
        );
      }
    }
  }

  @override
  ConsumerState<ExpenseReportsScreen> createState() =>
      _ExpenseReportsScreenState();
}

class _ExpenseReportsScreenState extends ConsumerState<ExpenseReportsScreen> {
  final _trendCardKey = GlobalKey();
  final _categoryCardSlot = GlobalKey();
  ReportDateFilter _selectedFilter = ReportDateFilter.thisMonth;
  late DateTime _customStartDate;
  late DateTime _customEndDate;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _customStartDate = DateTime(now.year, now.month, 1);
    _customEndDate = DateTime(now.year, now.month + 1, 0, 23, 59, 59, 999);
  }

  (DateTime start, DateTime end) _getDateRange(DateTime now) {
    switch (_selectedFilter) {
      case ReportDateFilter.thisMonth:
        return (
          DateTime(now.year, now.month, 1),
          DateTime(now.year, now.month + 1, 0, 23, 59, 59, 999),
        );
      case ReportDateFilter.last3Months:
        return (
          DateTime(now.year, now.month - 2, 1),
          DateTime(now.year, now.month + 1, 0, 23, 59, 59, 999),
        );
      case ReportDateFilter.thisYear:
        return (
          DateTime(now.year, 1, 1),
          DateTime(now.year, 12, 31, 23, 59, 59, 999),
        );
      case ReportDateFilter.custom:
        return (_customStartDate, _customEndDate);
    }
  }

  @override
  Widget build(BuildContext context) {
    const trendMonths = 6;
    final now = DateTime.now();
    final range = _getDateRange(now);
    final trendStart = DateTime(now.year, now.month - trendMonths + 1);
    final trendEnd = DateTime(
      now.year,
      now.month + 1,
    ).subtract(const Duration(milliseconds: 1));
    final queryRange = (
      range.$1.isBefore(trendStart) ? range.$1 : trendStart,
      range.$2.isAfter(trendEnd) ? range.$2 : trendEnd,
    );
    final company = ref.watch(activeCompanyProvider);
    final currencyCode = company.currencyCode;

    final txnsAsync = ref.watch(reportTransactionsProvider(queryRange));
    final categoriesAsync = ref.watch(categoriesProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final filters = ref.watch(transactionFiltersProvider);

    return AdaptivePageEntrance(
      child: Material(
        color: Colors.transparent,
        child: txnsAsync.when(
          data: (allTxns) {
            final categories = categoriesAsync.asData?.value ?? [];
            final wallets = walletsAsync.asData?.value ?? [];

            final catReport = ExpenseReportEngine.calculateSpendingByCategory(
              vouchers: allTxns,
              categories: categories,
              startDate: range.$1,
              endDate: range.$2,
            );

            final trendReport = ExpenseReportEngine.calculateMonthlyTrend(
              vouchers: allTxns,
              referenceDate: now,
              months: trendMonths,
            );

            final incExpReport = ExpenseReportEngine.calculateIncomeVsExpense(
              vouchers: allTxns,
              startDate: range.$1,
              endDate: range.$2,
            );

            final walletReport =
                ExpenseReportEngine.calculateWalletBalanceHistory(
                  wallets: wallets,
                  vouchers: allTxns
                      .where(
                        (txn) =>
                            !txn.date.isBefore(range.$1) &&
                            !txn.date.isAfter(range.$2),
                      )
                      .toList(),
                );

            return AdaptiveContentWidth(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  12,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  AdaptiveDropdownField<String>(
                    key: const Key('report_category_selector'),
                    label: 'Category',
                    value: filters.categoryIds?.isNotEmpty == true
                        ? (filters.categoryIds!.length == 1
                              ? filters.categoryIds!.first
                              : 'selected_categories')
                        : 'all_categories',
                    items: [
                      const AdaptivePickerItem(
                        value: 'all_categories',
                        label: 'All categories',
                      ),
                      if ((filters.categoryIds?.length ?? 0) > 1)
                        const AdaptivePickerItem(
                          value: 'selected_categories',
                          label: 'Selected categories',
                        ),
                      ...categories.map(
                        (category) => AdaptivePickerItem(
                          value: category.id,
                          label: category.name,
                          icon: Icon(categoryIcon(category)),
                        ),
                      ),
                    ],
                    onChanged: (categoryId) {
                      if (categoryId == null ||
                          categoryId == 'selected_categories') {
                        return;
                      }
                      ref
                          .read(transactionFiltersProvider.notifier)
                          .updateFilters(
                            filters.copyWith(
                              categoryIds: categoryId == 'all_categories'
                                  ? null
                                  : [categoryId],
                            ),
                          );
                    },
                  ),
                  const SizedBox(height: 12),
                  // Period Selector using AdaptiveChipRow
                  AdaptiveChipRow<ReportDateFilter>(
                    padding: EdgeInsets.zero,
                    selectedValue: _selectedFilter,
                    onSelected: (val) {
                      if (val != null) {
                        setState(() => _selectedFilter = val);
                      }
                    },
                    items: ReportDateFilter.values
                        .map((f) => AdaptiveChipItem(value: f, label: f.label))
                        .toList(),
                  ),

                  if (_selectedFilter == ReportDateFilter.custom) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: AdaptiveDateField(
                            label: 'Start Date',
                            selectedDate: _customStartDate,
                            onDateSelected: (d) =>
                                setState(() => _customStartDate = d),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: AdaptiveDateField(
                            label: 'End Date',
                            selectedDate: _customEndDate,
                            onDateSelected: (d) =>
                                setState(() => _customEndDate = d),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 16),

                  _ReportCardLayout(
                    trend: _MonthlyTrendCard(
                      key: _trendCardKey,
                      report: trendReport,
                      currencyCode: currencyCode,
                    ),
                    categories: KeyedSubtree(
                      key: _categoryCardSlot,
                      child: CategoryBreakdownCard(
                        key: ValueKey((company.id, range, filters)),
                        title: 'Spending by category',
                        emptyMessage:
                            'No expense transactions recorded in this period',
                        categoryTotalsInCents: {
                          for (final item in catReport.categories)
                            item.categoryId: item.totalSpentInCents,
                        },
                        categories: categories,
                        fallbackCategoryNames: {
                          for (final item in catReport.categories)
                            item.categoryId: item.categoryName,
                        },
                        currencyCode: currencyCode,
                      ),
                    ),
                    incomeVsExpense: _IncomeVsExpenseCard(
                      report: incExpReport,
                      currencyCode: currencyCode,
                    ),
                    walletHistory: _WalletDistributionCard(
                      report: walletReport,
                      currencyCode: currencyCode,
                      hideBalances: ref.watch(hideWalletBalancesProvider),
                      creditWalletIds: {
                        for (final wallet in wallets)
                          if (wallet.type == AccountType.liability) wallet.id,
                      },
                      onWalletTap: (id) {
                        final wallet = wallets.firstWhere(
                          (wallet) => wallet.id == id,
                        );
                        Navigator.of(context).push(
                          createAdaptivePageRoute<void>(
                            builder: (_) => WalletReportScreen(wallet: wallet),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            );
          },
          loading: () => const Column(
            children: [
              SkeletonLedgerTile(),
              SkeletonLedgerTile(),
              SkeletonLedgerTile(),
            ],
          ),
          error: (_, _) => EmptyStateView(
            title: 'Could not load this report',
            actionLabel: 'Retry',
            onActionPressed: () =>
                ref.invalidate(reportTransactionsProvider(queryRange)),
          ),
        ),
      ),
    );
  }
}

class _ReportCardLayout extends StatelessWidget {
  const _ReportCardLayout({
    required this.trend,
    required this.categories,
    required this.incomeVsExpense,
    required this.walletHistory,
  });

  final Widget trend;
  final Widget categories;
  final Widget incomeVsExpense;
  final Widget walletHistory;

  static const _gap = 16.0;
  static const _minColumnWidth = 350.0;

  Widget _column(List<Widget> cards) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: _gap,
    children: cards,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < _minColumnWidth * 2 + _gap) {
        return _column([trend, categories, incomeVsExpense, walletHistory]);
      }

      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: _gap,
        children: [
          Expanded(child: _column([trend, walletHistory])),
          Expanded(child: _column([categories, incomeVsExpense])),
        ],
      );
    },
  );
}

// ==========================================
// MONTHLY TREND CARD
// ==========================================

class _MonthlyTrendCard extends StatefulWidget {
  final MonthlyTrendReport report;
  final String currencyCode;

  const _MonthlyTrendCard({
    super.key,
    required this.report,
    required this.currencyCode,
  });

  @override
  State<_MonthlyTrendCard> createState() => _MonthlyTrendCardState();
}

class _MonthlyTrendCardState extends State<_MonthlyTrendCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _showLineChart = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 750),
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final colors = theme.colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final monthlyValues = widget.report.months
        .map((month) {
          if (month.totalIncomeInCents == 0 && month.totalExpenseInCents == 0) {
            return '${month.monthLabel}: No activity';
          }
          final income = CurrencyFormatter.format(
            month.totalIncomeInCents,
            currencyCode: widget.currencyCode,
          );
          final expense = CurrencyFormatter.format(
            month.totalExpenseInCents,
            currencyCode: widget.currencyCode,
          );
          return '${month.monthLabel}: Income $income, Expense $expense';
        })
        .join('. ');

    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdaptiveSectionHeader(
            padding: EdgeInsets.zero,
            title: 'Monthly trend',
            trailing: IconButton.filledTonal(
              style: IconButton.styleFrom(
                minimumSize: const Size(50, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                shape: const StadiumBorder(),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              iconSize: 16,
              tooltip: _showLineChart ? 'Show bar chart' : 'Show line chart',
              onPressed: () {
                setState(() => _showLineChart = !_showLineChart);
                if (!reduceMotion) _controller.forward(from: 0);
              },
              icon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_showLineChart ? Icons.bar_chart : Icons.show_chart),
                  const SizedBox(width: 2),
                  const Icon(Icons.swap_horiz_rounded, size: 12),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Avg: ${CurrencyFormatter.format(widget.report.averageMonthlyExpenseInCents.round(), currencyCode: widget.currencyCode)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              _LegendDot(color: colors.expense, label: 'Expense'),
              _LegendDot(color: colors.income, label: 'Income'),
              if (widget.report.months.any(
                (month) =>
                    month.totalIncomeInCents == 0 &&
                    month.totalExpenseInCents == 0,
              ))
                _LegendDot(color: colors.outline, label: 'No activity'),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 170,
            width: double.infinity,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                return Semantics(
                  label: _showLineChart
                      ? 'Monthly trend line chart'
                      : 'Monthly trend bar chart',
                  value: monthlyValues,
                  child: CustomPaint(
                    painter: _MonthlyTrendChartPainter(
                      months: widget.report.months,
                      theme: theme,
                      isIos: isIos,
                      showLineChart: _showLineChart,
                      progress: reduceMotion
                          ? 1
                          : Curves.easeOutCubic.transform(_controller.value),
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

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _MonthlyTrendChartPainter extends CustomPainter {
  final List<MonthlyTrendItem> months;
  final ThemeData theme;
  final bool isIos;
  final double progress;
  final bool showLineChart;

  _MonthlyTrendChartPainter({
    required this.months,
    required this.theme,
    required this.isIos,
    required this.progress,
    required this.showLineChart,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (months.isEmpty) return;

    const double bottomPadding = 24.0;
    final double chartHeight = size.height - bottomPadding;
    final double width = size.width;

    int maxVal = 1;
    var hasIncomeSeries = false;
    var hasExpenseSeries = false;
    for (final m in months) {
      hasIncomeSeries |= m.totalIncomeInCents > 0;
      hasExpenseSeries |= m.totalExpenseInCents > 0;
      if (m.totalIncomeInCents > maxVal) maxVal = m.totalIncomeInCents;
      if (m.totalExpenseInCents > maxVal) maxVal = m.totalExpenseInCents;
    }

    final double groupWidth = width / months.length;
    final double barWidth = (groupWidth * 0.30).clamp(6.0, 18.0);
    const double spacing = 3.0;

    Paint seriesPaint(Color color) => Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final incomePaint = seriesPaint(theme.colorScheme.income);
    final expensePaint = seriesPaint(theme.colorScheme.expense);
    final placeholderPaint = Paint()..color = theme.colorScheme.outline;
    final gridPaint = Paint()
      ..color = theme.colorScheme.outlineVariant
      ..strokeWidth = 1.0;

    // Grid lines
    canvas.drawLine(
      Offset(0, chartHeight),
      Offset(width, chartHeight),
      gridPaint,
    );
    canvas.drawLine(
      Offset(0, chartHeight / 2),
      Offset(width, chartHeight / 2),
      gridPaint,
    );

    final textStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: 10,
    );

    final double barRadius = isIos ? 6.0 : 8.0;
    Offset? previousIncome;
    Offset? previousExpense;
    Offset drawPoint(double x, double height, Paint paint, Offset? previous) {
      final point = Offset(x, chartHeight - height);
      if (previous != null) {
        canvas.drawLine(previous, point, paint);
      }
      canvas.drawCircle(point, 3, paint);
      return point;
    }

    void drawBar(double center, double height, Paint paint) {
      if (height <= 0) return;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(
            center - barWidth / 2,
            chartHeight - height,
            barWidth,
            height,
          ),
          topLeft: Radius.circular(barRadius),
          topRight: Radius.circular(barRadius),
        ),
        paint,
      );
    }

    for (int i = 0; i < months.length; i++) {
      final m = months[i];
      final double groupCenterX = i * groupWidth + (groupWidth / 2);

      final double inHeight =
          (m.totalIncomeInCents / maxVal) * (chartHeight * 0.85) * progress;
      final double exHeight =
          (m.totalExpenseInCents / maxVal) * (chartHeight * 0.85) * progress;

      final hasIncome = m.totalIncomeInCents > 0;
      final hasExpense = m.totalExpenseInCents > 0;
      if (!hasIncome && !hasExpense) {
        for (final offset in [-5.0, 0.0, 5.0]) {
          canvas.drawCircle(
            Offset(groupCenterX + offset, chartHeight - 5),
            1.3,
            placeholderPaint,
          );
        }
      }
      if (showLineChart) {
        final hasActivity = hasIncome || hasExpense;
        previousIncome = hasActivity && hasIncomeSeries
            ? drawPoint(groupCenterX, inHeight, incomePaint, previousIncome)
            : null;
        previousExpense = hasActivity && hasExpenseSeries
            ? drawPoint(groupCenterX, exHeight, expensePaint, previousExpense)
            : null;
      } else {
        final shift = hasIncome && hasExpense ? (barWidth + spacing) / 2 : 0.0;
        drawBar(groupCenterX - shift, inHeight, incomePaint);
        drawBar(groupCenterX + shift, exHeight, expensePaint);
      }

      // Month label
      final labelText = m.monthLabel.split(' ').first;
      final textSpan = TextSpan(
        text: labelText,
        style: hasIncome || hasExpense
            ? textStyle?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w700,
              )
            : textStyle,
      );
      final textPainter = TextPainter(
        text: textSpan,
        textDirection: TextDirection.ltr,
      )..layout();

      textPainter.paint(
        canvas,
        Offset(groupCenterX - (textPainter.width / 2), chartHeight + 6),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MonthlyTrendChartPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.showLineChart != showLineChart ||
      oldDelegate.months != months ||
      oldDelegate.theme != theme ||
      oldDelegate.isIos != isIos;
}

// ==========================================
// 3. INCOME VS EXPENSE CARD
// ==========================================

class _IncomeVsExpenseCard extends StatelessWidget {
  const _IncomeVsExpenseCard({
    required this.report,
    required this.currencyCode,
  });

  final IncomeVsExpenseReport report;
  final String currencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget flow(
      String label,
      IconData icon,
      int cents,
      int count,
      Color accent,
    ) {
      final color = cents == 0 ? colors.onSurfaceVariant : accent;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 4,
            children: [
              Icon(icon, color: color, size: 18),
              Flexible(
                child: Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(color: color),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            CurrencyFormatter.format(cents, currencyCode: currencyCode),
            style: AppTypography.amountMedium.copyWith(color: color),
          ),
          const SizedBox(height: 2),
          Text(
            '$count ${count == 1 ? 'entry' : 'entries'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AdaptiveSectionHeader(
            padding: EdgeInsets.zero,
            title: 'Income vs expense',
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              Expanded(
                child: flow(
                  'Income',
                  Icons.arrow_downward_rounded,
                  report.totalIncomeInCents,
                  report.incomeTransactionCount,
                  colors.income,
                ),
              ),
              Expanded(
                child: flow(
                  'Expense',
                  Icons.arrow_upward_rounded,
                  report.totalExpenseInCents,
                  report.expenseTransactionCount,
                  colors.expense,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Divider(color: colors.outlineVariant, height: 1),
          const SizedBox(height: 12),
          Row(
            spacing: 12,
            children: [
              Expanded(
                child: Text(
                  'Avg. Daily Spend',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              Flexible(
                child: Text(
                  CurrencyFormatter.format(
                    report.averageDailySpendInCents.round(),
                    currencyCode: currencyCode,
                  ),
                  textAlign: TextAlign.end,
                  style: AppTypography.amountSmall.copyWith(
                    color: colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WalletDistributionCard extends StatelessWidget {
  const _WalletDistributionCard({
    required this.report,
    required this.currencyCode,
    required this.hideBalances,
    required this.creditWalletIds,
    required this.onWalletTap,
  });

  final WalletBalanceHistoryReport report;
  final String currencyCode;
  final bool hideBalances;
  final Set<String> creditWalletIds;
  final ValueChanged<String> onWalletTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    String amount(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: currencyCode);

    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AdaptiveSectionHeader(
            padding: EdgeInsets.zero,
            title: 'Wallet balance history',
          ),
          const SizedBox(height: 6),
          Text(
            hideBalances
                ? 'Total: ••••'
                : 'Total: ${amount(report.totalBalanceInCents)}',
            semanticsLabel: hideBalances ? 'Total balance hidden' : null,
            style: AppTypography.amountSmall.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          for (final (index, wallet) in report.wallets.indexed) ...[
            if (index > 0) Divider(height: 1, color: colors.outlineVariant),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onWalletTap(wallet.walletId),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    Icon(
                      creditWalletIds.contains(wallet.walletId)
                          ? Icons.credit_card_rounded
                          : Icons.account_balance_wallet_outlined,
                      size: 20,
                      color: colors.onSurfaceVariant,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 10,
                            children: [
                              Expanded(
                                child: Text(
                                  wallet.walletName,
                                  style: theme.textTheme.titleSmall,
                                ),
                              ),
                              Flexible(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: Text(
                                    hideBalances
                                        ? '••••'
                                        : amount(wallet.currentBalanceInCents),
                                    semanticsLabel: hideBalances
                                        ? 'Balance hidden'
                                        : null,
                                    textAlign: TextAlign.end,
                                    style: AppTypography.amountMedium.copyWith(
                                      color:
                                          !hideBalances &&
                                              wallet.currentBalanceInCents <
                                                  0 &&
                                              !creditWalletIds.contains(
                                                wallet.walletId,
                                              )
                                          ? colors.primary
                                          : colors.onSurface,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (!hideBalances)
                            Wrap(
                              spacing: 12,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text('In: ${amount(wallet.totalInInCents)}'),
                                Text('Out: ${amount(wallet.totalOutInCents)}'),
                                if (creditWalletIds.contains(wallet.walletId) &&
                                    wallet.currentBalanceInCents < 0)
                                  DecoratedBox(
                                    decoration: ShapeDecoration(
                                      color: colors.surfaceContainerHigh,
                                      shape: const StadiumBorder(),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        'Credit',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: colors.adjustment,
                                            ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
