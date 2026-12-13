import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/constants/colors.dart';
import 'package:paypr/presentation/expense/widgets/category_breakdown_grid.dart';
import 'package:paypr/core/widgets/adaptive_chip.dart';
import 'package:paypr/core/widgets/adaptive_controls.dart';
import 'package:paypr/core/widgets/adaptive_list_row.dart';
import 'package:paypr/core/widgets/adaptive_section_header.dart';
import 'package:paypr/core/widgets/adaptive_surface_card.dart';
import 'package:paypr/core/utils/currency_formatter.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/presentation/expense/expense_csv_import_sheet.dart';
import 'package:paypr/presentation/expense/expense_reports_screen.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/expense_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final company = Company(
    id: 'cmp_ui7_test',
    name: 'UI7 Test Company',
    legalName: 'UI7 Test Company Inc',
    currencyCode: 'USD',
    mode: CompanyMode.expenseTracker,
    enabledModules: {AppModule.dataImport, AppModule.budgets},
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  final category = AccountModel(
    id: 'cat_groceries',
    companyId: company.id,
    code: '5100',
    name: 'Groceries',
    type: AccountType.expense,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  final wallet = AccountModel(
    id: 'w_cash',
    companyId: company.id,
    code: '1001',
    name: 'Main Wallet',
    type: AccountType.asset,
    currentBalanceInCents: 50000,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  final now = DateTime.now();
  final List<VoucherModel> testVouchers = [
    VoucherModel(
      id: 'v_1',
      companyId: company.id,
      voucherNumber: 'EXP-1',
      date: DateTime(now.year, now.month, 5),
      type: VoucherType.expense,
      totalAmountInCents: 3500, // $35.00
      walletAccountId: wallet.id,
      categoryAccountId: category.id,
      narration: 'Grocery run',
      createdAt: now,
      updatedAt: now,
    ),
    VoucherModel(
      id: 'v_2',
      companyId: company.id,
      voucherNumber: 'INC-1',
      date: DateTime(now.year, now.month, 10),
      type: VoucherType.income,
      totalAmountInCents: 10000, // $100.00
      walletAccountId: wallet.id,
      categoryAccountId: category.id,
      narration: 'Salary bonus',
      createdAt: now,
      updatedAt: now,
    ),
  ];

  Widget buildAppWithScreen({
    required TargetPlatform platform,
    required Widget child,
    List<VoucherModel>? vouchers,
    List<AccountModel>? wallets,
  }) {
    return ProviderScope(
      overrides: [
        activeCompanyProvider.overrideWithValue(company),
        reportTransactionsProvider.overrideWith(
          (ref, range) async => vouchers ?? testVouchers,
        ),
        categoriesProvider.overrideWith((ref) async => [category]),
        walletsProvider.overrideWith((ref) async => wallets ?? [wallet]),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true, platform: platform),
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets(
    'Report category selector follows breakdown selection and can reset it',
    (tester) async {
      await tester.pumpWidget(
        buildAppWithScreen(
          platform: TargetPlatform.android,
          child: const ExpenseReportsScreen(),
        ),
      );
      await tester.pumpAndSettle();
      final selector = find.byKey(const Key('report_category_selector'));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ExpenseReportsScreen)),
      );
      expect(
        tester.widget<AdaptiveDropdownField<String>>(selector).value,
        'all_categories',
      );
      tester.widget<AdaptiveDropdownField<String>>(selector).onChanged!(
        category.id,
      );
      await tester.pumpAndSettle();
      expect(container.read(transactionFiltersProvider).categoryIds, [
        category.id,
      ]);
      expect(
        tester.widget<AdaptiveDropdownField<String>>(selector).value,
        category.id,
      );
      tester.widget<AdaptiveDropdownField<String>>(selector).onChanged!(
        'all_categories',
      );
      await tester.pumpAndSettle();
      expect(container.read(transactionFiltersProvider).categoryIds, isNull);
      expect(
        tester.widget<AdaptiveDropdownField<String>>(selector).value,
        'all_categories',
      );
      container
          .read(transactionFiltersProvider.notifier)
          .updateFilters(TransactionFilters(categoryIds: [category.id]));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AdaptiveDropdownField<String>>(selector).value,
        category.id,
      );
    },
  );

  group('Prompt UI-7 Reports & Export Sheet Tests', () {
    testWidgets(
      'Line chart animates and connects through a zero-income month',
      (tester) async {
        DateTime month(int offset) => DateTime(now.year, now.month + offset, 5);
        await tester.pumpWidget(
          buildAppWithScreen(
            platform: TargetPlatform.android,
            child: const ExpenseReportsScreen(),
            vouchers: [
              for (final offset in [-2, -1, 0])
                testVouchers.first.copyWith(
                  id: 'expense$offset',
                  date: month(offset),
                ),
              for (final offset in [-2, 0])
                testVouchers.last.copyWith(
                  id: 'income$offset',
                  date: month(offset),
                ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show line chart'));
        await tester.pump();
        final chart = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Monthly trend line chart',
        );
        final plot = find.descendant(
          of: chart,
          matching: find.byType(CustomPaint),
        );
        final size = tester.getSize(plot);
        final baseline = size.height - 24;
        final slot = size.width / 6;
        double center(int index) => index * slot + slot / 2;
        final income = Theme.of(tester.element(plot)).colorScheme.income;

        expect(
          plot,
          paints
            ..line(strokeWidth: 1)
            ..line(strokeWidth: 1)
            ..line(
              p1: Offset(center(3), baseline),
              p2: Offset(center(4), baseline),
              color: income,
            ),
        );
        await tester.pumpAndSettle();
        final peak = baseline - baseline * 0.85;
        expect(
          plot,
          paints
            ..line(strokeWidth: 1)
            ..line(strokeWidth: 1)
            ..line(
              p1: Offset(center(3), peak),
              p2: Offset(center(4), baseline),
              color: income,
            )
            ..line(strokeWidth: 2)
            ..line(
              p1: Offset(center(4), baseline),
              p2: Offset(center(5), peak),
              color: income,
            ),
        );
      },
    );

    testWidgets(
      'Reports highlights one expense month, zero income, and wallet credit',
      (tester) async {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          buildAppWithScreen(
            platform: TargetPlatform.android,
            child: const ExpenseReportsScreen(),
            vouchers: [testVouchers.first],
            wallets: [
              wallet.copyWith(currentBalanceInCents: -6800),
              wallet.copyWith(
                id: 'w_credit',
                name: 'BOB',
                type: AccountType.liability,
                currentBalanceInCents: -4100,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final chart = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Monthly trend bar chart',
        );
        final description = tester.widget<Semantics>(chart).properties.value!;
        expect('No activity'.allMatches(description), hasLength(5));
        expect('Expense'.allMatches(description), hasLength(1));
        expect(find.text('No activity'), findsOneWidget);
        await tester.tap(find.byTooltip('Show line chart'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Show bar chart'), findsOneWidget);

        final list = find.byType(Scrollable).first;
        final average = find.text('Avg. Daily Spend');
        await tester.scrollUntilVisible(average, 200, scrollable: list);
        final summary = find.ancestor(
          of: average,
          matching: find.byType(AdaptiveSurfaceCard),
        );
        final colors = Theme.of(tester.element(average)).colorScheme;
        Text summaryAmount(int cents) => tester.widget<Text>(
          find.descendant(
            of: summary,
            matching: find.text(
              CurrencyFormatter.format(cents, currencyCode: 'USD'),
            ),
          ),
        );
        expect(summaryAmount(0).style?.color, colors.onSurfaceVariant);
        expect(summaryAmount(3500).style?.color, colors.expense);

        await tester.scrollUntilVisible(
          find.text('Wallet balance history'),
          160,
          scrollable: list,
        );
        expect(find.text('Credit'), findsNothing);
        expect(
          find.text(CurrencyFormatter.format(-4100, currencyCode: 'USD')),
          findsNothing,
        );
        final container = ProviderScope.containerOf(
          tester.element(find.byType(ExpenseReportsScreen)),
        );
        container.read(hideWalletBalancesProvider.notifier).toggle();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Credit'),
          160,
          scrollable: list,
        );
        final position = tester.state<ScrollableState>(list).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.text('BOB').hitTestable(), findsOneWidget);
        expect(
          find
              .text(CurrencyFormatter.format(-4100, currencyCode: 'USD'))
              .hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Credit').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Category breakdown lays out three spending tiles per row', (
      tester,
    ) async {
      var foodTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: CategoryBreakdownGrid(
                currencyCode: 'USD',
                tiles: [
                  for (final name in ['Food', 'Travel', 'Bills', 'Other'])
                    (
                      name: name,
                      amountInCents: 1250,
                      percentage: 25.0,
                      onTap: name == 'Food' ? () => foodTapped = true : null,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final firstRow = tester.getTopLeft(find.text('Food')).dy;
      expect(tester.getTopLeft(find.text('Travel')).dy, firstRow);
      expect(tester.getTopLeft(find.text('Bills')).dy, firstRow);
      expect(tester.getTopLeft(find.text('Other')).dy, greaterThan(firstRow));
      expect(find.text('25%'), findsNWidgets(4));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.tap(find.text('Food'));
      expect(foodTapped, isTrue);
    });

    testWidgets('Unfolded reports stack cards independently in each column', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(760, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        buildAppWithScreen(
          platform: TargetPlatform.android,
          child: const ExpenseReportsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      Rect card(String title) => tester.getRect(
        find.ancestor(
          of: find.text(title),
          matching: find.byType(AdaptiveSurfaceCard),
        ),
      );

      final trend = card('Monthly trend');
      final categories = card('Spending by category');
      final income = card('Income vs expense');
      final wallets = card('Wallet balance history');

      expect(categories.top, trend.top);
      expect(categories.left, closeTo(trend.right + 16, .5));
      expect(income.left, categories.left);
      expect(income.top, closeTo(categories.bottom + 16, .5));
      expect(wallets.left, trend.left);
      expect(wallets.top, closeTo(trend.bottom + 16, .5));
      expect(income.top, lessThan(wallets.top));

      await tester.tap(find.byTooltip('Show line chart'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(400, 900);
      await tester.pumpAndSettle();
      expect(card('Spending by category').left, card('Monthly trend').left);
      expect(
        card('Spending by category').top,
        closeTo(card('Monthly trend').bottom + 16, .5),
      );
      expect(find.byTooltip('Show bar chart'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Reports tab renders on Android with AdaptiveChips and Section Cards',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildAppWithScreen(
            platform: TargetPlatform.android,
            child: const ExpenseReportsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        // Period selector chip row
        expect(find.byType(AdaptiveChipRow<ReportDateFilter>), findsOneWidget);
        expect(find.text('This Month'), findsWidgets);
        expect(find.text('Last 3 Months'), findsWidgets);
        expect(find.text('This Year'), findsWidgets);
        expect(find.text('Custom'), findsWidgets);

        // Report section cards & headers
        expect(find.byType(AdaptiveSurfaceCard), findsNWidgets(4));
        expect(find.byType(AdaptiveSectionHeader), findsNWidgets(4));
        expect(find.text('Spending by category'), findsOneWidget);
        expect(find.text('Monthly trend'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Monthly trend')).dy,
          lessThan(tester.getTopLeft(find.text('Spending by category')).dy),
        );
        expect(find.text('Income vs expense'), findsOneWidget);
        expect(find.text('Wallet balance history'), findsOneWidget);

        await tester.tap(find.byTooltip('Show line chart'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Show bar chart'), findsOneWidget);

        await tester.tap(find.byTooltip('Show bar chart'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Show line chart'), findsOneWidget);
      },
    );

    testWidgets('Reports tab renders on iOS with Cupertino styling', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildAppWithScreen(
          platform: TargetPlatform.iOS,
          child: const ExpenseReportsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AdaptiveChipRow<ReportDateFilter>), findsOneWidget);
      expect(find.byType(AdaptiveSurfaceCard), findsNWidgets(4));
      expect(find.byType(AdaptiveSectionHeader), findsNWidgets(4));
    });

    testWidgets(
      'Export sheet opens with showAdaptiveFormSheet and AdaptiveListRows',
      (tester) async {
        await tester.pumpWidget(
          buildAppWithScreen(
            platform: TargetPlatform.android,
            child: Builder(
              builder: (context) {
                return Consumer(
                  builder: (context, ref, child) {
                    return ElevatedButton(
                      onPressed: () {
                        ExpenseReportsScreen.showExportSheet(
                          context: context,
                          ref: ref,
                          transactions: testVouchers,
                          dateRange: (
                            DateTime(2026, 1, 1),
                            DateTime(2026, 12, 31),
                          ),
                        );
                      },
                      child: const Text('Open Export'),
                    );
                  },
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Export'));
        await tester.pumpAndSettle();

        // Verify adaptive form sheet title and rows
        expect(find.text('Export Report'), findsOneWidget);
        expect(find.text('Export as CSV'), findsOneWidget);
        expect(find.text('Export as PDF'), findsOneWidget);
        expect(find.text('Export as JSON'), findsOneWidget);
        expect(find.byType(AdaptiveListRow), findsNWidgets(3));
        expect(find.byType(ListTile), findsNothing);
      },
    );
  });

  group('Prompt UI-7 CSV Import Sheet Tests', () {
    const sampleCsv = '''
Date,Amount,Type,Category,Wallet,Narration
2026-10-15,45.50,Expense,Groceries,Main Wallet,Weekly store purchase
2026-10-16,120.00,Income,Salary,Main Wallet,Freelance payment
''';

    testWidgets('CSV import sheet step layout and column mapping flow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildAppWithScreen(
          platform: TargetPlatform.android,
          child: const ExpenseCsvImportSheet(
            csvContent: sampleCsv,
            fileName: 'sample_txns.csv',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Step 1: Column Mapping
      expect(find.text('Import CSV Transactions'), findsOneWidget);
      expect(find.text('Map CSV Headers'), findsOneWidget);
      expect(find.byType(AdaptiveDropdownField<int>), findsNWidgets(6));

      // Advance to Step 2: Preview
      final previewText = find.text('Preview Transactions');
      expect(previewText, findsOneWidget);
      await tester.tap(previewText);
      await tester.pumpAndSettle();

      // Step 2: Preview with AdaptiveListRows
      expect(find.text('Total Rows'), findsOneWidget);
      expect(find.text('Valid'), findsOneWidget);
      expect(find.byType(AdaptiveListRow), findsWidgets);
      expect(find.text('Back'), findsOneWidget);
    });
  });
}
