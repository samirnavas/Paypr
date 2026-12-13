import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/local/database.dart';
import '../../data/local/drift_budget_repository.dart';
import '../../data/local/drift_expense_repository.dart';
import '../../data/local/notification_preferences_store.dart';
import '../../data/models/company_model.dart';
import '../../data/models/notification_settings.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/voucher_model.dart';
import '../utils/currency_formatter.dart';
import 'notification_transport.dart';

/// Centralized, offline-first notification planner and scheduler backed by
/// Drift [AppDatabase] and [NotificationTransport].
class NotificationService {
  static const backgroundScopeKey = 'paypr_notification_scope_v1';
  static final NotificationService instance = NotificationService(
    transport: FlutterLocalNotificationTransport(),
  );

  NotificationService({required NotificationTransport transport})
      : _transport = transport;

  final NotificationTransport _transport;
  final StreamController<NotificationResponseEvent> _responses =
      StreamController<NotificationResponseEvent>.broadcast();

  bool _initialized = false;
  Future<void> _reconcileQueue = Future<void>.value();

  Stream<NotificationResponseEvent> get responses => _responses.stream;
  NotificationTransport get transport => _transport;

  Future<bool> initialize() async {
    if (_initialized) return true;
    final ok = await _transport.initialize(
      onResponse: (event) {
        if (!_responses.isClosed) {
          _responses.add(event);
        }
      },
    );
    _initialized = ok;
    return ok;
  }

  Future<NotificationResponseEvent?> getLaunchEvent() =>
      _transport.getLaunchEvent();

  Future<bool> requestPermission() async {
    await initialize();
    return _transport.requestPermission();
  }

  Future<bool> areNotificationsEnabled() async {
    await initialize();
    return _transport.areNotificationsEnabled();
  }

  Future<void> refreshTimezone() => _transport.refreshTimezone();

