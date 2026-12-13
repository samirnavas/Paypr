import 'dart:async';

import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_surface_card.dart';
import '../../core/widgets/adaptive_workspace_body.dart';
import 'expense_reports_screen.dart';
import '../../core/constants/colors.dart';
import '../../core/widgets/app_pull_to_refresh.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/constants/mode_strings.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_bottom_nav.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_list_row.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_section_header.dart';
import '../../core/widgets/amount_text.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../core/widgets/spring_morphing_fab.dart';
import '../../data/models/account_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/voucher_model.dart';
import '../widgets/active_profile_indicator_pill.dart';
import '../widgets/account_header_button.dart';
import '../providers/auth_providers.dart';
import '../providers/budget_providers.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/expense_providers.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';
import '../providers/recurring_providers.dart';
import '../providers/sync_providers.dart';
import 'accounts_screen.dart';
import 'budgets_screen.dart';
import 'providers/expense_tab_controller.dart';
import 'quick_add_transaction_sheet.dart';
import 'recurring_screen.dart';
import 'transaction_details_screen.dart';
import 'transactions_screen.dart';
import 'widgets/category_breakdown_card.dart';
import 'widgets/expense_sidebar_drawer.dart';
import '../home/widget_onboarding_gate.dart';
import 'widgets/category_icons.dart';

/// Adaptive Home Shell for Expense Tracker mode mirroring DashboardScreen.
/// Uses AdaptiveScaffold with company-switcher title, profile action,
/// drawer navigation, adaptive bottom nav, and back behaviour.
class ExpenseHomeScreen extends ConsumerStatefulWidget {
  const ExpenseHomeScreen({super.key});

  @override
  ConsumerState<ExpenseHomeScreen> createState() => _ExpenseHomeScreenState();
}

const _transactionsTab = 1;
const _budgetsTab = 2;

class _ExpenseHomeScreenState extends ConsumerState<ExpenseHomeScreen> {
  // Standard 56 dp FAB, Scaffold's 16 dp margin, and 8 dp breathing room.
  static const _homeFabClearance = 56.0 + 16 + 8;
  bool _fabExtended = true;
  int _keyboardSearchRequest = 0;
  late final PageController _pageController;
  Timer? _spendingRollover;
  ({int index, Object token})? _navTransition;

  Future<void> _openReportExport() async {
    HapticFeedback.lightImpact();
    await ExpenseReportsScreen.showFilteredExportSheet(context, ref);
  }

  @override
  void initState() {
    super.initState();
    final company = ref.read(activeCompanyProvider);
    final lastIndex = company.isModuleEnabled(AppModule.budgets) ? 3 : 2;
    final initialIndex = ref.read(expenseTabControllerProvider).currentIndex;
    _pageController = PageController(
      initialPage: initialIndex.clamp(0, lastIndex),
      keepPage: false,
    );
    _scheduleSpendingRollover();
  }

