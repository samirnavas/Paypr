import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import '../../data/local/drift_expense_repository.dart'
    show ExpenseMonthSummary;
import '../../data/local/drift_expense_repository.dart'
    show DriftExpenseRepository;
import '../../data/local/drift_budget_repository.dart';
import '../../data/models/account_model.dart';
import '../../data/models/budget_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/voucher_model.dart';
import '../utils/currency_formatter.dart';

/// Production service managing Home Screen Widgets synchronization for Android & iOS.
class WidgetSyncService {
  static const String appGroupId = 'group.com.paypr.app';
  static const String androidWidgetProvider = 'PayprWidgetProvider';
  static const String androidWidgetQualified =
      'com.paypr.app.PayprWidgetProvider';
  static const String androidGlanceQualified =
      'com.paypr.app.PayprGlanceReceiver';
  static const String iOSWidgetName = 'PayprWidget';
  static const activeWorkspaceKey = 'widget_active_workspace';

  static StreamSubscription<Uri?>? _widgetClickSubscription;
  static Future<void> _pendingSync = Future<void>.value();

  /// Initializes App Group and handles deep linking if the app was launched from a widget.
  static Future<void> initialize({Function(Uri uri)? onWidgetClick}) async {
    try {
      await HomeWidget.setAppGroupId(appGroupId);

      // Check if launched directly from a home widget click
      final Uri? initialUri =
          await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (initialUri != null && onWidgetClick != null) {
        onWidgetClick(initialUri);
      }

      // Listen for runtime clicks when app is in background/foreground
      if (onWidgetClick != null) {
        await _widgetClickSubscription?.cancel();
        _widgetClickSubscription = HomeWidget.widgetClicked.listen((Uri? uri) {
          if (uri != null) {
            onWidgetClick(uri);
          }
        });
      }
    } catch (e) {
      debugPrint('WidgetSyncService.initialize error: $e');
    }
  }

