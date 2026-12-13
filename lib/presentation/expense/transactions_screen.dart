import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_surface_card.dart';
import 'expense_reports_screen.dart';
import '../../core/constants/colors.dart';
import 'dart:async';

import '../../core/widgets/app_pull_to_refresh.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/constants/mode_strings.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_chip.dart';
import '../../core/widgets/adaptive_date_field.dart';
import '../../core/widgets/adaptive_form_sheet.dart';
import '../../core/widgets/adaptive_icon_surface_button.dart';
import '../../core/widgets/adaptive_list_row.dart';
import '../../core/widgets/adaptive_page_entrance.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_search_field.dart';
import '../../core/widgets/adaptive_section_header.dart';
import '../../core/widgets/amount_text.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../core/widgets/spring_morphing_fab.dart';
import '../../data/models/account_model.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/expense_providers.dart';
import '../providers/sync_providers.dart';
import 'quick_add_transaction_sheet.dart';
import 'transaction_details_screen.dart';
import 'widgets/category_icons.dart';
import 'widgets/expense_create_empty_state.dart';

/// Transactions list tab matching the ledger's party list layout and primitives:
/// - Floating top row with [AdaptiveSearchField] and [AdaptiveIconSurfaceButton] (active filter indicator).
/// - [AdaptiveChipRow] for transaction type filtering (All, Expense, Income, Transfer).
/// - Top summary banner metric card (Inflow, Outflow, Net Total) in app primary theme color.
/// - Day-grouped list inside themed [AdaptiveSurfaceCard]s.
/// - Category-specific avatars and signed [AmountText] indicators matching recent transactions styling.
/// - Swipe actions for editing and voiding transactions.
/// - Predictive Android back & focus dismissal via [PopScope].
/// - One scroll view with a floating header and pull-to-refresh.
class ExpenseTransactionsScreen extends ConsumerStatefulWidget {
  final VoucherModel? initialTransaction;
  final VoidCallback? onBackToHome;
  final int? keyboardSearchRequest;
  final bool isActive;

  const ExpenseTransactionsScreen({
    super.key,
    this.initialTransaction,
    this.onBackToHome,
    this.keyboardSearchRequest,
    this.isActive = true,
  });

  /// Opens the platform-adaptive transaction filters bottom sheet.
  static void showFilterModal(BuildContext context, WidgetRef ref) {
    showAdaptiveFormSheet<void>(
      context: context,
      title: 'Filter Transactions',
      doneLabel: 'Done',
      builder: (sheetContext) => const _TransactionFilterModalContent(),
    );
  }

  @override
  ConsumerState<ExpenseTransactionsScreen> createState() =>
      _ExpenseTransactionsScreenState();
}

