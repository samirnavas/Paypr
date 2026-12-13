import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paypr/core/widgets/app_pull_to_refresh.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/network/sync_engine.dart';
import 'package:paypr/core/utils/currency_formatter.dart';
import 'package:paypr/core/widgets/adaptive_bottom_nav.dart';
import 'package:paypr/core/widgets/adaptive_scaffold.dart';
import 'package:paypr/core/widgets/adaptive_segmented_control.dart';
import 'package:paypr/core/widgets/spring_morphing_fab.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_expense_repository.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/user_profile_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/presentation/expense/expense_home_screen.dart';
import 'package:paypr/presentation/expense/accounts_screen.dart';
import 'package:paypr/presentation/expense/transaction_details_screen.dart';
import 'package:paypr/presentation/expense/transactions_screen.dart';
import 'package:paypr/core/widgets/adaptive_section_header.dart';
import 'package:paypr/presentation/expense/widgets/category_breakdown_card.dart';
import 'package:paypr/presentation/expense/providers/expense_tab_controller.dart';
import 'package:paypr/presentation/expense/widgets/expense_sidebar_drawer.dart';
import 'package:paypr/presentation/providers/budget_providers.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/expense_providers.dart';
import 'package:paypr/presentation/providers/profile_provider.dart';
import 'package:paypr/presentation/settings/settings_screen.dart';
import 'package:intl/intl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AuditService auditService;
  late VoucherPostingEngine postingEngine;
  late DriftVoucherRepository voucherRepo;
  late DriftExpenseRepository expenseRepo;

  const expenseCompanyId = 'cmp_expense_shell_test';
  final now = DateTime(2026, 10, 15, 12, 0);

  final testCompany = Company(
    id: expenseCompanyId,
    name: 'Smart Spender',
    legalName: 'Smart Spender LLC',
    currencyCode: 'INR',
    mode: CompanyMode.expenseTracker,
    enabledModules: const {AppModule.vouchers, AppModule.budgets, AppModule.recurring},
    createdAt: now,
    updatedAt: now,
  );

  final testProfile = UserProfile(
    id: 'usr_ui_tester',
    name: 'UI Tester',
    phoneNumber: '+91 99999 22222',
    email: 'tester@example.com',
    companies: [testCompany],
    activeCompanyId: testCompany.id,
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    auditService = AuditService(db);
    postingEngine = VoucherPostingEngine(db, auditService);
    voucherRepo = DriftVoucherRepository(
      db: db,
      auditService: auditService,
      postingEngine: postingEngine,
      currentCompanyId: expenseCompanyId,
    );

    await db.into(db.companies).insert(
          CompaniesCompanion.insert(
            id: expenseCompanyId,
            name: testCompany.name,
            legalName: testCompany.legalName,
            currencyCode: Value(testCompany.currencyCode),
            mode: Value(testCompany.mode.name),
            enabledModulesJson: const Value('["vouchers","budgets","recurring"]'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

    await postingEngine.seedAccountsFor(
      testCompany,
      initialWalletBalancesInCents: {
        ExpenseTrackerDefaults.walletCashId: 50000,
        ExpenseTrackerDefaults.walletBankId: 100000,
      },
    );

    expenseRepo = DriftExpenseRepository(
      db: db,
      postingEngine: postingEngine,
      voucherRepo: voucherRepo,
      auditService: auditService,
      currentCompanyId: expenseCompanyId,
      currentUserId: testProfile.id,
      company: testCompany,
    );
  });

  tearDown(() async {
    expenseRepo.dispose();
    await db.close();
  });

  Widget buildExpenseShellApp({
    TargetPlatform platform = TargetPlatform.android,
    ProviderContainer? container,
    NotificationListenerCallback<NavigationNotification>? onNavigationNotification,
  }) {
    final overrides = [
      appDatabaseProvider.overrideWithValue(db),
      syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
      activeCompanyProvider.overrideWithValue(testCompany),
      userProfileProvider.overrideWith(
        () => _TestProfileNotifier(testProfile),
      ),
      expenseRepositoryProvider.overrideWithValue(expenseRepo),
    ];

    final app = MaterialApp(
      onNavigationNotification: onNavigationNotification,
      theme: ThemeData(
        platform: platform,
        useMaterial3: true,
      ),
      home: const ExpenseHomeScreen(),
    );

    if (container != null) {
      return UncontrolledProviderScope(
        container: container,
        child: app,
      );
    }

    return ProviderScope(
      overrides: overrides,
      child: app,
    );
  }

  void compactViewport(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(540, 650);
    addTearDown(tester.view.reset);
  }

  testWidgets('Expense navigation and search survive a desktop resize', (
    tester,
  ) async {
    compactViewport(tester);
    await tester.pumpWidget(buildExpenseShellApp());
    await tester.pumpAndSettle();

    final pages = find.byType(PageView);
    final controller = tester.widget<PageView>(pages).controller;
    await tester.tap(
      find.descendant(
        of: find.byType(AdaptiveBottomNav),
        matching: find.text('Transactions'),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: find.byKey(const Key('transaction_search_field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(search, 'Weekly shopping');
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(1366, 900);
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      1,
    );
    expect(tester.widget<PageView>(pages).controller, same(controller));
    expect(
      tester.widget<EditableText>(search).controller.text,
      'Weekly shopping',
    );
    expect(find.byTooltip('Sort transactions'), findsOneWidget);

    tester.view.physicalSize = const Size(540, 650);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AdaptiveBottomNav>(find.byType(AdaptiveBottomNav))
          .currentIndex,
      1,
    );
    expect(
      tester.widget<EditableText>(search).controller.text,
      'Weekly shopping',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('unfolded Android places the menu and FAB near the bottom', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(850, 880);
    addTearDown(tester.view.reset);
    await expenseRepo.addExpense(
      categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
      walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
      amountInCents: 4500,
    );
    await tester.pumpWidget(buildExpenseShellApp());
    await tester.pumpAndSettle();

    final rail = find.byType(NavigationRail);
    final menu = find.byTooltip('Open navigation');
    expect(menu, findsOneWidget);
    expect(find.descendant(of: rail, matching: menu), findsOneWidget);
    final home = find.descendant(of: rail, matching: find.text('Home'));
    expect(tester.getCenter(home).dy, greaterThan(tester.getCenter(rail).dy));
    expect(
      tester.getRect(rail).bottom - tester.getRect(menu).bottom,
      lessThanOrEqualTo(16),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byType(ExpenseSidebarDrawer), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();

    expect(find.byType(ExpenseSidebarDrawer), findsNothing);
    final fab = find.byKey(const Key('expense_primary_fab'));
    final add = find.descendant(of: fab, matching: find.text('Add transaction'));
    expect(add.hitTestable(), findsOneWidget);
    expect(tester.getCenter(fab).dy, greaterThan(800));
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close'), findsNothing);
    expect(find.byTooltip('Close panel'), findsNothing);
    final dragHandle = find.bySemanticsLabel('Drag to dismiss panel');
    expect(dragHandle, findsOneWidget);
    await tester.tapAt(const Offset(20, 300));
    await tester.pumpAndSettle();
    expect(dragHandle, findsNothing);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Settings'));
    await tester.pumpAndSettle();
    final settings = find.byType(SettingsScreen);
    final sheet = find.ancestor(of: settings, matching: find.byType(BottomSheet));
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).right, 850);
    expect(tester.getRect(sheet).left, greaterThan(0));
    await tester.tapAt(const Offset(20, 300));
    await tester.pumpAndSettle();
    expect(settings, findsNothing);
    expect(add.hitTestable(), findsOneWidget);
  });

  group('Prompt UI-2 – Expense Shell Tests', () {
    testWidgets('shell shows AdaptiveScaffold on Android and iOS platforms', (tester) async {
      // 1. Android
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      expect(find.byType(AdaptiveScaffold), findsOneWidget);
      expect(find.byKey(const Key('active_profile_indicator_pill')), findsOneWidget);
      expect(find.byTooltip('My Account'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip('My Account'),
          matching: find.byType(CircleAvatar),
        ),
        findsOneWidget,
      );

      // 2. iOS
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.iOS));
      await tester.pumpAndSettle();

      expect(find.byType(AdaptiveScaffold), findsOneWidget);
      expect(find.byKey(const Key('active_profile_indicator_pill')), findsOneWidget);
      expect(find.byTooltip('My Account'), findsOneWidget);
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('swipes and taps select the same tab on ${platform.name}', (
        tester,
      ) async {
        compactViewport(tester);
        await tester.pumpWidget(buildExpenseShellApp(platform: platform));
        await tester.pumpAndSettle();

        final pages = find.byType(PageView);
        final nav = find.byType(AdaptiveBottomNav);
        final bounds = tester.getRect(pages);
        final swipeStart = Offset(
          bounds.left + bounds.width * 0.8,
          bounds.top + 30,
        );
        final swipeEnd = Offset(
          bounds.left + bounds.width * 0.2,
          bounds.top + 30,
        );

        final tabKeys = [
          'expense_tab_transactions',
          'expense_tab_budgets',
          'expense_tab_reports',
        ];
        for (var index = 1; index <= 3; index++) {
          // The transaction filters handle horizontal swipes near the top.
          final start = index == 2
              ? Offset(swipeStart.dx, bounds.center.dy)
              : swipeStart;
          await tester.dragFrom(start, swipeEnd - swipeStart);
          await tester.pumpAndSettle();
          expect(tester.widget<AdaptiveBottomNav>(nav).currentIndex, index);
          expect(find.byKey(PageStorageKey(tabKeys[index - 1])), findsWidgets);
          expect(find.byKey(const Key('active_profile_indicator_pill')), findsOneWidget);
        }

        await tester.dragFrom(
          Offset(swipeEnd.dx, bounds.bottom - 60),
          Offset(swipeStart.dx - swipeEnd.dx, 0),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<AdaptiveBottomNav>(nav).currentIndex, 2);

        await tester.tap(find.descendant(of: nav, matching: find.text('Home')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.widget<AdaptiveBottomNav>(nav).currentIndex, 0);
        expect(
          tester.widget<PageView>(pages).controller!.page,
          inExclusiveRange(0, 2),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<AdaptiveBottomNav>(nav).currentIndex, 0);
        expect(tester.widget<PageView>(pages).controller!.page, 0);
      });

      testWidgets('profile sections swipe and slide on ${platform.name}', (
        tester,
      ) async {
        await tester.pumpWidget(buildExpenseShellApp(platform: platform));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('My Account'));
        await tester.pumpAndSettle();

        final sections = find.byType(AdaptiveSegmentedControl<int>);
        final pages = find.byType(PageView);
        final bounds = tester.getRect(pages);
        final start = Offset(
          bounds.left + bounds.width * 0.8,
          bounds.top + 40,
        );

        for (var index = 1; index <= 2; index++) {
          await tester.dragFrom(start, Offset(-bounds.width * 0.6, 0));
          await tester.pumpAndSettle();
          expect(
            tester.widget<AdaptiveSegmentedControl<int>>(sections).groupValue,
            index,
          );
        }

        await tester.tap(
          find.descendant(of: sections, matching: find.text('Account')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester.widget<PageView>(pages).controller!.page,
          inExclusiveRange(0, 2),
        );
        expect(
          tester.widget<AdaptiveSegmentedControl<int>>(sections).groupValue,
          0,
        );
        await tester.pumpAndSettle();
        expect(tester.widget<PageView>(pages).controller!.page, 0);
      });
    }

    testWidgets('no nested Scaffold under tab bodies (count equals 1 for shell)', (tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
      ));
      await tester.pumpAndSettle();

      // Exactly 1 Scaffold (the outer AdaptiveScaffold shell)
      expect(find.byType(Scaffold), findsOneWidget);

      // Switch through all tabs and assert only 1 Scaffold remains
      for (int i = 0; i < 4; i++) {
        container.read(expenseTabControllerProvider.notifier).setTab(i);
        await tester.pumpAndSettle();
        expect(find.byType(Scaffold), findsOneWidget);
      }
    });

    testWidgets('FAB on Android and nav "+" button on iOS', (tester) async {
      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
      );
      // 1. Android shows SpringMorphingFab
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      expect(find.byType(SpringMorphingFab), findsOneWidget);
      expect(find.text('Add transaction'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.add), findsNothing);

      // 2. iOS shows CupertinoIcons.add in nav actions, NO FAB
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.iOS));
      await tester.pumpAndSettle();

      expect(find.byType(SpringMorphingFab), findsNothing);
      expect(find.byIcon(CupertinoIcons.add), findsOneWidget);
    });

    testWidgets('expense tabs update one mounted FAB', (
      tester,
    ) async {
      await expenseRepo.addExpense(
        categoryAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
      );
      await tester.pumpWidget(buildExpenseShellApp());
      await tester.pumpAndSettle();

      final fab = find.byType(SpringMorphingFab);
      final fabState = tester.state(fab);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ExpenseHomeScreen)),
      );
      await container.read(budgetRepositoryProvider).createBudget(
        categoryId: 'all',
        allocatedInCents: 10000,
      );
      await tester.tap(find.text('Budgets'));
      await tester.pumpAndSettle();

      expect(tester.state(fab), same(fabState));
      expect(tester.widget<SpringMorphingFab>(fab).label, 'Add budget');
      for (final tab in ['Home', 'Transactions']) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        expect(tester.state(fab), same(fabState));
        expect(tester.widget<SpringMorphingFab>(fab).label, 'Add transaction');

        await tester.tap(find.text('Budgets'));
        await tester.pump();
        expect(fab, findsOneWidget);
        expect(tester.state(fab), same(fabState));
        expect(tester.widget<SpringMorphingFab>(fab).label, 'Add budget');
        await tester.pump(const Duration(milliseconds: 100));
        expect(fab, findsOneWidget);
        await tester.pumpAndSettle();
      }
    });

    testWidgets('per-tab FAB follows profile, wallet and category sections', (tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
      ));
      await tester.pumpAndSettle();

      // Tab 0 (Home): 'Add transaction'
      expect(find.text('Add transaction'), findsOneWidget);

      // Tab 2 (Budgets): the primary action is in the empty state.
      container.read(expenseTabControllerProvider.notifier).setTab(2);
      await tester.pumpAndSettle();
      expect(find.text('Create first budget'), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);

      final budgetRepo = container.read(budgetRepositoryProvider);
      final budget = await budgetRepo.createBudget(
        categoryId: 'all',
        allocatedInCents: 10000,
      );
      await tester.pumpAndSettle();
      expect(find.text('No budgets yet'), findsNothing);
      expect(find.text('Add budget'), findsOneWidget);

      await budgetRepo.deleteBudget(budget.id);
      await tester.pumpAndSettle();
      expect(find.text('Create first budget'), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);

      // Tab 3 (Reports): FAB hidden
      container.read(expenseTabControllerProvider.notifier).setTab(3);
      await tester.pumpAndSettle();
      expect(find.byType(SpringMorphingFab), findsNothing);

      // Transactions replaces My Account in the bottom navigation.
      await tester.tap(find.text('Transactions'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseTransactionsScreen), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Add transaction'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
      expect(find.byTooltip('Sync & Backup'), findsNothing);

      // The header opens My Account above the current tab.
      await tester.tap(find.byTooltip('My Account'));
      await tester.pumpAndSettle();
      expect(find.text('Add workspace'), findsOneWidget);
      await tester.tap(find.text('Wallet').first);
      await tester.pumpAndSettle();
      expect(find.text('Add wallet'), findsOneWidget);
      await tester.tap(find.text('Add wallet'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wallet_name_input')), findsOneWidget);
      Navigator.of(tester.element(find.byKey(const Key('wallet_name_input')))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Category').first);
      await tester.pumpAndSettle();
      expect(find.text('Add category'), findsOneWidget);
      await tester.tap(find.text('Add category'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('category_name_input')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseTransactionsScreen), findsOneWidget);
    });

    testWidgets('back navigation from tab 2 goes to tab 0', (tester) async {
      compactViewport(tester);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
      ));
      await tester.pumpAndSettle();

      // Switch to Tab 3 (Reports)
      container.read(expenseTabControllerProvider.notifier).setTab(3);
      await tester.pumpAndSettle();
      expect(container.read(expenseTabControllerProvider).currentIndex, equals(3));

      // Simulate system back button / pop request
      final dynamic widgetsAppState = tester.state(find.byType(WidgetsApp));
      await widgetsAppState.didPopRoute();
      await tester.pumpAndSettle();

      // Verify returned to tab 0
      expect(container.read(expenseTabControllerProvider).currentIndex, equals(0));
    });

    testWidgets('back navigation closes drawer first if open', (tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);

      final backOwnership = <bool>[];
      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
        onNavigationNotification: (notification) {
          backOwnership.add(notification.canHandlePop);
          return true;
        },
      ));
      await tester.pumpAndSettle();

      final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
      for (final tab in [0, 1, 3]) {
        container.read(expenseTabControllerProvider.notifier).setTab(tab);
        await tester.pumpAndSettle();
        scaffoldState.openDrawer();
        await tester.pumpAndSettle();
        expect(scaffoldState.isDrawerOpen, isTrue);
        expect(backOwnership.last, isTrue);

        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
        expect(scaffoldState.isDrawerOpen, isFalse);
        expect(container.read(expenseTabControllerProvider).currentIndex, tab);
        expect(backOwnership.last, tab != 0);
      }
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('Wallet and Category open the matching account tabs on ${platform.name}', (
        tester,
      ) async {
        await tester.pumpWidget(buildExpenseShellApp(platform: platform));
        await tester.pumpAndSettle();

        final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
        for (final (label, tab) in [('Wallet', 1), ('Category', 2)]) {
          scaffold.openDrawer();
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ListTile, label));
          await tester.pumpAndSettle();

          final accounts = find.byType(ExpenseAccountsScreen);
          expect(
            tester.widget<ExpenseAccountsScreen>(accounts).initialTab,
            tab,
          );
          final pages = find.descendant(of: accounts, matching: find.byType(PageView));
          expect(tester.widget<PageView>(pages).controller!.page, tab);

          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
      });

      testWidgets('Settings is reachable from the expense drawer on ${platform.name}', (tester) async {
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
            activeCompanyProvider.overrideWithValue(testCompany),
            userProfileProvider.overrideWith(
              () => _TestProfileNotifier(
                testProfile.copyWith(phoneNumber: '', email: ''),
              ),
            ),
            expenseRepositoryProvider.overrideWithValue(expenseRepo),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(buildExpenseShellApp(
          platform: platform,
          container: container,
        ));
        await tester.pumpAndSettle();

        // Open drawer
        final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
        scaffoldState.openDrawer();
        await tester.pumpAndSettle();

        expect(find.byType(ExpenseSidebarDrawer), findsOneWidget);

        // Tap Settings
        final settingsTile = find.widgetWithText(ListTile, 'Settings');
        expect(settingsTile, findsOneWidget);
        await tester.tap(settingsTile);
        await tester.pumpAndSettle();

        // SettingsScreen is displayed
        final settings = find.byType(SettingsScreen);
        expect(settings, findsOneWidget);
        final settingsList = find.descendant(
          of: settings,
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('Home screen widget setup'),
          120,
          scrollable: settingsList,
        );
        expect(find.text('Home screen widget setup'), findsOneWidget);
        expect(find.text('Personal details, wallets and categories'), findsNothing);
        expect(find.text('Delete Paypr account'), findsNothing);

        await tester.scrollUntilVisible(
          find.text('Help & support'),
          240,
          scrollable: settingsList,
        );
        await tester.pumpAndSettle();
        expect(find.text('Load sample data'), findsNothing);
        expect(find.text('DEVELOPER & DEBUG'), findsNothing);

        await tester.tap(find.text('Help & support'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('How do I add or find a transaction?'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Expense, Income, or Transfer'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        const appInfo = MethodChannel('com.paypr.app/app_info');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(appInfo, (_) async => '2.4.1 (27)');
        addTearDown(() => messenger.setMockMethodCallHandler(appInfo, null));
        await tester.scrollUntilVisible(
          find.text('About Paypr'),
          180,
          scrollable: settingsList,
        );
        await tester.tap(find.text('About Paypr'));
        await tester.pumpAndSettle();
        expect(find.text('Version 2.4.1 (27)'), findsOneWidget);
        await tester.ensureVisible(find.text('Open-source licenses'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open-source licenses'));
        await tester.pumpAndSettle();
        expect(find.byType(LicensePage), findsOneWidget);
      });
    }

    testWidgets('Expense drawer does not offer an in-place Ledger upgrade', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
      ));
      await tester.pumpAndSettle();

      // Open drawer
      final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
      scaffoldState.openDrawer();
      await tester.pumpAndSettle();

      expect(find.byType(Drawer), findsOneWidget);
      expect(find.text('Upgrade to Business Ledger'), findsNothing);
    });
  });

  group('Prompt UI-3 – Expense Home Tab matches Dashboard', () {
    testWidgets('Home pumps with seeded data on both Android and iOS platforms', (tester) async {
      tester.view.physicalSize = const Size(540, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final currentMonth = DateTime.now();
      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
        date: currentMonth,
        narration: 'Lunch at Cafe',
      );

      // 1. Android
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      expect(find.byType(ExpenseHomeScreen), findsOneWidget);
      expect(find.text('Spent this month'), findsOneWidget);
      expect(find.text('Income this month'), findsNothing);
      expect(find.byKey(const Key('expense_balance_card')), findsNothing);
      expect(find.byType(CategoryBreakdownCard), findsOneWidget);
      expect(find.byType(AdaptiveSectionHeader), findsNWidgets(2));
      expect(find.text('Recent Transactions'), findsOneWidget);
      expect(find.text('Lunch at Cafe'), findsOneWidget);

      final homeFab = find.byKey(const Key('expense_primary_fab'));
      expect(
        find.descendant(of: homeFab, matching: find.byIcon(Icons.add_rounded)),
        findsOneWidget,
      );
      final homeList = find.ancestor(
        of: find.text('Recent Transactions'),
        matching: find.byType(ListView),
      );
      expect(
        tester.getBottomLeft(homeList).dy,
        closeTo(tester.getTopLeft(find.byType(NavigationBar)).dy, 1),
      );

      await tester.tap(find.text('Lunch at Cafe'));
      await tester.pumpAndSettle();
      final transactionsPage = find.byType(ExpenseTransactionsScreen);
      final details = find.byType(TransactionDetailsScreen);
      expect(transactionsPage, findsOneWidget);
      expect(details, findsOneWidget);
      expect(
        find.descendant(of: details, matching: find.text('Lunch at Cafe')),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(details, findsNothing);
      expect(transactionsPage, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseHomeScreen), findsOneWidget);
      expect(transactionsPage, findsNothing);

      // 2. iOS
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.iOS));
      await tester.pumpAndSettle();

      expect(find.byType(ExpenseHomeScreen), findsOneWidget);
      expect(find.text('Spent this month'), findsOneWidget);
      expect(find.text('Income this month'), findsNothing);
      expect(find.byKey(const Key('expense_balance_card')), findsNothing);
      expect(find.byType(CategoryBreakdownCard), findsOneWidget);
      expect(find.byType(AdaptiveSectionHeader), findsNWidgets(2));
      expect(find.text('RECENT TRANSACTIONS'), findsOneWidget);
      expect(find.byTooltip('My Account'), findsOneWidget);
      await tester.tap(find.text('Transactions'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseTransactionsScreen), findsOneWidget);
      expect(find.byKey(const Key('expense_ios_add_button')), findsOneWidget);
    });

    testWidgets('displays expanded spent card with daily average', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
      );

      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      expect(find.text('Spent this month'), findsOneWidget);
      expect(find.textContaining('Daily average:'), findsOneWidget);
    });

    testWidgets('empty state shows with no transactions', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // No transactions added
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      expect(find.text('Your first expense'), findsOneWidget);
      expect(find.text('Welcome!'), findsOneWidget);
      expect(find.text('Spent this month'), findsOneWidget);
      expect(find.byKey(const Key('expense_prev_month_btn')), findsNothing);
      expect(find.byType(CategoryBreakdownCard), findsNothing);
      expect(find.text('Recent Transactions'), findsNothing);
      expect(find.byKey(const Key('home_first_expense_action')), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
      expect(find.text('See all'), findsNothing);
    });

    testWidgets('changing the overview month leaves today’s spending in place', (tester) async {
      tester.view.physicalSize = const Size(375, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final currentNow = DateTime.now();
      final yesterday = DateTime(currentNow.year, currentNow.month, currentNow.day - 1, 12);
      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
        date: currentNow,
      );
      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 1200,
        date: yesterday,
      );
      await expenseRepo.addIncome(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.salaryId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 8000,
        date: currentNow,
      );
      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      final todayAmount = find.descendant(
        of: find.byKey(const Key('expense_spent_today_amount')),
        matching: find.text(CurrencyFormatter.format(4500, currencyCode: 'INR')),
      );
      expect(todayAmount, findsOneWidget);
      expect(
        tester.getTopRight(find.text('Today')).dx,
        greaterThan(tester.getTopRight(find.text('Spent this month')).dx),
      );
      final currentMonthStr = DateFormat('MMMM yyyy').format(currentNow);
      expect(find.text(currentMonthStr), findsOneWidget);

      // Tap previous month button
      final prevBtn = find.byKey(const Key('expense_prev_month_btn'));
      expect(prevBtn, findsOneWidget);
      await tester.tap(prevBtn);
      await tester.pumpAndSettle();

      final prevMonthDate = DateTime(currentNow.year, currentNow.month - 1, 1);
      final prevMonthStr = DateFormat('MMMM yyyy').format(prevMonthDate);
      expect(find.text(prevMonthStr), findsOneWidget);
      expect(todayAmount, findsOneWidget);
    });

    testWidgets('pull-to-refresh triggers', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(buildExpenseShellApp(platform: TargetPlatform.android));
      await tester.pumpAndSettle();

      final refreshFinder = find.byType(AppPullToRefresh);
      expect(refreshFinder, findsOneWidget);

      // Trigger pull to refresh gesture
      await tester.fling(refreshFinder, const Offset(0.0, 300.0), 1000.0);
      await tester.pumpAndSettle();
    });

    testWidgets('Home category breakdown opens six-month Reports and filters by row', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final currentMonth = DateTime.now();
      final previousMonth = DateTime(currentMonth.year, currentMonth.month - 1, 8);
      await expenseRepo.addIncome(
        categoryAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.salaryId}',
        walletAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 250000,
        date: previousMonth,
        narration: 'Pay day',
      );
      await expenseRepo.addExpense(
        categoryAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId:
            '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 3200,
        date: previousMonth,
        narration: 'Previous month lunch',
      );
      await expenseRepo.addExpense(
        categoryAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId: '${expenseCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
        date: currentMonth,
        narration: 'Lunch at Cafe',
      );

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(_FakeSyncEngine(db: db)),
          activeCompanyProvider.overrideWithValue(testCompany),
          userProfileProvider.overrideWith(() => _TestProfileNotifier(testProfile)),
          expenseRepositoryProvider.overrideWithValue(expenseRepo),
        ],
      );
      addTearDown(container.dispose);
      container.read(transactionFiltersProvider.notifier).updateFilters(
        TransactionFilters(
          startDate: DateTime(currentMonth.year, currentMonth.month),
          type: VoucherType.expense,
        ),
      );

      await tester.pumpWidget(buildExpenseShellApp(
        platform: TargetPlatform.android,
        container: container,
      ));
      await tester.pumpAndSettle();

      final breakdown = tester.widget<CategoryBreakdownCard>(
        find.byType(CategoryBreakdownCard),
      );
      expect(breakdown.categoryTotalsInCents.values, [4500]);
      await tester.tap(find.text('Category Breakdown'));
      await tester.pumpAndSettle();
      expect(container.read(expenseTabControllerProvider).currentIndex, 3);
      expect(find.text('Spending by category'), findsOneWidget);
      final chart = find.byWidgetPredicate(
        (widget) => widget is Semantics &&
            widget.properties.label == 'Monthly trend bar chart',
      );
      final trend = tester.widget<Semantics>(chart).properties.value;
      final previousLabel = DateFormat('MMM yyyy').format(previousMonth);
      final income = CurrencyFormatter.format(250000);
      final expense = CurrencyFormatter.format(3200);
      expect(trend, contains('$previousLabel: Income $income, Expense $expense'));
      container.read(expenseTabControllerProvider.notifier).setTab(0);
      await tester.pumpAndSettle();
      // Find Food category row or tap target in CategoryBreakdownCard
      final foodTile = find.text('Food & Dining');
      expect(foodTile, findsOneWidget);
      await tester.tap(foodTile);
      await tester.pumpAndSettle();

      expect(container.read(expenseTabControllerProvider).currentIndex, 3);
      // Verify filter category is set
      final activeFilters = container.read(transactionFiltersProvider);
      expect(activeFilters.categoryIds, contains('${expenseCompanyId}_${ExpenseTrackerDefaults.foodDiningId}'));
    });
  });
}

class _FakeSyncEngine extends SyncEngine {
  _FakeSyncEngine({required super.db});

  @override
  Future<SyncResult> syncAll({String? companyId}) async {
    return SyncResult(
      success: true,
      itemsPushed: 0,
      itemsPulled: 0,
      timestamp: DateTime.now(),
    );
  }
}

class _TestProfileNotifier extends UserProfileNotifier {
  final UserProfile _initial;
  _TestProfileNotifier(this._initial);

  @override
  UserProfile build() => _initial;

  @override
  void updateProfile(UserProfile updated) {
    state = updated;
  }
}