  /// Synchronizes the latest company metrics to native SharedPreferences (Android)
  /// and UserDefaults via App Groups (iOS), then triggers a native widget reload.
  /// In expense mode, publishes today's spend, budget progress, top categories,
  /// as well as this month's spend and income; in ledger mode,
  /// publishes receivables and payables.
  static Future<bool> syncWidgetData({
    required Company company,
    int? totalReceivableCents,
    int? totalPayableCents,
    int? monthSpendCents,
    int? monthIncomeCents,
    int? todaySpendCents,
    int? tomorrowSpendCents,
    int? budgetCents,
    int? budgetSpentCents,
    DateTime? budgetEnd,
    BudgetPeriodType budgetPeriod = BudgetPeriodType.monthly,
    List<({String name, double percent})>? topCategories,
    DateTime? asOf,
  }) async {
    final previous = _pendingSync;
    final completion = Completer<void>();
    _pendingSync = completion.future;
    await previous;
    try {
      if (Platform.isAndroid) {
        final activeWorkspace = await HomeWidget.getWidgetData<String>(
          activeWorkspaceKey,
        );
        if (activeWorkspace != null && activeWorkspace != company.id) {
          return false;
        }
      }
      final currencySym = company.currencyCode == 'INR'
          ? '₹'
          : company.currencyCode;
      final isExpense = company.mode == CompanyMode.expenseTracker;

      // In expense mode: cash_in = income, cash_out = spend
      // In ledger mode: cash_in = receivables, cash_out = payables
      final int effectiveInCents = isExpense
          ? (monthIncomeCents ?? totalReceivableCents ?? 0)
          : (totalReceivableCents ?? 0);
      final int effectiveOutCents = isExpense
          ? (monthSpendCents ?? totalPayableCents ?? 0)
          : (totalPayableCents ?? 0);

      final cashInLabel = isExpense ? "This Month's Income" : "You'll Get";
      final cashOutLabel = isExpense ? "This Month's Spend" : "You'll Give";

      // Formatted with symbol (e.g., "₹ 2,000" or "₹ 2000")
      final cashInFormatted = CurrencyFormatter.format(
        effectiveInCents,
        includeSymbol: true,
        showDecimalsAlways: false,
      );
      final cashOutFormatted = CurrencyFormatter.format(
        effectiveOutCents,
        includeSymbol: true,
        showDecimalsAlways: false,
      );

      // Formatted numbers without symbol (e.g., "2,000")
      final cashInAmountOnly = CurrencyFormatter.format(
        effectiveInCents,
        includeSymbol: false,
        showDecimalsAlways: false,
      ).trim();
      final cashOutAmountOnly = CurrencyFormatter.format(
        effectiveOutCents,
        includeSymbol: false,
        showDecimalsAlways: false,
      ).trim();

      final double cashInRaw = effectiveInCents / 100.0;
      final double cashOutRaw = effectiveOutCents / 100.0;
      final snapshotDate = asOf ?? DateTime.now();
      final String timestamp = snapshotDate.toIso8601String();
      final String deepLinkUri = 'paypr://dashboard?company_id=${company.id}';

      // 1. Save data fields
      await HomeWidget.saveWidgetData<String>('company_name', company.name);
      await HomeWidget.saveWidgetData<String>(
        'mode',
        company.mode.canonicalValue,
      );
      await HomeWidget.saveWidgetData<String>('currency_symbol', currencySym);
      await HomeWidget.saveWidgetData<String>('cash_in_label', cashInLabel);
      await HomeWidget.saveWidgetData<String>('cash_out_label', cashOutLabel);
      await HomeWidget.saveWidgetData<String>(
        'cash_in_amount',
        cashInFormatted,
      );
      await HomeWidget.saveWidgetData<String>(
        'cash_out_amount',
        cashOutFormatted,
      );
      await HomeWidget.saveWidgetData<String>(
        'cash_in_value',
        cashInAmountOnly,
      );
      await HomeWidget.saveWidgetData<String>(
        'cash_out_value',
        cashOutAmountOnly,
      );
      await HomeWidget.saveWidgetData<double>('cash_in_raw', cashInRaw);
      await HomeWidget.saveWidgetData<double>('cash_out_raw', cashOutRaw);

      if (isExpense) {
        final bool showToday = todaySpendCents != null;
        final String spendLabel = showToday ? 'Today' : 'This Month';
        final int displaySpendCents = showToday
            ? todaySpendCents
            : effectiveOutCents;

        final spendFormatted = CurrencyFormatter.format(
          displaySpendCents,
          includeSymbol: true,
          showDecimalsAlways: false,
        );
        final spendAmountOnly = CurrencyFormatter.format(
          displaySpendCents,
          includeSymbol: false,
          showDecimalsAlways: false,
        ).trim();

        await HomeWidget.saveWidgetData<String>('spend_label', spendLabel);
        await HomeWidget.saveWidgetData<int>(
          'widget_snapshot_year',
          snapshotDate.year,
        );
        await HomeWidget.saveWidgetData<int>(
          'widget_snapshot_month',
          snapshotDate.month,
        );
        await HomeWidget.saveWidgetData<int>(
          'widget_snapshot_day',
          snapshotDate.day,
        );
        await HomeWidget.saveWidgetData<String>(
          'widget_tomorrow_spend',
          tomorrowSpendCents == null
              ? null
              : CurrencyFormatter.format(
                  tomorrowSpendCents,
                  currencyCode: company.currencyCode,
                  includeSymbol: true,
                  showDecimalsAlways: false,
                ),
        );
        await HomeWidget.saveWidgetData<String>(
          'widget_budget_end',
          budgetEnd == null
              ? null
              : DateTime(
                  budgetEnd.year,
                  budgetEnd.month,
                  budgetEnd.day + 1,
                ).toUtc().toIso8601String(),
        );
        await HomeWidget.saveWidgetData<String>('today_label', spendLabel);
        await HomeWidget.saveWidgetData<String>(
          'today_spend_amount',
          spendFormatted,
        );
        await HomeWidget.saveWidgetData<String>(
          'today_spend_value',
          spendAmountOnly,
        );
        await HomeWidget.saveWidgetData<double>(
          'today_spend_raw',
          displaySpendCents / 100.0,
        );

        final budgetAmountOnly = budgetCents != null && budgetCents > 0
            ? CurrencyFormatter.format(
                budgetCents,
                includeSymbol: false,
                showDecimalsAlways: false,
              ).trim()
            : null;

        final budgetSpend = budgetSpentCents ?? effectiveOutCents;
        final progressPercent = budgetCents != null && budgetCents > 0
            ? ((budgetSpend / budgetCents) * 100).round()
            : 0;
        final budgetSpendText = CurrencyFormatter.format(
          budgetSpend,
          includeSymbol: false,
          showDecimalsAlways: false,
        ).trim();
        final progressText = budgetAmountOnly == null
            ? 'Month: $cashOutAmountOnly'
            : '${switch (budgetPeriod) {
                BudgetPeriodType.weekly => 'Week',
                BudgetPeriodType.monthly => 'Month',
                BudgetPeriodType.yearly => 'Year',
              }}: $budgetSpendText/$budgetAmountOnly';
        final percentText = budgetAmountOnly == null ? '' : '$progressPercent%';

        await HomeWidget.saveWidgetData<String>(
          'spend_progress_text',
          progressText,
        );
        await HomeWidget.saveWidgetData<String>(
          'spend_percent_text',
          percentText,
        );
        await HomeWidget.saveWidgetData<int>(
          'spend_progress_percent',
          progressPercent.clamp(0, 100),
        );

        if (topCategories != null) {
          for (int i = 0; i < 3; i++) {
            final catIndex = i + 1;
            if (i < topCategories.length) {
              await HomeWidget.saveWidgetData<String>(
                'category_${catIndex}_name',
                topCategories[i].name,
              );
              await HomeWidget.saveWidgetData<double>(
                'category_${catIndex}_percent',
                topCategories[i].percent,
              );
              await HomeWidget.saveWidgetData<int>(
                'category_${catIndex}_percent_int',
                topCategories[i].percent.round(),
              );
            } else {
              await HomeWidget.saveWidgetData<String>(
                'category_${catIndex}_name',
                '',
              );
              await HomeWidget.saveWidgetData<double>(
                'category_${catIndex}_percent',
                0.0,
              );
              await HomeWidget.saveWidgetData<int>(
                'category_${catIndex}_percent_int',
                0,
              );
            }
          }
        }

        await HomeWidget.saveWidgetData<String>(
          'month_spend_amount',
          cashOutFormatted,
        );
        await HomeWidget.saveWidgetData<String>(
          'month_income_amount',
          cashInFormatted,
        );
        await HomeWidget.saveWidgetData<double>('month_spend_raw', cashOutRaw);
        await HomeWidget.saveWidgetData<double>('month_income_raw', cashInRaw);
      }