class _ExpenseTransactionsScreenState
    extends ConsumerState<ExpenseTransactionsScreen> {
  final _fabExtended = ValueNotifier(true);

  bool _handleScroll(UserScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        notification.direction != ScrollDirection.idle) {
      _fabExtended.value = notification.direction == ScrollDirection.forward;
    }
    return false;
  }

  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    if ((widget.keyboardSearchRequest ?? 0) > 0) _focusSearch();
    final initialQuery = ref.read(transactionFiltersProvider).textQuery ?? '';
    _searchController = TextEditingController(text: initialQuery);
    _searchFocusNode = FocusNode();
    _searchFocusNode.addListener(_onFocusChanged);

    final transaction = widget.initialTransaction;
    if (transaction != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          TransactionDetailsScreen.show(context, transaction, ref);
        }
      });
    }
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchFocusNode.removeListener(_onFocusChanged);
    _searchFocusNode.dispose();
    _searchController.dispose();
    _fabExtended.dispose();
    super.dispose();
  }

  String? _selectedTransactionId;

  @override
  void didUpdateWidget(covariant ExpenseTransactionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive &&
        widget.keyboardSearchRequest != oldWidget.keyboardSearchRequest) {
      _focusSearch();
    }
  }

  void _focusSearch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.isActive) _searchFocusNode.requestFocus();
    });
  }

  bool get _isSearchActive =>
      _searchFocusNode.hasFocus || _searchController.text.trim().isNotEmpty;

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _applySearch(null);
      return;
    }
    final workspaceId = ref.read(activeCompanyProvider).id;
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted && ref.read(activeCompanyProvider).id == workspaceId) {
        _applySearch(trimmed);
      }
    });
  }

  void _applySearch(String? query) {
    final filters = ref.read(transactionFiltersProvider);
    if (filters.textQuery == query) return;
    ref
        .read(transactionFiltersProvider.notifier)
        .updateFilters(filters.copyWith(textQuery: query));
  }

  void _clearSearch() {
    HapticFeedback.lightImpact();
    _searchController.clear();
    _searchFocusNode.unfocus();
    _onSearchChanged('');
    if (mounted) setState(() {});
  }

  void _setTypeFilter(VoucherType? type) {
    final currentFilters = ref.read(transactionFiltersProvider);
    ref
        .read(transactionFiltersProvider.notifier)
        .updateFilters(
          currentFilters.copyWith(type: type, clearType: type == null),
        );
  }

  IconData _getCategoryIcon(
    String? categoryName,
    VoucherType type,
    bool isIos,
  ) {
    if (type == VoucherType.transfer) {
      return isIos
          ? CupertinoIcons.arrow_right_arrow_left
          : Icons.swap_horiz_rounded;
    }
    if (categoryName == null || categoryName.trim().isEmpty) {
      return type == VoucherType.income
          ? (isIos ? CupertinoIcons.arrow_down : Icons.arrow_downward_rounded)
          : (isIos ? CupertinoIcons.arrow_up : Icons.arrow_upward_rounded);
    }
    final lower = categoryName.toLowerCase();
    if (lower.contains('food') ||
        lower.contains('dining') ||
        lower.contains('restaurant') ||
        lower.contains('meal') ||
        lower.contains('cafe')) {
      return isIos ? CupertinoIcons.cart : Icons.restaurant_rounded;
    } else if (lower.contains('salary') ||
        lower.contains('income') ||
        lower.contains('wage') ||
        lower.contains('pay')) {
      return isIos ? CupertinoIcons.money_dollar : Icons.payments_rounded;
    } else if (lower.contains('transport') ||
        lower.contains('travel') ||
        lower.contains('fuel') ||
        lower.contains('cab') ||
        lower.contains('taxi') ||
        lower.contains('auto')) {
      return isIos ? CupertinoIcons.car_detailed : Icons.directions_car_rounded;
    } else if (lower.contains('bill') ||
        lower.contains('utility') ||
        lower.contains('electric') ||
        lower.contains('water') ||
        lower.contains('recharge') ||
        lower.contains('internet')) {
      return isIos ? CupertinoIcons.doc_plaintext : Icons.receipt_long_rounded;
    } else if (lower.contains('shopping') ||
        lower.contains('grocer') ||
        lower.contains('market') ||
        lower.contains('store')) {
      return isIos ? CupertinoIcons.bag : Icons.shopping_bag_rounded;
    } else if (lower.contains('invest') ||
        lower.contains('dividend') ||
        lower.contains('stock') ||
        lower.contains('mutual')) {
      return isIos ? CupertinoIcons.graph_square : Icons.trending_up_rounded;
    } else if (lower.contains('rent') ||
        lower.contains('home') ||
        lower.contains('house') ||
        lower.contains('flat')) {
      return isIos ? CupertinoIcons.house : Icons.home_rounded;
    } else if (lower.contains('health') ||
        lower.contains('medical') ||
        lower.contains('pharma') ||
        lower.contains('hospital')) {
      return isIos ? CupertinoIcons.heart : Icons.medical_services_rounded;
    }
    return type == VoucherType.income
        ? (isIos ? CupertinoIcons.arrow_down : Icons.arrow_downward_rounded)
        : (isIos ? CupertinoIcons.tag : Icons.category_rounded);
  }

  Widget _buildCategoryAvatar(
    BuildContext context,
    Color color,
    IconData icon,
    bool isIos,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = color.withValues(alpha: isDark ? 0.22 : 0.14);

    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: color, size: 20),
    );
  }

  String _formatDayHeader(DateTime day) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    if (day == today) {
      return 'Today';
    } else if (day == yesterday) {
      return 'Yesterday';
    } else {
      return DateFormat('EEE, dd MMM yyyy').format(day);
    }
  }

  Widget _buildSummaryCard({
    required BuildContext context,
    required int totalIncome,
    required int totalExpense,
    required String currencyCode,
  }) {
    final netInCents = totalIncome - totalExpense;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final themeColor = Theme.of(context).colorScheme.primary;

    return Padding(
      key: const Key('transactions_summary'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: AdaptiveSurfaceCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            // Total Income
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: themeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          isIos
                              ? CupertinoIcons.arrow_down
                              : Icons.arrow_downward_rounded,
                          size: 12,
                          color: themeColor,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Income',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  AmountText(
                    amountInCents: totalIncome,
                    currencyCode: currencyCode,
                    overrideColor: Theme.of(context).colorScheme.income,
                    variant: AmountVariant.medium,
                  ),
                ],
              ),
            ),
            Container(
              width: 1,
              height: 32,
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(width: 12),
            // Total Expenses
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: themeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          isIos
                              ? CupertinoIcons.arrow_up
                              : Icons.arrow_upward_rounded,
                          size: 12,
                          color: themeColor,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Expenses',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  AmountText(
                    amountInCents: totalExpense,
                    currencyCode: currencyCode,
                    overrideColor: Theme.of(context).colorScheme.expense,
                    variant: AmountVariant.medium,
                  ),
                ],
              ),
            ),
            Container(
              width: 1,
              height: 32,
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(width: 12),
            // Net Summary
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Net Total',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  AmountText(
                    amountInCents: netInCents,
                    currencyCode: currencyCode,

                    variant: AmountVariant.medium,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    ref.listen(activeCompanyProvider.select((company) => company.id), (
      _,
      next,
    ) {
      _searchDebounce?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(activeCompanyProvider).id == next) {
          setState(() => _selectedTransactionId = null);
          _searchController.clear();
          _searchFocusNode.unfocus();
        }
      });
    });
    final modeStrings = ModeStrings.of(company.mode);
    final transactionsAsync = ref.watch(transactionListProvider);
    final totalsAsync = ref.watch(transactionTotalsProvider);
    final filters = ref.watch(transactionFiltersProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final themeColor = Theme.of(context).colorScheme.primary;

    final hasFiltersBeyondType =
        (filters.categoryIds != null && filters.categoryIds!.isNotEmpty) ||
        (filters.walletIds != null && filters.walletIds!.isNotEmpty) ||
        filters.startDate != null ||
        filters.endDate != null ||
        (filters.textQuery?.trim().isNotEmpty ?? false);
    final hasActiveFilters = hasFiltersBeyondType || filters.type != null;

    final catMap = categoriesAsync.asData?.value != null
        ? <String, AccountModel>{
            for (final c in categoriesAsync.asData!.value) c.id: c,
          }
        : <String, AccountModel>{};

    final walletMap = walletsAsync.asData?.value != null
        ? <String, AccountModel>{
            for (final w in walletsAsync.asData!.value) w.id: w,
          }
        : <String, AccountModel>{};

    final isStandalone =
        widget.onBackToHome == null &&
        (ModalRoute.of(context)?.canPop ?? false);

    final selected = transactionsAsync.value?.rows
        .where((row) => row.id == _selectedTransactionId)
        .firstOrNull;
    final wide = AdaptiveLayout.useRail(context);
    final sort = ref.watch(transactionSortProvider);
    final Widget innerContent = PopScope(
      canPop: !widget.isActive || !_isSearchActive,
      onPopInvokedWithResult: (didPop, result) {
        if (!widget.isActive) return;
        if (didPop) {
          ref.read(transactionFiltersProvider.notifier).reset();
          return;
        }
        final scaffold = Scaffold.maybeOf(context);
        if (widget.onBackToHome != null && (scaffold?.isDrawerOpen ?? false)) {
          scaffold?.closeDrawer();
        } else if (_isSearchActive) {
          _clearSearch();
        } else {
          widget.onBackToHome?.call();
        }
      },
      child: Material(
        color: Colors.transparent,
        child: AppPullToRefresh(
          onRefresh: () async {
            ref.invalidate(transactionListProvider);
            ref.invalidate(transactionTotalsProvider);
            ref.invalidate(monthSummaryProvider);
            ref.invalidate(walletsProvider);
            await ref.read(syncControllerProvider.notifier).triggerSync();
          },
          child: CustomScrollView(
            key: PageStorageKey('transactions_scroll_${company.id}'),
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverFloatingHeader(
                key: const Key('transactions_floating_header'),
                child: Material(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 1. Top Search & Filter Button Row
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: AdaptiveSearchField(
                                key: const Key('transaction_search_field'),
                                controller: _searchController,
                                focusNode: _searchFocusNode,
                                hint: modeStrings.searchHint,
                                onChanged: _onSearchChanged,
                                onClear: _clearSearch,
                              ),
                            ),
                            const SizedBox(width: 10),
                            if (wide) ...[
                              PopupMenuButton<ExpenseTransactionSort>(
                                tooltip: 'Sort transactions',
                                icon: const Icon(Icons.sort),
                                initialValue: sort,
                                onSelected: (value) => ref
                                    .read(transactionSortProvider.notifier)
                                    .setSort(value),
                                itemBuilder: (context) => [
                                  for (final (sort, label) in const [
                                    (
                                      ExpenseTransactionSort.newest,
                                      'Newest first',
                                    ),
                                    (
                                      ExpenseTransactionSort.oldest,
                                      'Oldest first',
                                    ),
                                    (
                                      ExpenseTransactionSort.highestAmount,
                                      'Highest amount',
                                    ),
                                    (
                                      ExpenseTransactionSort.lowestAmount,
                                      'Lowest amount',
                                    ),
                                  ])
                                    PopupMenuItem(
                                      value: sort,
                                      child: Text(label),
                                    ),
                                ],
                              ),
                              IconButton(
                                tooltip: 'Export',
                                icon: const Icon(Icons.download_outlined),
                                onPressed: () =>
                                    ExpenseReportsScreen.showFilteredExportSheet(
                                      context,
                                      ref,
                                    ),
                              ),
                            ],
                            AdaptiveIconSurfaceButton(
                              key: const Key('transaction_filter_button'),
                              icon: isIos
                                  ? CupertinoIcons.slider_horizontal_3
                                  : Icons.filter_list_rounded,
                              isActive: hasActiveFilters,
                              filledActive: true,
                              activeColor: themeColor,
                              tooltip: 'Filter Transactions',
                              onTap: () =>
                                  ExpenseTransactionsScreen.showFilterModal(
                                    context,
                                    ref,
                                  ),
                            ),
                          ],
                        ),
                      ),

                      // 2. Horizontal Type Filter Row (All, Expense, Income, Transfer)
                      AdaptiveChipRow<VoucherType?>(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        items: [
                          const AdaptiveChipItem(value: null, label: 'All'),
                          AdaptiveChipItem(
                            value: VoucherType.expense,
                            label: 'Expenses',
                            icon: Icon(
                              isIos
                                  ? CupertinoIcons.arrow_up
                                  : Icons.arrow_upward_rounded,
                              size: 14,
                              color: themeColor,
                            ),
                          ),
                          AdaptiveChipItem(
                            value: VoucherType.income,
                            label: 'Income',
                            icon: Icon(
                              isIos
                                  ? CupertinoIcons.arrow_down
                                  : Icons.arrow_downward_rounded,
                              size: 14,
                              color: themeColor,
                            ),
                          ),
                          AdaptiveChipItem(
                            value: VoucherType.transfer,
                            label: 'Transfer',
                            icon: Icon(
                              isIos
                                  ? CupertinoIcons.arrow_right_arrow_left
                                  : Icons.swap_horiz_rounded,
                              size: 14,
                              color: themeColor,
                            ),
                          ),
                        ],
                        selectedValue: filters.type,
                        onSelected: (val) => _setTypeFilter(val),
                      ),
                      const SizedBox(height: 4),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: totalsAsync.maybeWhen(
                  data: (totals) => totals.hasTransactions
                      ? _buildSummaryCard(
                          context: context,
                          totalIncome: totals.income,
                          totalExpense: totals.expense,
                          currencyCode: company.currencyCode,
                        )
                      : const SizedBox.shrink(),
                  orElse: () => const SizedBox.shrink(),
                ),
              ),
              transactionsAsync.when(
                data: (results) {
                  final nextTransaction = results.rows.elementAtOrNull(
                    results.limit,
                  );
                  final transactions = results.rows.take(results.limit);
                  if (transactions.isEmpty) {
                    final currentQuery = filters.textQuery?.trim() ?? '';
                    final showIllustration =
                        modeStrings.isExpense && !hasFiltersBeyondType;
                    final history = showIllustration && !hasActiveFilters
                        ? ref
                              .watch(dashboardTransactionHistoryProvider)
                              .asData
                              ?.value
                        : null;
                    final String description;
                    if (currentQuery.isNotEmpty) {
                      description =
                          'Try searching by a different note or voucher number.';
                    } else if (hasActiveFilters) {
                      description = 'Try adjusting your filters.';
                    } else if (history?.hasActivity == true) {
                      description = 'No transactions to show for this month.';
                    } else {
                      description = modeStrings.emptyTransactionsSubtitle;
                    }
                    return SliverExpenseCreateEmptyState(
                      key: const Key('empty_transactions_view'),
                      illustrationAsset: showIllustration
                          ? 'assets/icons/empty_transactions.svg'
                          : null,
                      title: currentQuery.isNotEmpty
                          ? 'No matches for "$currentQuery"'
                          : modeStrings.emptyTransactionsTitle,
                      description: description,
                      createLabel: modeStrings.isExpense
                          ? 'Add transaction'
                          : modeStrings.addTransaction,
                      onCreate: () => QuickAddTransactionSheet.show(context),
                      quickActions: {
                        if (modeStrings.isExpense)
                          for (final action in const {
                            'Expense': VoucherType.expense,
                            'Income': VoucherType.income,
                            'Transfer': VoucherType.transfer,
                          }.entries)
                            action.key: () => QuickAddTransactionSheet.show(
                              context,
                              initialType: action.value,
                            ),
                      },
                    );
                  }

                  // Preserve repository order, including when sorting by amount.
                  final days = <MapEntry<DateTime, List<VoucherModel>>>[];
                  for (final txn in transactions) {
                    final day = DateUtils.dateOnly(txn.date);
                    if (days.isEmpty || days.last.key != day) {
                      days.add(MapEntry(day, []));
                    }
                    days.last.value.add(txn);
                  }

                  return SliverPadding(
                    padding: const EdgeInsets.fromLTRB(0, 8, 0, 90),
                    sliver: SliverList.builder(
                      itemCount:
                          days.length + (nextTransaction == null ? 0 : 1),
                      itemBuilder: (ctx, dayIndex) {
                        if (dayIndex == days.length) {
                          return Center(
                            child: TextButton(
                              onPressed: transactionsAsync.isLoading
                                  ? null
                                  : ref
                                        .read(
                                          transactionListLimitProvider.notifier,
                                        )
                                        .loadMore,
                              child: const Text('Load more transactions'),
                            ),
                          );
                        }
                        final day = days[dayIndex];
                        final dayTxns = day.value;
                        final dayHeader = _formatDayHeader(day.key);
                        final dayIsPartial =
                            nextTransaction != null &&
                            DateUtils.isSameDay(nextTransaction.date, day.key);

                        // Compute day total net
                        int dayTotal = 0;
                        for (final t in dayTxns) {
                          if (t.type == VoucherType.income) {
                            dayTotal += t.totalAmountInCents;
                          } else if (t.type == VoucherType.expense) {
                            dayTotal -= t.totalAmountInCents;
                          }
                        }

                        return Container(
                          key: ValueKey(day.key),
                          margin: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 6,
                          ),
                          child: AdaptiveSurfaceCard(
                            padding: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Day Header Bar using AdaptiveSectionHeader
                                AdaptiveSectionHeader(
                                  title: dayHeader,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 10,
                                  ),
                                  trailing: dayIsPartial
                                      ? null
                                      : Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: themeColor.withValues(
                                              alpha: 0.12,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                          child: AmountText(
                                            amountInCents: dayTotal,
                                            currencyCode: company.currencyCode,
                                            variant: AmountVariant.small,
                                          ),
                                        ),
                                ),

                                // Day Transaction Rows
                                ...List.generate(dayTxns.length, (i) {
                                  final txn = dayTxns[i];
                                  final isLast = i == dayTxns.length - 1;
                                  final isIncome =
                                      txn.type == VoucherType.income;
                                  final isTransfer =
                                      txn.type == VoucherType.transfer;
                                  final cat = txn.categoryAccountId != null
                                      ? catMap[txn.categoryAccountId!]
                                      : null;
                                  final sourceWallet =
                                      txn.walletAccountId != null
                                      ? walletMap[txn.walletAccountId!]
                                      : null;
                                  final destWallet =
                                      txn.toWalletAccountId != null
                                      ? walletMap[txn.toWalletAccountId!]
                                      : null;

                                  final transactionIcon =
                                      savedCategoryIcon(cat) ??
                                      _getCategoryIcon(
                                        cat?.name,
                                        txn.type,
                                        isIos,
                                      );

                                  final note = txn.narration?.trim() ?? '';
                                  final fallbackTitle = isTransfer
                                      ? 'Transfer'
                                      : (cat?.name ??
                                            (isIncome ? 'Income' : 'Expense'));
                                  final title = note.isEmpty
                                      ? fallbackTitle
                                      : note;

                                  final subtitleParts = <String>[];
                                  if (note.isNotEmpty &&
                                      !isTransfer &&
                                      cat != null) {
                                    subtitleParts.add(cat.name);
                                  }
                                  if (isTransfer) {
                                    subtitleParts.add(
                                      '${sourceWallet?.name ?? 'Wallet'} ➔ ${destWallet?.name ?? 'Wallet'}',
                                    );
                                  } else if (sourceWallet != null) {
                                    subtitleParts.add(sourceWallet.name);
                                  }

                                  subtitleParts.add(
                                    DateFormatter.formatTime(txn.date),
                                  );

                                  final subtitle = subtitleParts.isNotEmpty
                                      ? subtitleParts.join(' • ')
                                      : null;

                                  final trailingAmount = AmountText(
                                    amountInCents: isTransfer
                                        ? txn.totalAmountInCents
                                        : (isIncome
                                              ? txn.totalAmountInCents
                                              : -txn.totalAmountInCents),
                                    currencyCode: company.currencyCode,
                                    variant: AmountVariant.medium,
                                    showSign: !isTransfer,
                                    overrideColor: isTransfer
                                        ? Theme.of(context).colorScheme.transfer
                                        : null,
                                  );

                                  return AdaptiveDestructiveDismissible(
                                    key: ValueKey('txn_${txn.id}'),
                                    threshold: 0.25,
                                    destructiveLabel: 'Void',
                                    onEdit: () => QuickAddTransactionSheet.show(
                                      context,
                                      initialVoucher: txn,
                                    ),
                                    confirmDestructive: () =>
                                        confirmVoidExpenseTransaction(
                                          this.context,
                                          ref,
                                          txn,
                                        ),
                                    child: AdaptiveListRow(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 10,
                                      ),
                                      leading: _buildCategoryAvatar(
                                        context,
                                        themeColor,
                                        transactionIcon,
                                        isIos,
                                      ),
                                      title: title,
                                      subtitle: subtitle,
                                      trailing: trailingAmount,
                                      showDivider: !isLast,
                                      onTap: () {
                                        if (AdaptiveListDetail.isSplit(
                                          context,
                                        )) {
                                          setState(
                                            () =>
                                                _selectedTransactionId = txn.id,
                                          );
                                        } else {
                                          TransactionDetailsScreen.show(
                                            this.context,
                                            txn,
                                            ref,
                                          );
                                        }
                                      },
                                    ),
                                  );
                                }),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },

                loading: () => SliverList.builder(
                  itemCount: 8,
                  itemBuilder: (_, _) => const SkeletonListTile(),
                ),
                error: (err, _) => SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Could not load transactions. Pull down to retry.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final content = AdaptiveListDetail(
      list: innerContent,
      detail: selected == null
          ? const Center(child: Text('Select a transaction'))
          : TransactionDetailsScreen(
              key: PageStorageKey(selected.id),
              transaction: selected,
              onClose: () => setState(() => _selectedTransactionId = null),
            ),
    );

    if (isStandalone) {
      return AdaptiveScaffold(
        title: modeStrings.transactionsTab,
        floatingActionButton: isIos || !ref.watch(hasListedTransactionsProvider)
            ? null
            : ValueListenableBuilder<bool>(
                valueListenable: _fabExtended,
                builder: (context, extended, _) => SpringMorphingFab(
                  isExtended: extended,
                  key: const Key('transactions_quick_add_fab'),
                  icon: Icons.add,
                  label: 'Add transaction',
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.primaryContainer,
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onPrimaryContainer,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    QuickAddTransactionSheet.show(context);
                  },
                ),
              ),
        body: NotificationListener<UserScrollNotification>(
          onNotification: _handleScroll,
          child: AdaptivePageEntrance(child: content),
        ),
      );
    }

    return AdaptivePageEntrance(child: content);
  }
}

/// Content for the platform-adaptive filter modal sheet.
class _TransactionFilterModalContent extends ConsumerWidget {
  const _TransactionFilterModalContent();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final filters = ref.watch(transactionFiltersProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Filter Transactions',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              TextButton(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  ref.read(transactionFiltersProvider.notifier).reset();
                },
                child: const Text('Reset All'),
              ),
            ],
          ),
          const Divider(),
          const SizedBox(height: 12),

          // Date Range Section
          Text(
            'Date Range',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: AdaptiveDateField(
                  label: 'From',
                  selectedDate: filters.startDate ?? DateTime.now(),
                  onDateSelected: (date) {
                    final cur = ref.read(transactionFiltersProvider);
                    ref
                        .read(transactionFiltersProvider.notifier)
                        .updateFilters(cur.copyWith(startDate: date));
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AdaptiveDateField(
                  label: 'To',
                  selectedDate: filters.endDate ?? DateTime.now(),
                  onDateSelected: (date) {
                    final cur = ref.read(transactionFiltersProvider);
                    ref
                        .read(transactionFiltersProvider.notifier)
                        .updateFilters(cur.copyWith(endDate: date));
                  },
                ),
              ),
            ],
          ),
          if (filters.startDate != null || filters.endDate != null) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  final cur = ref.read(transactionFiltersProvider);
                  ref
                      .read(transactionFiltersProvider.notifier)
                      .updateFilters(
                        TransactionFilters(
                          categoryIds: cur.categoryIds,
                          walletIds: cur.walletIds,
                          textQuery: cur.textQuery,
                          type: cur.type,
                        ),
                      );
                },
                child: const Text(
                  'Clear Dates',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),

          // Category Filter Section
          Text(
            'Category',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          categoriesAsync.when(
            data: (cats) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AdaptiveChip(
                  label: 'All Categories',
                  isSelected:
                      filters.categoryIds == null ||
                      filters.categoryIds!.isEmpty,
                  selectedColor: theme.colorScheme.primary,
                  onSelected: (_) {
                    final cur = ref.read(transactionFiltersProvider);
                    ref
                        .read(transactionFiltersProvider.notifier)
                        .updateFilters(cur.copyWith(categoryIds: null));
                  },
                ),
                ...cats.map((c) {
                  final isSel = filters.categoryIds?.contains(c.id) ?? false;
                  return AdaptiveChip(
                    label: c.name,
                    icon: Icon(categoryIcon(c), size: 16),
                    isSelected: isSel,
                    selectedColor: theme.colorScheme.primary,
                    onSelected: (selected) {
                      final cur = ref.read(transactionFiltersProvider);
                      final next = selected ? [c.id] : null;
                      ref
                          .read(transactionFiltersProvider.notifier)
                          .updateFilters(cur.copyWith(categoryIds: next));
                    },
                  );
                }),
              ],
            ),
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('Could not load filter options.'),
          ),
          const SizedBox(height: 16),

          // Wallet Filter Section
          Text(
            'Wallet',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          walletsAsync.when(
            data: (wallets) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AdaptiveChip(
                  label: 'All Wallets',
                  isSelected:
                      filters.walletIds == null || filters.walletIds!.isEmpty,
                  selectedColor: theme.colorScheme.primary,
                  onSelected: (_) {
                    final cur = ref.read(transactionFiltersProvider);
                    ref
                        .read(transactionFiltersProvider.notifier)
                        .updateFilters(cur.copyWith(walletIds: null));
                  },
                ),
                ...wallets.map((w) {
                  final isSel = filters.walletIds?.contains(w.id) ?? false;
                  return AdaptiveChip(
                    label: w.name,
                    isSelected: isSel,
                    selectedColor: theme.colorScheme.primary,
                    onSelected: (selected) {
                      final cur = ref.read(transactionFiltersProvider);
                      final next = selected ? [w.id] : null;
                      ref
                          .read(transactionFiltersProvider.notifier)
                          .updateFilters(cur.copyWith(walletIds: next));
                    },
                  );
                }),
              ],
            ),
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('Could not load filter options.'),
          ),
          const SizedBox(height: 24),

          if (!isIos)
            AdaptiveButton(
              onPressed: () => Navigator.of(context).pop(),
              isFullWidth: true,
              type: AdaptiveButtonType.primary,
              child: const Text('Apply Filters'),
            ),
        ],
      ),
    );
  }
}