  /// Deterministic positive 31-bit notification ID scoped to workspace + kind + entity.
  static int notificationId(
    String workspaceId,
    String kind, [
    String entity = '',
  ]) {
    const fnvOffset = 0x811c9dc5;
    const fnvPrime = 0x01000193;
    var hash = fnvOffset;
    final input = '$workspaceId|$kind|$entity';
    for (final codeUnit in input.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * fnvPrime) & 0xFFFFFFFF;
    }
    final positive = hash & 0x7FFFFFFF;
    return positive == 0 ? 1 : positive;
  }

  static Future<void> saveBackgroundScope({
    required String userId,
    required String workspaceId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        backgroundScopeKey,
        jsonEncode({'userId': userId, 'workspaceId': workspaceId}),
      );
    } catch (e) {
      debugPrint('Failed to save notification background scope: $e');
    }
  }

  static Future<({String userId, String workspaceId})?>
      loadBackgroundScope() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(backgroundScopeKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final userId = decoded['userId'] as String?;
      final workspaceId = decoded['workspaceId'] as String?;
      if (userId == null || workspaceId == null) return null;
      return (userId: userId, workspaceId: workspaceId);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearBackgroundScope() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(backgroundScopeKey);
    } catch (_) {}
  }

  /// Cancels all scheduled notifications for [workspaceId] and removes its
  /// persisted notification metadata.
  Future<void> cancelWorkspace(AppDatabase db, String workspaceId) async {
    final store = NotificationPreferencesStore(db);
    final ids = await store.loadScheduledIds(workspaceId);
    for (final id in ids) {
      await _transport.cancel(id);
    }
    await store.clearWorkspaceNotificationData(workspaceId);
  }

  /// Cancels all notifications across all workspaces (used on sign-out).
  Future<void> cancelAll() async {
    await _transport.cancelAll();
    await clearBackgroundScope();
  }

  /// Reconciles all scheduled and event-driven notifications for [company].
  ///
  /// Serialized internally so rapid repository mutations never race.
  Future<void> reconcileWorkspace({
    required AppDatabase db,
    required String userId,
    required Company company,
    DateTime? now,
    bool allowBackgroundDelivery = false,
    bool evaluateBudgetAlerts = false,
    bool checkPermissions = true,
  }) {
    final task = _reconcileQueue.then(
      (_) => _reconcileWorkspaceInternal(
        db: db,
        userId: userId,
        company: company,
        now: now ?? DateTime.now(),
        allowBackgroundDelivery: allowBackgroundDelivery,
        evaluateBudgetAlerts: evaluateBudgetAlerts,
        checkPermissions: checkPermissions,
      ),
    );
    _reconcileQueue = task.catchError((_) {});
    return task;
  }

  Future<void> _reconcileWorkspaceInternal({
    required AppDatabase db,
    required String userId,
    required Company company,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required bool evaluateBudgetAlerts,
    required bool checkPermissions,
  }) async {
    await initialize();
    await _transport.refreshTimezone();

    final store = NotificationPreferencesStore(db);
    final settings = await store.loadSettings(company.id);
    final previousIds = await store.loadScheduledIds(company.id);

    if (!settings.hasAnyActiveReminder) {
      await _cancelRemovedIds(previousIds, const {});
      await store.saveScheduledIds(company.id, const {});
      return;
    }

    if (checkPermissions) {
      final permitted = await _transport.areNotificationsEnabled();
      if (!permitted) {
        await _cancelRemovedIds(previousIds, const {});
        await store.saveScheduledIds(company.id, const {});
        return;
      }
    }

    final nextIds = <int>{};
    final isExpense = company.mode == CompanyMode.expenseTracker;

    if (isExpense && settings.dailyReminderEnabled) {
      await _planDailyExpenseReminder(
        db: db,
        store: store,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        nextIds: nextIds,
      );
    }

    if (settings.weeklySummaryEnabled) {
      await _planWeeklySummary(
        db: db,
        store: store,
        userId: userId,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        nextIds: nextIds,
      );
    }

    if (settings.monthlySummaryEnabled) {
      await _planMonthlySummary(
        db: db,
        store: store,
        userId: userId,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        nextIds: nextIds,
      );
    }

    if (isExpense &&
        settings.budgetAlertsEnabled &&
        company.isModuleEnabled(AppModule.budgets) &&
        (evaluateBudgetAlerts || allowBackgroundDelivery)) {
      await _evaluateBudgetAlerts(
        db: db,
        store: store,
        userId: userId,
        company: company,
        settings: settings,
        now: now,
      );
    }

    if (isExpense &&
        settings.recurringRemindersEnabled &&
        company.isModuleEnabled(AppModule.recurring)) {
      await _planRecurringReminders(
        db: db,
        store: store,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        nextIds: nextIds,
      );
    }

    if (!isExpense && settings.ledgerDueRemindersEnabled) {
      await _planLedgerDueReminders(
        db: db,
        store: store,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        nextIds: nextIds,
      );
    }

    await _cancelRemovedIds(previousIds, nextIds);
    await store.saveScheduledIds(company.id, nextIds);
  }

  Future<void> _cancelRemovedIds(
    Set<int> previousIds,
    Set<int> nextIds,
  ) async {
    for (final id in previousIds) {
      if (!nextIds.contains(id)) {
        await _transport.cancel(id);
      }
    }
  }

  Future<bool> _hasExpenseRecordedOnDay(
    AppDatabase db,
    String workspaceId,
    DateTime day,
  ) async {
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day, 23, 59, 59, 999);
    final row = await (db.select(db.expenseTransactions)
          ..where(
            (t) =>
                t.profileId.equals(workspaceId) &
                t.isDeleted.equals(false) &
                t.transactionType.equals('expense') &
                t.transactionDate.isBiggerOrEqualValue(start) &
                t.transactionDate.isSmallerOrEqualValue(end),
          )
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  Future<void> _planDailyExpenseReminder({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required Set<int> nextIds,
  }) async {
    final hasExpenseToday = await _hasExpenseRecordedOnDay(db, company.id, now);
    final todayTarget = DateTime(
      now.year,
      now.month,
      now.day,
      settings.dailyReminderHour,
      settings.dailyReminderMinute,
    );
    final todayKey = 'daily:${DateFormat('yyyy-MM-dd').format(now)}';
    final payload = NotificationPayload(
      workspaceId: company.id,
      type: PayprNotificationType.dailyReminder,
      route: PayprNotificationRoute.quickAdd,
    ).encode();

    const actions = [
      NotificationActionSpec(id: 'add_expense', title: 'Add Expense'),
    ];

    if (!hasExpenseToday &&
        allowBackgroundDelivery &&
        !now.isBefore(todayTarget) &&
        !(await store.hasDelivered(company.id, todayKey))) {
      final immediateId = notificationId(company.id, 'daily_now', todayKey);
      await _transport.show(
        id: immediateId,
        title: 'Log today\'s expenses in ${company.name}',
        body: 'No expenses recorded today. Tap to add one in seconds.',
        channel: NotificationChannelSpec.reminders,
        payload: payload,
        actions: actions,
      );
      await store.markDelivered(company.id, todayKey, now);
    }

    final scheduleAt = (!hasExpenseToday && now.isBefore(todayTarget))
        ? todayTarget
        : DateTime(
            now.year,
            now.month,
            now.day + 1,
            settings.dailyReminderHour,
            settings.dailyReminderMinute,
          );
    final scheduledId = notificationId(company.id, 'daily_next');
    await _transport.schedule(
      id: scheduledId,
      title: 'Log today\'s expenses in ${company.name}',
      body: 'No expenses recorded today. Tap to add one in seconds.',
      scheduledAt: scheduleAt,
      channel: NotificationChannelSpec.reminders,
      payload: payload,
      actions: actions,
    );
    nextIds.add(scheduledId);
  }

  DateTime _nextWeeklyOccurrence(NotificationSettings settings, DateTime now) {
    var candidate = DateTime(
      now.year,
      now.month,
      now.day,
      settings.weeklySummaryHour,
      settings.weeklySummaryMinute,
    );
    final deltaDays = (settings.weeklySummaryWeekday - candidate.weekday) % 7;
    candidate = candidate.add(Duration(days: deltaDays));
    if (!candidate.isAfter(now)) {
      candidate = candidate.add(const Duration(days: 7));
    }
    return candidate;
  }

  DateTime _nextMonthlyOccurrence(NotificationSettings settings, DateTime now) {
    var candidate = DateTime(
      now.year,
      now.month,
      settings.monthlySummaryDay,
      settings.monthlySummaryHour,
      settings.monthlySummaryMinute,
    );
    if (!candidate.isAfter(now)) {
      candidate = DateTime(
        now.year,
        now.month + 1,
        settings.monthlySummaryDay,
        settings.monthlySummaryHour,
        settings.monthlySummaryMinute,
      );
    }
    return candidate;
  }

  Future<void> _planWeeklySummary({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required Set<int> nextIds,
  }) async {
    final payload = NotificationPayload(
      workspaceId: company.id,
      type: PayprNotificationType.weeklySummary,
      route: PayprNotificationRoute.reports,
    ).encode();

    final scheduledId = notificationId(company.id, 'weekly_summary');
    final todayTarget = DateTime(
      now.year,
      now.month,
      now.day,
      settings.weeklySummaryHour,
      settings.weeklySummaryMinute,
    );
    final weekStart = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: now.weekday - 1));
    final weekKey = 'weekly:${DateFormat('yyyy-MM-dd').format(weekStart)}';

    if (allowBackgroundDelivery &&
        now.weekday == settings.weeklySummaryWeekday &&
        !now.isBefore(todayTarget) &&
        !(await store.hasDelivered(company.id, weekKey))) {
      final summary = await _buildPeriodSummaryMessage(
        db: db,
        userId: userId,
        company: company,
        settings: settings,
        currentStart: now.subtract(const Duration(days: 6)),
        currentEnd: now,
        previousStart: now.subtract(const Duration(days: 13)),
        previousEnd: now.subtract(const Duration(days: 7)),
        periodLabel: 'Weekly summary',
      );
      await _transport.show(
        id: notificationId(company.id, 'weekly_now', weekKey),
        title: summary.title,
        body: summary.body,
        channel: NotificationChannelSpec.summaries,
        payload: payload,
      );
      await store.markDelivered(company.id, weekKey, now);
    }

    // Generic fallback reminder scheduled ahead for OS background limits.
    final nextAt = _nextWeeklyOccurrence(settings, now);
    await _transport.schedule(
      id: scheduledId,
      title: '${company.name}: Weekly summary ready',
      body: settings.hideSensitiveAmounts
          ? 'Tap to review your weekly financial summary.'
          : 'Open Paypr to view this week\'s spending, top categories, and trends.',
      scheduledAt: nextAt,
      channel: NotificationChannelSpec.summaries,
      payload: payload,
    );
    nextIds.add(scheduledId);
  }

  Future<void> _planMonthlySummary({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required Set<int> nextIds,
  }) async {
    final payload = NotificationPayload(
      workspaceId: company.id,
      type: PayprNotificationType.monthlySummary,
      route: PayprNotificationRoute.reports,
    ).encode();

    final scheduledId = notificationId(company.id, 'monthly_summary');
    final todayTarget = DateTime(
      now.year,
      now.month,
      now.day,
      settings.monthlySummaryHour,
      settings.monthlySummaryMinute,
    );
    final monthKey = 'monthly:${DateFormat('yyyy-MM').format(now)}';

    if (allowBackgroundDelivery &&
        now.day == settings.monthlySummaryDay &&
        !now.isBefore(todayTarget) &&
        !(await store.hasDelivered(company.id, monthKey))) {
      final currentStart = settings.monthlySummaryDay == 1
          ? DateTime(now.year, now.month - 1, 1)
          : DateTime(now.year, now.month, 1);
      final currentEnd = settings.monthlySummaryDay == 1
          ? DateTime(now.year, now.month, 0, 23, 59, 59, 999)
          : now;
      final previousStart = DateTime(
        currentStart.year,
        currentStart.month - 1,
        1,
      );
      final previousEnd = DateTime(
        currentStart.year,
        currentStart.month,
        0,
        23,
        59,
        59,
        999,
      );
      final summary = await _buildPeriodSummaryMessage(
        db: db,
        userId: userId,
        company: company,
        settings: settings,
        currentStart: currentStart,
        currentEnd: currentEnd,
        previousStart: previousStart,
        previousEnd: previousEnd,
        periodLabel: 'Monthly summary',
      );
      await _transport.show(
        id: notificationId(company.id, 'monthly_now', monthKey),
        title: summary.title,
        body: summary.body,
        channel: NotificationChannelSpec.summaries,
        payload: payload,
      );
      await store.markDelivered(company.id, monthKey, now);
    }

    final nextAt = _nextMonthlyOccurrence(settings, now);
    await _transport.schedule(
      id: scheduledId,
      title: '${company.name}: Monthly summary ready',
      body: settings.hideSensitiveAmounts
          ? 'Tap to review your monthly financial summary.'
          : 'Open Paypr to view your monthly totals, top categories, and comparison.',
      scheduledAt: nextAt,
      channel: NotificationChannelSpec.summaries,
      payload: payload,
    );
    nextIds.add(scheduledId);
  }

  Future<({String title, String body})> _buildPeriodSummaryMessage({
    required AppDatabase db,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime currentStart,
    required DateTime currentEnd,
    required DateTime previousStart,
    required DateTime previousEnd,
    required String periodLabel,
  }) async {
    final start = DateTime(
      currentStart.year,
      currentStart.month,
      currentStart.day,
    );
    final end = DateTime(
      currentEnd.year,
      currentEnd.month,
      currentEnd.day,
      23,
      59,
      59,
      999,
    );
    final prevStart = DateTime(
      previousStart.year,
      previousStart.month,
      previousStart.day,
    );
    final prevEnd = DateTime(
      previousEnd.year,
      previousEnd.month,
      previousEnd.day,
      23,
      59,
      59,
      999,
    );

    if (company.isExpense) {
      final repo = DriftExpenseRepository(
        db: db,
        currentCompanyId: company.id,
        currentUserId: userId,
        currentRole: Role.admin,
        company: company,
      );
      try {
        final currentTxns = await repo.getTransactions(
          startDate: start,
          endDate: end,
          type: VoucherType.expense,
        );
        final prevTxns = await repo.getTransactions(
          startDate: prevStart,
          endDate: prevEnd,
          type: VoucherType.expense,
        );
        final categories = await repo.getCategories();
        final catNames = {for (final c in categories) c.id: c.name};

        var totalCents = 0;
        final byCategory = <String, int>{};
        for (final txn in currentTxns) {
          totalCents += txn.totalAmountInCents;
          final catId = txn.categoryAccountId;
          if (catId != null) {
            byCategory[catId] =
                (byCategory[catId] ?? 0) + txn.totalAmountInCents;
          }
        }
        var prevTotalCents = 0;
        for (final txn in prevTxns) {
          prevTotalCents += txn.totalAmountInCents;
        }

        final topEntry = byCategory.entries.isEmpty
            ? null
            : (byCategory.entries.toList()
                  ..sort((a, b) => b.value.compareTo(a.value)))
                .first;
        final topCategory =
            topEntry != null ? (catNames[topEntry.key] ?? 'Other') : null;

        final comparison = _formatPeriodComparison(totalCents, prevTotalCents);
        if (settings.hideSensitiveAmounts) {
          final topPart =
              topCategory != null ? 'Top category: $topCategory. ' : '';
          return (
            title: '${company.name}: $periodLabel',
            body: '$topPart$comparison',
          );
        }

        final formattedTotal = CurrencyFormatter.formatCompact(
          totalCents,
          currencyCode: company.currencyCode,
        );
        final topPart = topEntry != null
            ? ' Top: $topCategory (${CurrencyFormatter.formatCompact(topEntry.value, currencyCode: company.currencyCode)}).'
            : '';
        return (
          title: '${company.name}: $periodLabel',
          body: 'Spent $formattedTotal ($comparison).$topPart',
        );
      } finally {
        repo.dispose();
      }
    }

    // Ledger mode summary
    final vouchers = await (db.select(db.vouchers)
          ..where(
            (t) =>
                t.companyId.equals(company.id) &
                t.isDeleted.equals(false) &
                t.status.isNotValue('draft') &
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerOrEqualValue(end),
          ))
        .get();
    var salesCents = 0;
    var purchaseCents = 0;
    for (final v in vouchers) {
      if (v.type == VoucherType.sales.name) {
        salesCents += v.totalAmountInCents;
      } else if (v.type == VoucherType.purchase.name) {
        purchaseCents += v.totalAmountInCents;
      }
    }
    if (settings.hideSensitiveAmounts) {
      return (
        title: '${company.name}: $periodLabel',
        body: '${vouchers.length} posted vouchers this period. Tap to review.',
      );
    }
    final salesStr = CurrencyFormatter.formatCompact(
      salesCents,
      currencyCode: company.currencyCode,
    );
    final purchaseStr = CurrencyFormatter.formatCompact(
      purchaseCents,
      currencyCode: company.currencyCode,
    );
    return (
      title: '${company.name}: $periodLabel',
      body: 'Sales $salesStr · Purchases $purchaseStr.',
    );
  }

  String _formatPeriodComparison(int currentCents, int prevCents) {
    if (prevCents <= 0) {
      return currentCents > 0 ? 'New spending this period' : 'No spending';
    }
    final diffPercent = ((currentCents - prevCents) / prevCents) * 100.0;
    final absPercent = diffPercent.abs().round();
    if (absPercent == 0) return 'Same as previous period';
    return diffPercent > 0
        ? 'Up $absPercent% vs previous period'
        : 'Down $absPercent% vs previous period';
  }

  Future<void> _evaluateBudgetAlerts({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
  }) async {
    final budgetRepo = DriftBudgetRepository(
      db: db,
      currentCompanyId: company.id,
      currentUserId: userId,
      currentRole: Role.admin,
      company: company,
    );
    try {
      final budgets = await budgetRepo.getBudgets(includeInactive: false);
      for (final budget in budgets) {
        final progress = await budgetRepo.calculateProgress(
          budget,
          asOfDate: now,
        );
        final periodKey = DateFormat('yyyy-MM-dd').format(progress.periodStartDate);
        final warningThreshold = settings.budgetWarningThresholdPercent;

        if (progress.percentUsed >= 100.0) {
          final dedupeKey = 'budget:${budget.id}:$periodKey:100';
          if (await store.hasDelivered(company.id, dedupeKey)) continue;
          final payload = NotificationPayload(
            workspaceId: company.id,
            type: PayprNotificationType.budgetAlert,
            route: PayprNotificationRoute.budgets,
            entityId: budget.id,
          ).encode();
          final body = settings.hideSensitiveAmounts
              ? '${progress.categoryName} has exceeded 100% of its budget.'
              : '${progress.categoryName}: ${CurrencyFormatter.formatCompact(progress.spentInCents, currencyCode: company.currencyCode)} spent of ${CurrencyFormatter.formatCompact(progress.effectiveAllocatedInCents, currencyCode: company.currencyCode)} (${progress.percentUsed.round()}%).';
          await _transport.show(
            id: notificationId(company.id, 'budget_exceeded', budget.id),
            title: 'Budget exceeded: ${progress.categoryName}',
            body: body,
            channel: NotificationChannelSpec.alerts,
            payload: payload,
          );
          await store.markDelivered(company.id, dedupeKey, now);
        } else if (progress.percentUsed >= warningThreshold) {
          final dedupeKey = 'budget:${budget.id}:$periodKey:$warningThreshold';
          if (await store.hasDelivered(company.id, dedupeKey)) continue;
          final payload = NotificationPayload(
            workspaceId: company.id,
            type: PayprNotificationType.budgetAlert,
            route: PayprNotificationRoute.budgets,
            entityId: budget.id,
          ).encode();
          final body = settings.hideSensitiveAmounts
              ? '${progress.categoryName} reached ${progress.percentUsed.round()}% of its budget.'
              : '${progress.categoryName} is at ${progress.percentUsed.round()}% (${CurrencyFormatter.formatCompact(progress.remainingInCents, currencyCode: company.currencyCode)} left).';
          await _transport.show(
            id: notificationId(company.id, 'budget_warning', budget.id),
            title: 'Budget alert: ${progress.categoryName}',
            body: body,
            channel: NotificationChannelSpec.alerts,
            payload: payload,
          );
          await store.markDelivered(company.id, dedupeKey, now);
        } else {
          // Spending dropped below threshold (e.g. transaction deleted/edited).
          await store.clearDeliveredPrefix(
            company.id,
            'budget:${budget.id}:$periodKey:',
          );
        }
      }
    } finally {
      budgetRepo.dispose();
    }
  }

  Future<void> _planRecurringReminders({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required Set<int> nextIds,
  }) async {
    final rules = await (db.select(db.expenseRecurringRules)
          ..where(
            (t) =>
                t.profileId.equals(company.id) &
                t.isActive.equals(true) &
                t.isDeleted.equals(false),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.nextRunDate)])
          ..limit(8))
        .get();

    for (final rule in rules) {
      if (rule.endDate != null && rule.nextRunDate.isAfter(rule.endDate!)) {
        continue;
      }
      final runDay = DateTime(
        rule.nextRunDate.year,
        rule.nextRunDate.month,
        rule.nextRunDate.day,
        settings.recurringReminderHour,
        settings.recurringReminderMinute,
      );
      final dueKey =
          'recurring:${rule.id}:${DateFormat('yyyy-MM-dd').format(runDay)}';
      final payload = NotificationPayload(
        workspaceId: company.id,
        type: PayprNotificationType.recurringReminder,
        route: PayprNotificationRoute.recurring,
        entityId: rule.id,
      ).encode();

      final template = _decodeRecurringTemplate(rule.templateJson);
      final amountText = settings.hideSensitiveAmounts || template.amountInCents <= 0
          ? ''
          : ' (${CurrencyFormatter.formatCompact(template.amountInCents, currencyCode: company.currencyCode)})';
      final title = 'Recurring due: ${template.title}$amountText';
      final body = 'Scheduled in ${company.name}. Tap to review.';

      if (allowBackgroundDelivery &&
          !now.isBefore(runDay) &&
          !(await store.hasDelivered(company.id, dueKey))) {
        await _transport.show(
          id: notificationId(company.id, 'recurring_now', dueKey),
          title: title,
          body: body,
          channel: NotificationChannelSpec.reminders,
          payload: payload,
        );
        await store.markDelivered(company.id, dueKey, now);
      } else if (runDay.isAfter(now)) {
        final scheduledId = notificationId(company.id, 'recurring', rule.id);
        await _transport.schedule(
          id: scheduledId,
          title: title,
          body: body,
          scheduledAt: runDay,
          channel: NotificationChannelSpec.reminders,
          payload: payload,
        );
        nextIds.add(scheduledId);
      }
    }
  }

  Future<void> _planLedgerDueReminders({
    required AppDatabase db,
    required NotificationPreferencesStore store,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required Set<int> nextIds,
  }) async {
    final vouchers = await (db.select(db.vouchers)
          ..where(
            (t) =>
                t.companyId.equals(company.id) &
                t.isDeleted.equals(false) &
                t.status.isNotValue('draft') &
                t.dueDate.isNotNull() &
                (t.type.equals(VoucherType.sales.name) |
                    t.type.equals(VoucherType.purchase.name)),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.dueDate)])
          ..limit(24))
        .get();
    if (vouchers.isEmpty) return;

    final allocations = await (db.select(db.voucherAllocations)
          ..where(
            (t) =>
                t.companyId.equals(company.id) & t.isDeleted.equals(false),
          ))
        .get();
    final paidByTarget = <String, int>{};
    for (final alloc in allocations) {
      paidByTarget[alloc.targetVoucherId] =
          (paidByTarget[alloc.targetVoucherId] ?? 0) + alloc.amountInCents;
    }

    final parties = await (db.select(db.parties)
          ..where(
            (t) => t.companyId.equals(company.id) & t.isDeleted.equals(false),
          ))
        .get();
    final partyNames = {for (final p in parties) p.id: p.name};

    var scheduledCount = 0;
    for (final voucher in vouchers) {
      if (scheduledCount >= 12) break;
      final dueDate = voucher.dueDate;
      if (dueDate == null) continue;
      final remainingCents =
          voucher.totalAmountInCents - (paidByTarget[voucher.id] ?? 0);
      if (remainingCents <= 0) continue;

      final isReceivable = voucher.type == VoucherType.sales.name;
      final partyName = partyNames[voucher.partyId] ??
          (isReceivable ? 'Customer' : 'Supplier');
      final dueAt = DateTime(
        dueDate.year,
        dueDate.month,
        dueDate.day,
        settings.ledgerDueReminderHour,
        settings.ledgerDueReminderMinute,
      );
      final dueKey =
          'ledger_due:${voucher.id}:${DateFormat('yyyy-MM-dd').format(dueAt)}';
      final payload = NotificationPayload(
        workspaceId: company.id,
        type: PayprNotificationType.ledgerDueReminder,
        route: isReceivable
            ? PayprNotificationRoute.receivables
            : PayprNotificationRoute.payables,
        entityId: voucher.id,
      ).encode();

      final amountText = settings.hideSensitiveAmounts
          ? ''
          : ' · ${CurrencyFormatter.formatCompact(remainingCents, currencyCode: company.currencyCode)}';
      final title = isReceivable
          ? 'Receivable due: $partyName'
          : 'Payable due: $partyName';
      final body =
          '${voucher.voucherNumber}$amountText in ${company.name}. Tap to review.';

      if (allowBackgroundDelivery &&
          !now.isBefore(dueAt) &&
          !(await store.hasDelivered(company.id, dueKey))) {
        await _transport.show(
          id: notificationId(company.id, 'ledger_due_now', dueKey),
          title: title,
          body: body,
          channel: NotificationChannelSpec.reminders,
          payload: payload,
        );
        await store.markDelivered(company.id, dueKey, now);
      } else if (dueAt.isAfter(now)) {
        final scheduledId = notificationId(company.id, 'ledger_due', voucher.id);
        await _transport.schedule(
          id: scheduledId,
          title: title,
          body: body,
          scheduledAt: dueAt,
          channel: NotificationChannelSpec.reminders,
          payload: payload,
        );
        nextIds.add(scheduledId);
        scheduledCount++;
      }
    }
  }

  ({String title, int amountInCents}) _decodeRecurringTemplate(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final title = (decoded['title'] ??
                decoded['description'] ??
                decoded['note'] ??
                decoded['payee']) as String?;
        final amount = (decoded['amountInCents'] as num?)?.toInt() ?? 0;
        return (
          title: (title != null && title.trim().isNotEmpty)
              ? title.trim()
              : 'Recurring transaction',
          amountInCents: amount,
        );
      }
    } catch (_) {}
    return (title: 'Recurring transaction', amountInCents: 0);
  }
}