      await HomeWidget.saveWidgetData<String>('last_sync_timestamp', timestamp);
      await HomeWidget.saveWidgetData<String>('deep_link_uri', deepLinkUri);
      await HomeWidget.saveWidgetData<String>('company_id', company.id);

      // 2. Trigger native widget updates
      if (Platform.isAndroid) {
        // Update XML RemoteViews provider
        await HomeWidget.updateWidget(
          name: androidWidgetProvider,
          qualifiedAndroidName: androidWidgetQualified,
        );
        // Also update Jetpack Glance receiver if registered
        try {
          await HomeWidget.updateWidget(
            qualifiedAndroidName: androidGlanceQualified,
          );
        } catch (_) {
          // Glance widget receiver is optional on Android and may be absent in some builds.
        }
      } else if (Platform.isIOS) {
        await HomeWidget.updateWidget(iOSName: iOSWidgetName);
      }

      return true;
    } catch (e) {
      debugPrint('WidgetSyncService.syncWidgetData error: $e');
      return false;
    } finally {
      completion.complete();
    }
  }
}

Future<bool> refreshExpenseWidgetData({
  required Company company,
  required DriftExpenseRepository expenses,
  required DriftBudgetRepository budgets,
  required DateTime now,
  required Future<bool> Function() canPublish,
}) async {
  final summary = await expenses.getMonthSummary(now);
  final categories = await expenses.getCategories();
  final budget = company.isModuleEnabled(AppModule.budgets)
      ? await budgets.getAllCategoriesBudget(month: now)
      : null;
  final transactions = await expenses.getTransactions(
    startDate: DateTime(now.year, now.month, now.day),
    endDate: DateTime(
      now.year,
      now.month,
      now.day + 2,
    ).subtract(const Duration(milliseconds: 1)),
    type: VoucherType.expense,
  );
  if (!await canPublish()) return false;
  return syncExpenseWidgetData(
    company: company,
    summary: summary,
    categories: categories,
    overallBudget: budget,
    transactions: transactions,
    asOf: now,
  );
}

Future<bool> syncExpenseWidgetData({
  required Company company,
  required ExpenseMonthSummary summary,
  required List<AccountModel> categories,
  required BudgetProgress? overallBudget,
  required List<VoucherModel> transactions,
  DateTime? asOf,
}) async {
  final now = asOf ?? DateTime.now();

  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  int spendOn(DateTime day) => transactions
      .where(
        (t) =>
            t.date.year == day.year &&
            t.date.month == day.month &&
            t.date.day == day.day &&
            t.type == VoucherType.expense,
      )
      .fold(0, (sum, t) => sum + t.totalAmountInCents);

  // 3. Calculate top 3 categories by monthly expense
  final catNameMap = {for (final c in categories) c.id: c.name};
  final sortedCats =
      summary.expenseCategoryTotalsInCents.entries
          .where((e) => e.value > 0)
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));

  final int totalExpenseInCents = summary.totalExpenseInCents;
  final List<({String name, double percent})> topCategories = [];

  if (sortedCats.isNotEmpty && totalExpenseInCents > 0) {
    for (final entry in sortedCats.take(3)) {
      final rawName = catNameMap[entry.key];
      final name = (rawName != null && rawName.trim().isNotEmpty)
          ? rawName
          : 'Other';
      final double pct = (entry.value / totalExpenseInCents) * 100.0;
      topCategories.add((name: name, percent: pct));
    }
  }

  return WidgetSyncService.syncWidgetData(
    company: company,
    monthSpendCents: summary.totalExpenseInCents,
    monthIncomeCents: summary.totalIncomeInCents,
    todaySpendCents: spendOn(now),
    tomorrowSpendCents: spendOn(tomorrow),
    budgetCents: overallBudget?.effectiveAllocatedInCents,
    budgetSpentCents: overallBudget?.spentInCents,
    budgetEnd: overallBudget?.periodEndDate,
    budgetPeriod: overallBudget?.budget.periodType ?? BudgetPeriodType.monthly,
    topCategories: topCategories,
    asOf: now,
  );
}