  void _scheduleSpendingRollover() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _spendingRollover = Timer(tomorrow.difference(now), () {
      ref.invalidate(dashboardSpentTodayProvider);
      _scheduleSpendingRollover();
    });
  }

  @override
  void dispose() {
    _spendingRollover?.cancel();
    _pageController.dispose();
    super.dispose();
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

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;

  void _handlePrimaryAction(
    BuildContext context,
    WidgetRef ref,
    int tabIndex,
    bool hasBudgets,
  ) {
    HapticFeedback.lightImpact();
    if (tabIndex == 0 || tabIndex == _transactionsTab) {
      QuickAddTransactionSheet.show(context);
    } else if (hasBudgets && tabIndex == _budgetsTab) {
      BudgetsScreen.showAddBudgetSheet(context, ref);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(autoSyncProvider);
    final width = AdaptiveLayout.of(context);
    final useRail = width != AdaptiveWidth.compact;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final colorScheme = Theme.of(context).colorScheme;
    final company = ref.watch(activeCompanyProvider);
    final modeStrings = ModeStrings.of(company.mode);
    final hasBudgets = company.isModuleEnabled(AppModule.budgets);
    final tabState = ref.watch(expenseTabControllerProvider);
    final currentTabIndex = tabState.currentIndex;
    final reportsIndex = hasBudgets ? 3 : 2;
    final clampedIndex = currentTabIndex.clamp(0, reportsIndex);
    final showHomeAdd =
        ref
            .watch(dashboardTransactionHistoryProvider)
            .asData
            ?.value
            .hasActivity ==
        true;
    final showTransactionsAdd =
        clampedIndex == _transactionsTab &&
        ref.watch(hasListedTransactionsProvider);
    final isBudgetTab = hasBudgets && clampedIndex == _budgetsTab;
    final showBudgetAdd =
        !isIos &&
        isBudgetTab &&
        ref.watch(
          budgetsProgressListProvider.select(
            (budgets) => budgets.when(
              data: (items) => items.isNotEmpty,
              loading: () => false,
              error: (_, _) => false,
            ),
          ),
        );
    final showFab = switch (clampedIndex) {
      0 => showHomeAdd,
      _transactionsTab => showTransactionsAdd,
      _ => showBudgetAdd,
    };

    ref.listen(
      expenseTabControllerProvider.select((state) => state.currentIndex),
      (previous, next) {
        final index = next.clamp(0, reportsIndex);
        if (_navTransition?.index == index) return;
        if (_pageController.hasClients &&
            (_navTransition != null ||
                _pageController.page?.round() != index)) {
          _pageController.jumpToPage(index);
        }
      },
    );

    void selectTab(int index) {
      HapticFeedback.lightImpact();
      if (index != _transactionsTab && clampedIndex == _transactionsTab) {
        FocusManager.instance.primaryFocus?.unfocus();
        ref.read(transactionFiltersProvider.notifier).reset();
      }
      setState(() => _fabExtended = true);
      ref.read(expenseTabControllerProvider.notifier).setTab(index);
    }

    Future<void> slideToTab(int index) async {
      if (index == clampedIndex) return;
      if (!_pageController.hasClients ||
          MediaQuery.disableAnimationsOf(context)) {
        selectTab(index);
        return;
      }

      final transition = (index: index, token: Object());
      _navTransition = transition;
      selectTab(index);
      try {
        await _pageController.animateToPage(
          index,
          duration: AppMotion.selection,
          curve: Curves.easeOutCubic,
        );
      } finally {
        if (mounted && _navTransition == transition) {
          setState(() => _navTransition = null);
        }
      }
    }

    void openProfile() {
      HapticFeedback.lightImpact();
      Navigator.of(context).push(
        createAdaptivePageRoute(
          builder: (_) => const ExpenseAccountsScreen(isStandalone: true),
        ),
      );
    }

    // Navigation destinations
    final List<NavigationDestination> androidDestinations = [
      NavigationDestination(
        icon: const Icon(Icons.home_outlined),
        selectedIcon: const Icon(Icons.home),
        label: modeStrings.homeTab,
      ),
      NavigationDestination(
        icon: const Icon(Icons.receipt_long_outlined),
        selectedIcon: const Icon(Icons.receipt_long_rounded),
        label: modeStrings.transactionsTab,
      ),
      if (hasBudgets)
        NavigationDestination(
          icon: const Icon(Icons.pie_chart_outline),
          selectedIcon: const Icon(Icons.pie_chart),
          label: modeStrings.budgetsTab,
        ),
      NavigationDestination(
        icon: const Icon(Icons.bar_chart_outlined),
        selectedIcon: const Icon(Icons.bar_chart),
        label: modeStrings.reportsTab,
      ),
    ];

    final List<BottomNavigationBarItem> iosItems = [
      BottomNavigationBarItem(
        icon: const Icon(CupertinoIcons.home),
        label: modeStrings.homeTab,
      ),
      BottomNavigationBarItem(
        icon: const Icon(CupertinoIcons.list_bullet),
        label: modeStrings.transactionsTab,
      ),
      if (hasBudgets)
        BottomNavigationBarItem(
          icon: const Icon(CupertinoIcons.chart_pie),
          label: modeStrings.budgetsTab,
        ),
      BottomNavigationBarItem(
        icon: const Icon(CupertinoIcons.chart_bar),
        label: modeStrings.reportsTab,
      ),
    ];

    // Screens per tab
    final List<Widget> screens = [
      _ExpenseHomeView(
        key: const PageStorageKey('expense_tab_home'),
        bottomClearance: !isIos && showHomeAdd ? _homeFabClearance : 0,
        onOpenTransactions: ({transaction}) {
          ref.read(transactionFiltersProvider.notifier).reset();
          selectTab(_transactionsTab);
          if (transaction != null) {
            TransactionDetailsScreen.show(context, transaction, ref);
          }
        },
      ),
      ExpenseTransactionsScreen(
        key: const PageStorageKey('expense_tab_transactions'),
        isActive: clampedIndex == _transactionsTab && !_drawerOpen,
        keyboardSearchRequest: _keyboardSearchRequest,
        onBackToHome: () {
          if (ref
                  .read(expenseTabControllerProvider)
                  .currentIndex
                  .clamp(0, reportsIndex) ==
              _transactionsTab) {
            selectTab(0);
          }
        },
      ),
      if (hasBudgets)
        const BudgetsScreen(key: PageStorageKey('expense_tab_budgets')),
      const ExpenseReportsScreen(key: PageStorageKey('expense_tab_reports')),
    ];

    // Scaffold actions
    final List<Widget> actions = [
      if (clampedIndex == reportsIndex)
        if (isIos)
          CupertinoButton(
            key: const Key('reports_export_button'),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            onPressed: _openReportExport,
            child: const Icon(CupertinoIcons.square_arrow_up, size: 22),
          )
        else
          IconButton(
            key: const Key('reports_export_button'),
            icon: const Icon(Icons.share_rounded),
            tooltip: 'Export Report',
            onPressed: _openReportExport,
          ),

      // iOS '+' action button (no FAB on iOS)
      if (isIos &&
          ((clampedIndex == 0 && showHomeAdd) ||
              (hasBudgets && clampedIndex == _budgetsTab) ||
              showTransactionsAdd))
        CupertinoButton(
          key: const Key('expense_ios_add_button'),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          onPressed: () =>
              _handlePrimaryAction(context, ref, clampedIndex, hasBudgets),
          child: const Icon(CupertinoIcons.add, size: 22),
        ),
      AccountHeaderButton(onPressed: openProfile),
    ];

    void searchTransactions() {
      selectTab(_transactionsTab);
      setState(() => _keyboardSearchRequest++);
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            searchTransactions,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            searchTransactions,
      },
      child: Focus(
        autofocus: useRail,
        child: PopScope(
          // Claim Android Back while the drawer is open, including on the root tab.
          canPop: !_drawerOpen && clampedIndex == 0,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
              _scaffoldKey.currentState?.closeDrawer();
              return;
            }
            if (clampedIndex == _transactionsTab) return;
            if (clampedIndex != 0) {
              HapticFeedback.lightImpact();
              ref.read(expenseTabControllerProvider.notifier).setTab(0);
              return;
            }
          },
          child: AdaptiveScaffold(
            scaffoldKey: _scaffoldKey,
            drawer: const ExpenseSidebarDrawer(),
            automaticallyImplyLeading: !useRail,
            onDrawerChanged: (open) => setState(() => _drawerOpen = open),
            titleWidget: const Material(
              type: MaterialType.transparency,
              child: ActiveProfileIndicatorPill(),
            ),
            actions: actions,
            // Keep the same button mounted even when a tab has no floating action.
            floatingActionButton: isIos
                ? null
                : Offstage(
                    offstage: !showFab,
                    child: SpringMorphingFab(
                      key: const Key('expense_primary_fab'),
                      isExtended:
                          _fabExtended &&
                          (isBudgetTab ||
                              MediaQuery.textScalerOf(context).scale(14) <= 21),
                      icon: isBudgetTab ? Icons.add : Icons.add_rounded,
                      label: isBudgetTab ? 'Add budget' : 'Add transaction',
                      backgroundColor: colorScheme.primaryContainer,
                      foregroundColor: colorScheme.onPrimaryContainer,
                      onPressed: () => _handlePrimaryAction(
                        context,
                        ref,
                        clampedIndex,
                        hasBudgets,
                      ),
                    ),
                  ),
            bottomNavigationBar: useRail
                ? null
                : AdaptiveBottomNav(
                    currentIndex: clampedIndex,
                    onTap: slideToTab,
                    destinations: androidDestinations,
                    iosItems: iosItems,
                  ),
            body: WidgetOnboardingGate(
              dashboardVisible:
                  clampedIndex == 0 && !_drawerOpen && _navTransition == null,
              child: AdaptiveWorkspaceBody(
                navigationMenuBuilder: (_) => const ExpenseSidebarDrawer(),
                destinations: androidDestinations,
                iosItems: iosItems,
                selectedIndex: clampedIndex,
                onSelected: slideToTab,
                content: AbsorbPointer(
                  absorbing: _navTransition != null,
                  child: PageView(
                    controller: _pageController,
                    physics: useRail
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    onPageChanged: (index) {
                      if (_navTransition != null) return;
                      final selectedIndex = ref
                          .read(expenseTabControllerProvider)
                          .currentIndex
                          .clamp(0, reportsIndex);
                      if (index != selectedIndex) selectTab(index);
                    },
                    children: [
                      for (final screen in screens)
                        NotificationListener<UserScrollNotification>(
                          key: screen.key,
                          onNotification: _handleScroll,
                          child: screen,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Main Home Tab View: Total wallet balance, Month switcher, Income/Expense/Net cards,
/// Category breakdown chart, and Last 10 transactions.
/// Main Home Tab View matching the Dashboard layout:
/// - (a) Subscription alert banner if applicable
/// - (b) Adaptive month switcher (iOS glass pill / Android FilledTonalIconButtons)
/// - (c) Top metric row of two AdaptiveMetricCards: Spent this month & Income this month
/// - (d) Full-width balance card with total balance and up to 3 wallet chips (AdaptiveSurfaceCard with expense_balance_card key)
/// - (e) Net savings and savings-rate line using ModeStrings.netLabel and savingsRateLabel
/// - (f) Category breakdown card (AdaptiveSurfaceCard with adaptive palettes and legend density)
/// - (g) Recent transactions section with AdaptiveSectionHeader, See all, and AdaptiveListRow rows
/// - Wrapped in RefreshIndicator.adaptive
class _ExpenseHomeView extends ConsumerWidget {
  final void Function({VoucherModel? transaction}) onOpenTransactions;
  final double bottomClearance;

  const _ExpenseHomeView({
    super.key,
    required this.onOpenTransactions,
    required this.bottomClearance,
  });

  Widget _retry(BuildContext context, String message, VoidCallback onRetry) {
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(message, style: Theme.of(context).textTheme.bodyMedium),
        AdaptiveButton(
          type: AdaptiveButtonType.text,
          onPressed: onRetry,
          child: const Text('Retry'),
        ),
      ],
    );
  }

  Widget _buildFirstExpense(
    BuildContext context,
    WidgetRef ref,
    AsyncValue<List<AccountModel>> wallets,
  ) {
    final theme = Theme.of(context);
    return Column(
      key: const Key('home_first_expense'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        wallets.when(
          loading: () => const SkeletonListTile(),
          error: (_, _) => _retry(
            context,
            'Could not load wallets.',
            () => ref.invalidate(walletsProvider),
          ),
          data: (items) {
            final needsWallet = items.isEmpty;
            return AdaptiveSurfaceCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    backgroundColor: theme.colorScheme.secondaryContainer,
                    foregroundColor: theme.colorScheme.onSecondaryContainer,
                    child: const Icon(Icons.receipt_long_outlined, size: 20),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Your first expense',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    needsWallet
                        ? 'Set up a wallet to record your first expense.'
                        : 'Record an expense to start understanding your spending.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  AdaptiveButton(
                    key: const Key('home_first_expense_action'),
                    isFullWidth: true,
                    onPressed: () => needsWallet
                        ? ExpenseAccountsScreen.showAddWalletSheet(context, ref)
                        : QuickAddTransactionSheet.show(context),
                    child: Text(
                      needsWallet ? 'Set up a wallet' : 'Add transaction',
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildBreakdown(
    BuildContext context,
    WidgetRef ref,
    Company company,
    AsyncValue<ExpenseMonthSummary> summary,
    AsyncValue<List<AccountModel>> categories,
  ) {
    final data = summary.asData?.value;
    if (data == null ||
        data.totalExpenseInCents <= 0 ||
        !data.expenseCategoryTotalsInCents.values.any((amount) => amount > 0)) {
      return const SizedBox.shrink();
    }
    final reportsTab = company.isModuleEnabled(AppModule.budgets) ? 3 : 2;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: categories.when(
        loading: () => const SkeletonListTile(),
        error: (_, _) => _retry(
          context,
          'Could not load spending categories.',
          () => ref.invalidate(categoriesProvider),
        ),
        data: (items) => CategoryBreakdownCard(
          key: ValueKey((company.id, data.month)),
          categoryTotalsInCents: data.expenseCategoryTotalsInCents,
          categories: items,
          currencyCode: company.currencyCode,
          onOverviewTap: () => ref
              .read(expenseTabControllerProvider.notifier)
              .setTab(reportsTab),
          onCategoryTap: (id) {
            final current = ref.read(transactionFiltersProvider);
            ref
                .read(transactionFiltersProvider.notifier)
                .updateFilters(current.copyWith(categoryIds: [id]));
            ref.read(expenseTabControllerProvider.notifier).setTab(reportsTab);
          },
        ),
      ),
    );
  }

  Widget _buildSetup(
    BuildContext context,
    WidgetRef ref,
    Company company,
    ({bool hasActivity, bool hasExpense})? history,
    List<AccountModel>? wallets,
  ) {
    final prefs = ref.watch(sharedPreferencesProvider);
    final dismissed = ref.watch(dashboardSetupPreferenceProvider(company.id));
    if (prefs == null ||
        history == null ||
        wallets == null ||
        dismissed == true ||
        (dismissed == null && history.hasExpense)) {
      return const SizedBox.shrink();
    }

    final needsWallet = wallets.isEmpty;
    final hasBudgets = company.isModuleEnabled(AppModule.budgets);
    final budgets = hasBudgets
        ? ref.watch(budgetsListProvider).asData?.value
        : null;
    final hasRecurring = company.isModuleEnabled(AppModule.recurring);
    final rules = hasRecurring
        ? ref.watch(recurringRulesListProvider).asData?.value
        : null;
    final actions = <(String, VoidCallback)>[
      // First use already has one prominent inline action.
      if (history.hasActivity && needsWallet)
        (
          'Set up a wallet',
          () => ExpenseAccountsScreen.showAddWalletSheet(context, ref),
        ),
      if (history.hasActivity && !history.hasExpense && !needsWallet)
        (
          'Record your first expense',
          () => QuickAddTransactionSheet.show(context),
        ),
      if (budgets?.isEmpty == true)
        (
          'Create a budget',
          () => BudgetsScreen.showAddBudgetSheet(context, ref),
        ),
      if (rules?.isEmpty == true)
        (
          'Create automation',
          () => RecurringScreen.showAddRuleSheet(context, ref),
        ),
    ];
    if (actions.isEmpty) return const SizedBox.shrink();

    final user = ref.watch(activeUserIdProvider);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        key: const Key('home_get_started'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdaptiveSectionHeader(
            title: 'Get started',
            padding: EdgeInsets.zero,
            trailing: IconButton(
              tooltip: 'Dismiss Get started',
              icon: Icon(
                AdaptiveThemeHelper.isIos(context)
                    ? CupertinoIcons.xmark
                    : Symbols.close,
              ),
              onPressed: () async {
                final saved = await prefs.setBool(
                  dashboardSetupPreferenceKey(user, company.id),
                  true,
                );
                if (context.mounted && saved) {
                  ref.invalidate(dashboardSetupPreferenceProvider(company.id));
                }
              },
            ),
          ),
          for (final (label, action) in actions)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                label.contains('wallet')
                    ? Icons.account_balance_wallet_outlined
                    : label.contains('budget')
                    ? Icons.pie_chart_outline
                    : label.contains('automation')
                    ? Icons.repeat_rounded
                    : Icons.receipt_long_outlined,
              ),
              title: Text(label),
              trailing: const Icon(Icons.chevron_right),
              onTap: action,
            ),
        ],
      ),
    );
  }

  void _previousMonth(WidgetRef ref, DateTime current) {
    final prev = DateTime(current.year, current.month - 1);
    ref.read(selectedMonthProvider.notifier).setMonth(prev);
  }

  void _nextMonth(WidgetRef ref, DateTime current) {
    final next = DateTime(current.year, current.month + 1);
    ref.read(selectedMonthProvider.notifier).setMonth(next);
  }

  Future<void> _pickMonth(
    BuildContext context,
    WidgetRef ref,
    DateTime current,
  ) async {
    final isIos = AdaptiveThemeHelper.isIos(context);
    if (isIos) {
      DateTime tempDate = current;
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (ctx) => Container(
          height: 260,
          color: CupertinoColors.systemBackground.resolveFrom(context),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    CupertinoButton(
                      child: const Text('Cancel'),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                    CupertinoButton(
                      child: const Text('Done'),
                      onPressed: () {
                        ref
                            .read(selectedMonthProvider.notifier)
                            .setMonth(
                              DateTime(tempDate.year, tempDate.month, 1),
                            );
                        Navigator.pop(ctx);
                      },
                    ),
                  ],
                ),
                Expanded(
                  child: CupertinoDatePicker(
                    mode: CupertinoDatePickerMode.date,
                    initialDateTime: current,
                    onDateTimeChanged: (val) {
                      tempDate = val;
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      final picked = await showDatePicker(
        context: context,
        initialDate: current,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
        initialDatePickerMode: DatePickerMode.year,
      );
      if (picked != null) {
        ref
            .read(selectedMonthProvider.notifier)
            .setMonth(DateTime(picked.year, picked.month, 1));
      }
    }
  }

  Widget _buildMonthSwitcher(
    BuildContext context,
    WidgetRef ref,
    DateTime selectedMonth,
    String monthTitle,
    bool isIos,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (isIos) {
      return Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.black.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.18)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              key: const Key('expense_prev_month_btn'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size.square(32),
              onPressed: () => _previousMonth(ref, selectedMonth),
              child: const Icon(CupertinoIcons.chevron_left, size: 16),
            ),
            Flexible(
              child: GestureDetector(
                onTap: () => _pickMonth(context, ref, selectedMonth),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: _MonthContentSwitcher(
                    duration: AppMotion.duration(context, AppMotion.fast),
                    slideOffset: 4,
                    child: Text(
                      monthTitle,
                      key: ValueKey(monthTitle),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            CupertinoButton(
              key: const Key('expense_next_month_btn'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size.square(32),
              onPressed: () => _nextMonth(ref, selectedMonth),
              child: const Icon(CupertinoIcons.chevron_right, size: 16),
            ),
          ],
        ),
      );
    }

    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          key: const Key('expense_prev_month_btn'),
          iconSize: 18,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_left_rounded),
          tooltip: 'Previous Month',
          onPressed: () => _previousMonth(ref, selectedMonth),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: InkWell(
            onTap: () => _pickMonth(context, ref, selectedMonth),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: _MonthContentSwitcher(
                      duration: AppMotion.duration(context, AppMotion.fast),
                      slideOffset: 4,
                      child: Text(
                        monthTitle,
                        key: ValueKey(monthTitle),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton.filledTonal(
          key: const Key('expense_next_month_btn'),
          iconSize: 18,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_right_rounded),
          tooltip: 'Next Month',
          onPressed: () => _nextMonth(ref, selectedMonth),
        ),
      ],
    );
  }

  int _calculateDaysInPeriod(DateTime selectedMonth) {
    final now = DateTime.now();
    if (selectedMonth.year == now.year && selectedMonth.month == now.month) {
      return now.day > 0 ? now.day : 1;
    }
    if (selectedMonth.isAfter(DateTime(now.year, now.month))) {
      return 1;
    }
    return DateTime(selectedMonth.year, selectedMonth.month + 1, 0).day;
  }

  Widget _buildSpendingOverview(
    BuildContext context,
    String currencyCode,
    AsyncValue<int> spending,
    Widget monthly,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final amount = spending.value;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 3, child: monthly),
          VerticalDivider(
            width: 24,
            thickness: 1,
            color: colors.outlineVariant,
          ),
          Expanded(
            flex: 2,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.10),
                border: Border.all(
                  color: colors.primary.withValues(alpha: 0.20),
                ),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Today',
                          semanticsLabel: 'Spent today',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        isIos ? CupertinoIcons.calendar : Icons.event_rounded,
                        size: 16,
                        color: colors.primary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (amount == null)
                    Text(
                      '—',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: colors.primary,
                      ),
                    )
                  else
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: AmountText(
                        key: const Key('expense_spent_today_amount'),
                        amountInCents: amount,
                        currencyCode: currencyCode,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                        overrideColor: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark = theme.brightness == Brightness.dark;
    final company = ref.watch(activeCompanyProvider);
    final modeStrings = ModeStrings.of(company.mode);
    final selectedMonth = ref.watch(selectedMonthProvider);
    final summaryAsync = ref.watch(monthSummaryProvider);
    final spentToday = ref.watch(dashboardSpentTodayProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final transactionsAsync = ref.watch(dashboardRecentTransactionsProvider);
    final history = ref.watch(dashboardTransactionHistoryProvider);
    final isFirstUse = history.asData?.value.hasActivity == false;
    final allCategoriesBudgetAsync = ref.watch(allCategoriesBudgetProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final offline = ref.watch(
      profileSessionProvider.select(
        (session) =>
            session is ActiveProfileReadySessionState && session.isOffline,
      ),
    );
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.content;

    final monthTitle = DateFormat('MMMM yyyy').format(selectedMonth);

    return SafeArea(
      child: AppPullToRefresh(
        onRefresh: () async {
          ref.invalidate(monthSummaryProvider);
          ref.invalidate(dashboardSpentTodayProvider);
          ref.invalidate(walletsProvider);
          ref.invalidate(categoriesProvider);
          ref.invalidate(transactionsProvider);
          ref.invalidate(transactionListProvider);
          ref.invalidate(transactionTotalsProvider);
          ref.invalidate(dashboardRecentTransactionsProvider);
          ref.invalidate(dashboardTransactionHistoryProvider);
          ref.invalidate(allCategoriesBudgetProvider);
          await ref.read(syncControllerProvider.notifier).triggerSync();
        },
        child: AdaptiveContentWidth(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 20 + bottomClearance),
            children: [
              if (offline)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Offline · Changes sync when you reconnect.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              if (isFirstUse)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Welcome!', style: theme.textTheme.titleLarge),
                      const SizedBox(height: 2),
                      Text(
                        "Let's start tracking your money.",
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              if (!isFirstUse) ...[
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        'Overview',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    _buildMonthSwitcher(
                      context,
                      ref,
                      selectedMonth,
                      monthTitle,
                      isIos,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              if (isFirstUse)
                AdaptiveSurfaceCard(
                  color: theme.colorScheme.secondaryContainer,
                  child: _buildSpendingOverview(
                    context,
                    company.currencyCode,
                    spentToday,
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          modeStrings.spentThisMonth,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                        const SizedBox(height: 8),
                        AmountText(
                          amountInCents: 0,
                          currencyCode: company.currencyCode,
                          variant: AmountVariant.large,
                          overrideColor: theme.colorScheme.onSecondaryContainer,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          DateFormat('MMMM yyyy').format(DateTime.now()),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                summaryAsync.when(
                  skipLoadingOnReload: true,
                  loading: () => const SkeletonListTile(),
                  error: (err, stack) => Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer.withValues(
                        alpha: 0.3,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: theme.colorScheme.error,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Could not load the monthly summary.',
                            style: TextStyle(
                              color: theme.colorScheme.error,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => ref.invalidate(monthSummaryProvider),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                  data: (summary) {
                    final expense = summary.totalExpenseInCents;
                    final daysCount = _calculateDaysInPeriod(selectedMonth);
                    final dailyAvgInCents = (expense / daysCount).round();

                    final allCatBudget = allCategoriesBudgetAsync.asData?.value;
                    final hasBudget =
                        allCatBudget != null &&
                        allCatBudget.effectiveAllocatedInCents > 0;
                    final budgetCents =
                        allCatBudget?.effectiveAllocatedInCents ?? 0;
                    final spentCents = allCatBudget?.spentInCents ?? expense;
                    final rawRatio = hasBudget && budgetCents > 0
                        ? (spentCents / budgetCents)
                        : 0.0;
                    final budgetPercent = rawRatio.clamp(0.0, 1.0);

                    final primaryColor = theme.colorScheme.primary;

                    Color progressColor;
                    if (rawRatio >= 1.0) {
                      progressColor = theme.colorScheme.expense;
                    } else if (rawRatio >= 0.8) {
                      progressColor = theme.colorScheme.warning;
                    } else {
                      progressColor = theme.colorScheme.income;
                    }

                    return AdaptiveSurfaceCard(
                      accentColor: primaryColor,
                      padding: EdgeInsets.all(
                        expense > 0 || hasBudget ? 20 : 16,
                      ),
                      child: AnimatedSize(
                        duration: motion,
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildSpendingOverview(
                              context,
                              company.currencyCode,
                              spentToday,
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 32,
                                            height: 32,
                                            decoration: BoxDecoration(
                                              color: primaryColor.withValues(
                                                alpha: 0.12,
                                              ),
                                              shape: BoxShape.circle,
                                            ),
                                            child: Icon(
                                              isIos
                                                  ? CupertinoIcons.arrow_up
                                                  : Icons.arrow_upward_rounded,
                                              size: 16,
                                              color: primaryColor,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Flexible(
                                            child: Text(
                                              modeStrings.spentThisMonth,
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (hasBudget)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: progressColor.withValues(
                                              alpha: 0.12,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                          child: Text(
                                            rawRatio >= 1.0
                                                ? 'Exceeded'
                                                : (rawRatio >= 0.8
                                                      ? 'Warning'
                                                      : 'On Track'),
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: progressColor,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  _MonthContentSwitcher(
                                    duration: motion,
                                    child: Column(
                                      key: ValueKey((
                                        selectedMonth.year,
                                        selectedMonth.month,
                                        expense,
                                      )),
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: AmountText(
                                            amountInCents: expense,
                                            currencyCode: company.currencyCode,
                                            variant: AmountVariant.large,
                                            overrideColor:
                                                theme.colorScheme.onSurface,
                                          ),
                                        ),
                                        if (expense > 0) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            'Daily average: ${CurrencyFormatter.format(dailyAvgInCents, currencyCode: company.currencyCode)} / day (${daysCount}d)',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (hasBudget) ...[
                              const SizedBox(height: 16),
                              Divider(
                                height: 1,
                                thickness: 0.5,
                                color: theme.colorScheme.outlineVariant
                                    .withValues(alpha: isDark ? 0.25 : 0.4),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Budget: ${CurrencyFormatter.format(spentCents, currencyCode: company.currencyCode)} of ${CurrencyFormatter.format(budgetCents, currencyCode: company.currencyCode)}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${(rawRatio * 100).round()}%',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: progressColor,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: TweenAnimationBuilder<double>(
                                  tween: Tween<double>(end: budgetPercent),
                                  duration: motion,
                                  curve: Curves.easeOutCubic,
                                  builder: (context, value, _) =>
                                      LinearProgressIndicator(
                                        value: value,
                                        minHeight: 8,
                                        backgroundColor: progressColor
                                            .withValues(alpha: 0.15),
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                              progressColor,
                                            ),
                                      ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
              AdaptiveCardGrid(
                minCardWidth: 370,
                maxColumns: 2,
                spacing: 20,
                children: [
                  if (!isFirstUse)
                    AnimatedSize(
                      duration: motion,
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: _MonthContentSwitcher(
                        duration: motion,
                        child: KeyedSubtree(
                          key: ValueKey((
                            'breakdown',
                            selectedMonth.year,
                            selectedMonth.month,
                          )),
                          child: _buildBreakdown(
                            context,
                            ref,
                            company,
                            summaryAsync,
                            categoriesAsync,
                          ),
                        ),
                      ),
                    ),
                  AnimatedSize(
                    duration: motion,
                    alignment: Alignment.topCenter,
                    child: isFirstUse
                        ? _buildFirstExpense(context, ref, walletsAsync)
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              AdaptiveSectionHeader(
                                title: 'Recent Transactions',
                                padding: const EdgeInsets.only(bottom: 8),
                                trailing:
                                    transactionsAsync
                                            .asData
                                            ?.value
                                            .isNotEmpty ==
                                        true
                                    ? TextButton(
                                        onPressed: onOpenTransactions,
                                        child: const Text('See all'),
                                      )
                                    : null,
                              ),
                              if (history.hasError)
                                _retry(
                                  context,
                                  'Could not load workspace activity.',
                                  () => ref.invalidate(
                                    dashboardTransactionHistoryProvider,
                                  ),
                                )
                              else if (history.isLoading)
                                const SkeletonListTile()
                              else
                                _MonthContentSwitcher(
                                  duration: motion,
                                  child: KeyedSubtree(
                                    key: ValueKey((
                                      'recent',
                                      selectedMonth.year,
                                      selectedMonth.month,
                                    )),
                                    child: transactionsAsync.when(
                                      skipLoadingOnReload: true,
                                      data: (txns) {
                                        if (txns.isEmpty) {
                                          return Text(
                                            'No transactions in this month.',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          );
                                        }
                                        final catMap =
                                            categoriesAsync.asData?.value !=
                                                null
                                            ? <String, AccountModel>{
                                                for (final c
                                                    in categoriesAsync
                                                        .asData!
                                                        .value)
                                                  c.id: c,
                                              }
                                            : <String, AccountModel>{};

                                        return Column(
                                          children: txns.map((t) {
                                            final cat =
                                                t.categoryAccountId != null
                                                ? catMap[t.categoryAccountId!]
                                                : null;
                                            final isIncome =
                                                t.type == VoucherType.income;
                                            final isTransfer =
                                                t.type == VoucherType.transfer;
                                            final color = isTransfer
                                                ? theme.colorScheme.transfer
                                                : (isIncome
                                                      ? theme.colorScheme.income
                                                      : theme
                                                            .colorScheme
                                                            .expense);
                                            final icon = isTransfer
                                                ? (isIos
                                                      ? CupertinoIcons
                                                            .arrow_right_arrow_left
                                                      : Icons
                                                            .swap_horiz_rounded)
                                                : savedCategoryIcon(cat) ??
                                                      (isIncome
                                                          ? (isIos
                                                                ? CupertinoIcons
                                                                      .arrow_down
                                                                : Icons
                                                                      .arrow_downward_rounded)
                                                          : (isIos
                                                                ? CupertinoIcons
                                                                      .arrow_up
                                                                : Icons
                                                                      .arrow_upward_rounded));
                                            final title =
                                                t.narration
                                                        ?.trim()
                                                        .isNotEmpty ==
                                                    true
                                                ? t.narration!
                                                : (isTransfer
                                                      ? 'Transfer'
                                                      : cat?.name ??
                                                            (isIncome
                                                                ? 'Income'
                                                                : 'Expense'));

                                            return AdaptiveListRow(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    vertical: 4,
                                                  ),
                                              title: title,
                                              subtitle: DateFormat(
                                                'dd MMM yyyy, hh:mm a',
                                              ).format(t.date),
                                              leading: Container(
                                                width: 40,
                                                height: 40,
                                                decoration: BoxDecoration(
                                                  color: color.withValues(
                                                    alpha: 0.14,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        isIos ? 10 : 12,
                                                      ),
                                                ),
                                                child: Icon(
                                                  icon,
                                                  color: color,
                                                  size: 18,
                                                ),
                                              ),
                                              trailing: AmountText(
                                                amountInCents: isTransfer
                                                    ? t.totalAmountInCents
                                                    : (isIncome
                                                          ? t.totalAmountInCents
                                                          : -t.totalAmountInCents),
                                                showSign: !isTransfer,
                                                currencyCode:
                                                    company.currencyCode,
                                                variant: AmountVariant.medium,
                                                overrideColor: color,
                                              ),
                                              onTap: () => onOpenTransactions(
                                                transaction: t,
                                              ),
                                            );
                                          }).toList(),
                                        );
                                      },
                                      loading: () => const SkeletonListTile(),
                                      error: (_, _) => _retry(
                                        context,
                                        'Could not load transactions.',
                                        () => ref.invalidate(
                                          dashboardRecentTransactionsProvider,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
              _buildSetup(
                context,
                ref,
                company,
                history.asData?.value,
                walletsAsync.asData?.value,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MonthContentSwitcher extends StatelessWidget {
  const _MonthContentSwitcher({
    required this.duration,
    required this.child,
    this.slideOffset = 5,
  });

  final Duration duration;
  final Widget child;
  final double slideOffset;

  @override
  Widget build(BuildContext context) {
    if (duration == Duration.zero || MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return TweenAnimationBuilder<double>(
      key: child.key,
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, progress, child) => Opacity(
        opacity: 0.35 + 0.65 * progress,
        child: Transform.translate(
          offset: Offset(0, slideOffset * (1 - progress)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
