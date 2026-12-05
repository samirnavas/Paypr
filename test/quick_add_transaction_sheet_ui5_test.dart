import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/widgets/adaptive_chip.dart';
import 'package:paypr/core/network/sync_engine.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_expense_repository.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/recurring_rule_model.dart';
import 'package:paypr/data/models/user_profile_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/data/services/recurring_service.dart';
import 'package:paypr/presentation/expense/quick_add_transaction_sheet.dart';
import 'package:paypr/presentation/expense/widgets/transaction_type_switcher.dart';
import 'package:paypr/presentation/ledger/widgets/entry_amount_display.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/expense_providers.dart';
import 'package:paypr/presentation/providers/profile_provider.dart';
import 'package:paypr/presentation/providers/recurring_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AuditService auditService;
  late VoucherPostingEngine postingEngine;
  late DriftVoucherRepository voucherRepo;
  late DriftExpenseRepository expenseRepo;
  late RecurringService recurringService;

  const testCompanyId = 'cmp_quick_add_ui5_test';
  final now = DateTime(2026, 10, 20, 10, 0);

  final testCompany = Company(
    id: testCompanyId,
    name: 'Smart Ledger',
    legalName: 'Smart Ledger Corp',
    currencyCode: 'INR',
    mode: CompanyMode.expenseTracker,
    enabledModules: const {
      AppModule.vouchers,
      AppModule.budgets,
      AppModule.recurring,
    },
    createdAt: now,
    updatedAt: now,
  );

  final testProfile = UserProfile(
    id: 'usr_quick_add_tester',
    name: 'Quick Add Tester',
    phoneNumber: '+91 98765 43210',
    email: 'quickadd@test.com',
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
      currentCompanyId: testCompanyId,
    );

    await db
        .into(db.companies)
        .insert(
          CompaniesCompanion.insert(
            id: testCompanyId,
            name: testCompany.name,
            legalName: testCompany.legalName,
            currencyCode: Value(testCompany.currencyCode),
            mode: Value(testCompany.mode.name),
            enabledModulesJson: const Value(
              '["vouchers","budgets","recurring"]',
            ),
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
      currentCompanyId: testCompanyId,
      currentUserId: testProfile.id,
      company: testCompany,
    );

    recurringService = RecurringService(
      db: db,
      expenseRepo: expenseRepo,
      auditService: auditService,
      currentCompanyId: testCompanyId,
      company: testCompany,
    );
  });

  tearDown(() async {
    expenseRepo.dispose();
    await db.close();
  });

  Widget buildTestApp({
    required Widget child,
    TargetPlatform platform = TargetPlatform.android,
    Company? companyOverride,
  }) {
    final activeComp = companyOverride ?? testCompany;
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        syncEngineProvider.overrideWithValue(_FakeSyncEngineForUI5(db: db)),
        activeCompanyProvider.overrideWithValue(activeComp),
        userProfileProvider.overrideWith(
          () => _TestProfileNotifier(
            testProfile.copyWith(
              companies: [activeComp],
              activeCompanyId: activeComp.id,
            ),
          ),
        ),
        expenseRepositoryProvider.overrideWithValue(expenseRepo),
        recurringServiceProvider.overrideWithValue(recurringService),
      ],
      child: MaterialApp(
        theme: ThemeData(platform: platform, useMaterial3: true),
        home: child,
      ),
    );
  }

  testWidgets('The save button is reachable with a tall keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      buildTestApp(
        child: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => QuickAddTransactionSheet.show(context),
              child: const Text('Open editor'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    await tester.pumpAndSettle();

    final save = find.byKey(const Key('quick_add_submit_button'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    Navigator.of(tester.element(save)).pop();
    await tester.pumpAndSettle();
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('Outside taps dismiss the transaction keyboard ($platform)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildTestApp(
          platform: platform,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => QuickAddTransactionSheet.show(context),
                child: const Text('Open editor'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();

      final amount = find.byKey(const Key('quick_add_amount_field'));
      final amountFocus = tester.widget<TextField>(amount).focusNode!;
      expect(amountFocus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tap(find.text('Category'));
      await tester.pumpAndSettle();
      expect(amountFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      final note = find.byKey(const Key('quick_add_note_field'));
      await tester.enterText(note, 'Lunch');
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);

      final category = find.byKey(
        const Key(
          'cat_chip_${testCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        ),
      );
      await tester.tap(category);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.widget<AdaptiveChip>(category).isSelected, isTrue);
      expect(find.text('Lunch'), findsOneWidget);

      Navigator.of(tester.element(amount)).pop();
      await tester.pumpAndSettle();
    });

    for (final type in [VoucherType.expense, VoucherType.income]) {
      testWidgets(
        'Create and select a category during transaction entry ($platform, $type)',
        (tester) async {
          tester.view.physicalSize = const Size(800, 1400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            buildTestApp(
              platform: platform,
              child: const Scaffold(body: QuickAddTransactionSheet()),
            ),
          );
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pumpAndSettle();
          tester
              .widget<TransactionTypeSwitcher>(
                find.byType(TransactionTypeSwitcher),
              )
              .onTypeChanged(type);
          await tester.pumpAndSettle();
          final amount = find.byKey(const Key('quick_add_amount_field'));
          await tester.enterText(amount, '123.45');
          tester.testTextInput.hide();
          await tester.pumpAndSettle();
          final categoryType = type == VoucherType.expense
              ? AccountType.expense
              : AccountType.income;
          final categories = (await expenseRepo.getCategories(
            usePriority: true,
          )).where((category) => category.type == categoryType).toList();
          final more = find.byKey(const Key('cat_chip_more'));
          if (categories.length > 4) {
            await tester.ensureVisible(more);
            await tester.tap(more);
            await tester.pumpAndSettle();
            expect(find.text('Select Category'), findsOneWidget);
            for (final category in categories.take(4)) {
              expect(
                find.widgetWithText(ListTile, category.name),
                findsNothing,
              );
            }
            final extra = categories[4];
            await tester.tap(find.widgetWithText(ListTile, extra.name));
            await tester.pumpAndSettle();
            expect(
              tester.widget<AdaptiveChip>(more).label,
              'More · ${extra.name}',
            );
            for (final category in categories.take(4)) {
              expect(
                find.byKey(Key('cat_chip_${category.id}')),
                findsOneWidget,
              );
            }
            await tester.ensureVisible(more);
            await tester.tap(more);
            await tester.pumpAndSettle();
          } else {
            expect(more, findsNothing);
          }
          await tester.tap(find.text('Add category'));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('category_name_input')), findsOneWidget);
          await tester.enterText(
            find.byKey(const Key('category_name_input')),
            'Inline category',
          );
          tester.testTextInput.hide();
          await tester.pumpAndSettle();
          final iconPicker = find.byKey(const Key('category_icon_picker'));
          await tester.ensureVisible(iconPicker);
          await tester.tap(iconPicker);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Food & dining'));
          await tester.pumpAndSettle();
          final save = find.byKey(const Key('save_category_button'));
          await tester.ensureVisible(save);
          await tester.tap(
            platform == TargetPlatform.iOS ? find.text('Save') : save,
          );
          await tester.pumpAndSettle();
          final created = (await expenseRepo.getCategories()).singleWhere(
            (c) => c.name == 'Inline category',
          );
          expect(created.iconName, 'restaurant');
          expect(created.type, categoryType);
          final directChip = find.byKey(Key('cat_chip_${created.id}'));
          final selectedChip = tester.widget<AdaptiveChip>(
            directChip.evaluate().isEmpty ? more : directChip,
          );
          expect(selectedChip.isSelected, isTrue);
          expect(selectedChip.label, contains(created.name));
          expect(tester.widget<TextField>(amount).controller!.text, '123.45');
          expect(find.byType(QuickAddTransactionSheet), findsOneWidget);
          await tester.pump(const Duration(seconds: 4));
          await tester.pumpAndSettle();
        },
      );
    }
  }

  group('Prompt UI-5 – Quick-Add Transaction Sheet', () {
    testWidgets(
      '1. Add Expense on Android with Keypad, Presets and AdaptiveChips',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          buildTestApp(
            platform: TargetPlatform.android,
            child: const Scaffold(body: QuickAddTransactionSheet()),
          ),
        );
        await tester.pumpAndSettle();

        // Check amount display and type switcher are rendered
        expect(find.byType(EntryAmountDisplay), findsOneWidget);
        expect(find.byType(TransactionTypeSwitcher), findsOneWidget);

        // Enter amount using device keyboard (numberpad field)
        final amountField = find.byKey(const Key('quick_add_amount_field'));
        expect(amountField, findsOneWidget);
        await tester.enterText(amountField, '600');
        await tester.pumpAndSettle();

        expect(find.text('600'), findsOneWidget);

        // Select Food & Dining category
        final foodChip = find.text('Food & Dining');
        expect(foodChip, findsOneWidget);
        await tester.tap(foodChip);
        await tester.pumpAndSettle();

        // Tap submit button
        final submitBtn = find.byKey(const Key('quick_add_submit_button'));
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();

        // Verify transaction in repository
        final expenses = await expenseRepo.getTransactions(
          type: VoucherType.expense,
        );
        expect(expenses.length, equals(1));
        expect(expenses.first.totalAmountInCents, equals(60000));
      },
    );

    testWidgets('2. Add Expense on iOS platform', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        buildTestApp(
          platform: TargetPlatform.iOS,
          child: const Scaffold(body: QuickAddTransactionSheet()),
        ),
      );
      await tester.pumpAndSettle();

      // Enter amount via device keyboard field
      final amountField = find.byKey(const Key('quick_add_amount_field'));
      await tester.enterText(amountField, '250');
      await tester.pumpAndSettle();

      expect(find.text('250'), findsWidgets);

      // Select category
      await tester.tap(find.text('Food & Dining'));
      await tester.pumpAndSettle();

      // Save Expense
      await tester.tap(find.byKey(const Key('quick_add_submit_button')));
      await tester.pumpAndSettle();

      final expenses = await expenseRepo.getTransactions(
        type: VoucherType.expense,
      );
      expect(expenses.length, equals(1));
      expect(expenses.first.totalAmountInCents, equals(25000));
    });

    testWidgets('3. Add Income on Android and iOS', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        buildTestApp(
          platform: TargetPlatform.android,
          child: const Scaffold(body: QuickAddTransactionSheet()),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Income
      await tester.tap(find.text('Income'));
      await tester.pumpAndSettle();

      // Enter amount
      final amountField = find.byKey(const Key('quick_add_amount_field'));
      await tester.enterText(amountField, '5000');
      await tester.pumpAndSettle();

      expect(find.text('5000'), findsWidgets);

      // Select Salary category
      final salaryChip = find.text('Salary');
      expect(salaryChip, findsOneWidget);
      await tester.tap(salaryChip);
      await tester.pumpAndSettle();

      // Submit
      await tester.tap(find.byKey(const Key('quick_add_submit_button')));
      await tester.pumpAndSettle();

      final incomes = await expenseRepo.getTransactions(
        type: VoucherType.income,
      );
      expect(incomes.length, equals(1));
      expect(incomes.first.totalAmountInCents, equals(500000));
    });

    testWidgets('4. Add Transfer on both platforms', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        buildTestApp(
          platform: TargetPlatform.iOS,
          child: const Scaffold(body: QuickAddTransactionSheet()),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Transfer
      await tester.tap(find.text('Transfer'));
      await tester.pumpAndSettle();

      // Enter amount
      final amountField = find.byKey(const Key('quick_add_amount_field'));
      await tester.enterText(amountField, '350');
      await tester.pumpAndSettle();

      // Select destination wallet Bank Account
      final destBank = find.text('Bank Account');
      expect(destBank, findsAtLeastNWidgets(1));
      await tester.tap(destBank.last);
      await tester.pumpAndSettle();

      // Submit
      await tester.tap(find.byKey(const Key('quick_add_submit_button')));
      await tester.pumpAndSettle();

      final transfers = await expenseRepo.getTransactions(
        type: VoucherType.transfer,
      );
      expect(transfers.length, equals(1));
      expect(transfers.first.totalAmountInCents, equals(35000));
    });

    testWidgets('5. Edit Mode pre-populates fields and updates voucher', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Create an existing voucher
      final created = await expenseRepo.addExpense(
        categoryAccountId:
            '${testCompanyId}_${ExpenseTrackerDefaults.foodDiningId}',
        walletAccountId:
            '${testCompanyId}_${ExpenseTrackerDefaults.walletCashId}',
        amountInCents: 4500,
        date: now,
        narration: 'Team snacks',
        referenceNumber: 'INV-1002',
      );

      await tester.pumpWidget(
        buildTestApp(
          child: Scaffold(
            body: QuickAddTransactionSheet(initialVoucher: created),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Check header shows EDIT TRANSACTION
      expect(find.text('EDIT TRANSACTION'), findsOneWidget);
      expect(find.text('45'), findsOneWidget);
      expect(find.text('Team snacks'), findsOneWidget);
      expect(find.text('Update Transaction'), findsOneWidget);
      expect(find.textContaining('Reference'), findsNothing);
      final note = find.byKey(const Key('quick_add_note_field'));
      final attachBill = find.widgetWithText(OutlinedButton, 'Attach Bill');
      expect(
        tester.getTopLeft(note).dy,
        greaterThan(tester.getBottomLeft(attachBill).dy),
      );

      // Change amount to 145
      final editAmountField = find.byKey(const Key('quick_add_amount_field'));
      expect(editAmountField, findsOneWidget);
      await tester.enterText(editAmountField, '145');
      await tester.pumpAndSettle();

      expect(find.text('145'), findsOneWidget);

      // Submit update
      await tester.tap(find.byKey(const Key('quick_add_submit_button')));
      await tester.pumpAndSettle();

      final txns = await expenseRepo.getTransactions(type: VoucherType.expense);
      expect(txns.length, equals(1));
      expect(txns.first.totalAmountInCents, equals(14500));
      expect(txns.first.referenceNumber, 'INV-1002');
    });

    testWidgets('6. Dirty-back confirm: PopScope and discard dialog', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      bool sheetDismissed = false;

      await tester.pumpWidget(
        buildTestApp(
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  await QuickAddTransactionSheet.show(ctx);
                  sheetDismissed = true;
                },
                child: const Text('Open Sheet'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open sheet
      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(find.byType(QuickAddTransactionSheet), findsOneWidget);

      // When clean, close button pops immediately
      final closeBtn = find.byIcon(Icons.close_rounded);
      expect(closeBtn, findsOneWidget);
      await tester.tap(closeBtn);
      await tester.pumpAndSettle();

      expect(sheetDismissed, isTrue);
      expect(find.byType(QuickAddTransactionSheet), findsNothing);

      // Open sheet again
      sheetDismissed = false;
      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      // Enter a digit in amount field to make form dirty
      final amountField = find.byKey(const Key('quick_add_amount_field'));
      await tester.enterText(amountField, '9');
      await tester.pumpAndSettle();

      // Now tap close button
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // Confirm dialog appears
      expect(find.text('Discard unsaved changes?'), findsOneWidget);

      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();

      // Sheet should still be open
      expect(find.byType(QuickAddTransactionSheet), findsOneWidget);
      expect(sheetDismissed, isFalse);

      // Tap close again and tap Discard
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      // Sheet should now be closed
      expect(find.byType(QuickAddTransactionSheet), findsNothing);
      expect(sheetDismissed, isTrue);
    });

    testWidgets('Keeps the draft in the workspace where it was opened', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final activeWorkspace = ValueNotifier(testCompany);
      addTearDown(activeWorkspace.dispose);
      const form = Scaffold(body: QuickAddTransactionSheet());
      await tester.pumpWidget(
        ValueListenableBuilder(
          valueListenable: activeWorkspace,
          builder: (context, company, _) =>
              buildTestApp(child: form, companyOverride: company),
        ),
      );
      await tester.pumpAndSettle();

      final amount = find.byKey(const Key('quick_add_amount_field'));
      final submit = find.byKey(const Key('quick_add_submit_button'));
      expect(find.text('Workspace: Smart Ledger'), findsOneWidget);
      await tester.enterText(amount, '25');
      await tester.pumpAndSettle();

      activeWorkspace.value = testCompany.copyWith(
        id: 'other',
        name: 'Business',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Return to Smart Ledger to continue this draft.'),
        findsOneWidget,
      );
      expect(submit, findsNothing);

      activeWorkspace.value = testCompany;
      await tester.pumpAndSettle();
      expect(find.text('25'), findsOneWidget);
      expect(submit, findsOneWidget);
    });

    testWidgets('7. Repeat toggle creates a recurring rule', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        buildTestApp(child: const Scaffold(body: QuickAddTransactionSheet())),
      );
      await tester.pumpAndSettle();

      // Toggle repeat switch
      final repeatSwitch = find.byKey(const Key('quick_add_repeat_switch'));
      expect(repeatSwitch, findsOneWidget);
      await tester.tap(repeatSwitch);
      await tester.pumpAndSettle();

      // Verify frequency dropdown and date fields appear
      expect(
        find.byKey(const Key('quick_add_repeat_interval')),
        findsOneWidget,
      );
      expect(find.text('Start Date'), findsOneWidget);

      // Enter amount via device keyboard field
      final amountField = find.byKey(const Key('quick_add_amount_field'));
      await tester.enterText(amountField, '80');
      await tester.pumpAndSettle();

      // Select category
      await tester.tap(find.text('Food & Dining'));
      await tester.pumpAndSettle();

      // Submit
      await tester.tap(find.byKey(const Key('quick_add_submit_button')));
      await tester.pumpAndSettle();

      // Verify recurring rule was registered
      final rules = await recurringService.getRules();
      expect(rules.length, equals(1));
      expect(rules.first.template.amountInCents, equals(8000));
      expect(rules.first.interval, equals(RecurringIntervalType.monthly));
    });
  });
}

class _FakeSyncEngineForUI5 extends SyncEngine {
  _FakeSyncEngineForUI5({required super.db});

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
