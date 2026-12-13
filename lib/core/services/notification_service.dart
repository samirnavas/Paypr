import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../../data/local/database.dart';
import '../../data/local/drift_budget_repository.dart';
import '../../data/local/drift_expense_repository.dart';
import '../../data/local/notification_preferences_store.dart';
import '../../data/models/company_model.dart';
import '../../data/models/notification_settings.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/recurring_rule_model.dart';
import '../../data/models/voucher_model.dart';
import '../../data/services/recurring_service.dart';
import '../utils/currency_formatter.dart';
import 'notification_transport.dart';

typedef _ScheduleOccurrence =
    Future<void> Function({
      required int id,
      required String rule,
      required DateTime at,
      required String title,
      required String body,
      required NotificationChannelSpec channel,
      required String payload,
      Duration window,
      String? repeat,
      int intervalCount,
      DateTime? endDate,
      String? skipDate,
      ({String title, String body})? summary,
      List<NotificationActionSpec> actions,
    });

Future<Company?> loadNotificationCompany(
  AppDatabase db,
  String workspaceId,
) async {
  final profile =
      await (db.select(db.profiles)..where(
            (row) => row.id.equals(workspaceId) & row.isDeleted.equals(false),
          ))
          .getSingleOrNull();
  if (profile == null) return null;
  final mode = CompanyMode.tryParse(profile.profileType);
  if (mode == null) return null;
  final company =
      await (db.select(db.companies)
            ..where(
              (row) =>
                  row.id.equals(workspaceId) |
                  row.profileId.equals(workspaceId),
            )
            ..limit(1))
          .getSingleOrNull();
  return Company(
    id: workspaceId,
    name: company?.name ?? profile.name,
    legalName: company?.legalName ?? profile.name,
    currencyCode: company?.currencyCode ?? profile.currencyCode,
    mode: mode,
    enabledModules: company == null
        ? AppModule.allModules
        : AppModule.parseSet(company.enabledModulesJson),
    createdAt: profile.createdAt,
    updatedAt: profile.updatedAt,
  );
}

/// Centralized, offline-first notification planner and scheduler backed by
/// Drift [AppDatabase] and [NotificationTransport].
class NotificationService {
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

  Future<bool>? _initialization;

  FlutterLocalNotificationTransport? get _local {
    final transport = _transport;
    return transport is FlutterLocalNotificationTransport ? transport : null;
  }

  FlutterLocalNotificationTransport? get _android =>
      _local?.usesAndroidAlarms == true ? _local : null;

  Future<bool> initialize() {
    if (_initialized) return Future.value(true);
    return _initialization ??= _initialize();
  }

  Future<bool> _initialize() async {
    try {
      return _initialized = await _transport.initialize(
        onResponse: _responses.add,
      );
    } finally {
      _initialization = null;
    }
  }

  Future<NotificationDiagnostics> diagnostics({AppDatabase? db}) async {
    await initialize();
    if (_local case final local?) {
      final dates = <int, DateTime>{};
      if (db != null && !local.usesAndroidAlarms) {
        final store = NotificationPreferencesStore(db);
        for (final workspace in await store.configuredWorkspaces()) {
          dates.addAll(await store.loadScheduledDates(workspace));
        }
      }
      return local.diagnostics(calendarSchedules: dates);
    }
    return (
      enabled: await _transport.areNotificationsEnabled(),
      mode: 'Unavailable',
      timezone: DateTime.now().timeZoneName,
      next: null,
      count: 0,
      last: null,
      lastAt: null,
      background: null,
      blockedChannels: const <String>[],
    );
  }

  Future<void> requestExactAlarmAccess() async {
    await initialize();
    await _android?.requestExactAlarmAccess();
  }

  Future<bool> hasExactAlarmAccess() async {
    if (_android == null) return true;
    return await FlutterLocalNotificationTransport.androidAlarms
            .invokeMethod<bool>('hasExactAlarmAccess') ??
        false;
  }

  Future<void> openAndroidNotificationSettings() =>
      FlutterLocalNotificationTransport.androidAlarms.invokeMethod<void>(
        'openSettings',
      );

  Future<void> openAndroidPowerSettings() => FlutterLocalNotificationTransport
      .androidAlarms
      .invokeMethod<void>('openPowerSettings');

  Future<void> testNotification({required bool scheduled}) async {
    if (await areNotificationsEnabled()) {
      await _local?.testNotification(scheduled: scheduled);
    }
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

  Future<void> retainWorkspaces(String userId, Set<String> workspaceIds) =>
      _enqueue(() async {
        if (_android == null) return;
        await FlutterLocalNotificationTransport.androidAlarms
            .invokeMethod<void>('scope', {
              'user': userId,
              'workspaces': workspaceIds.toList(),
            });
      });

  Future<void> cancelWorkspace(AppDatabase db, String workspaceId) => _enqueue(
    () async {
      final store = NotificationPreferencesStore(db);
      if (_android != null) {
        await FlutterLocalNotificationTransport.androidAlarms
            .invokeMethod<void>('cancelWorkspace', {'workspace': workspaceId});
      }
      await _cancelRemovedIds(
        await store.loadScheduledIds(workspaceId),
        const {},
      );
      await store.clearWorkspaceNotificationData(workspaceId);
    },
  );

  Future<void> cancelAll() => _enqueue(_transport.cancelAll);

  Future<void> _enqueue(Future<void> Function() operation) {
    final task = _reconcileQueue.then((_) => operation());
    _reconcileQueue = task.catchError((Object error, StackTrace stack) {
      debugPrint('Notification operation failed: ${error.runtimeType}');
    });
    return task;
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
    return _enqueue(
      () => _reconcileWorkspaceInternal(
        db: db,
        userId: userId,
        company: company,
        now: now ?? DateTime.now(),
        allowBackgroundDelivery: allowBackgroundDelivery,
        evaluateBudgetAlerts: evaluateBudgetAlerts,
        checkPermissions: checkPermissions,
      ),
    );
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
    if (!await initialize()) return;
    await _transport.refreshTimezone();

    final store = NotificationPreferencesStore(db);
    final settings = await store.loadSettings(company.id);
    final previousIds = await store.loadScheduledIds(company.id);
    final previousDates = await store.loadScheduledDates(company.id);
    final android = _android;
    final androidPlans = <Map<String, Object?>>[];

    if (!settings.hasAnyActiveReminder) {
      await android?.replaceAndroidWorkspace(userId, company.id, androidPlans);
      await _cancelRemovedIds(previousIds, const {});
      await store.saveScheduledIds(company.id, const {});
      return;
    }

    if (checkPermissions) {
      final permitted = await _transport.areNotificationsEnabled();
      if (!permitted) {
        await android?.replaceAndroidWorkspace(
          userId,
          company.id,
          androidPlans,
        );
        await _cancelRemovedIds(previousIds, const {});
        await store.saveScheduledIds(company.id, const {});
        return;
      }
    }

    final nextIds = <int>{};
    final nextDates = <int, DateTime>{};
    final pending = _android == null ? await _transport.pendingIds() : null;

    Future<void> schedule({
      required int id,
      required String rule,
      required DateTime at,
      required String title,
      required String body,
      required NotificationChannelSpec channel,
      required String payload,
      Duration window = const Duration(days: 1),
      String? repeat,
      int intervalCount = 1,
      DateTime? endDate,
      String? skipDate,
      ({String title, String body})? summary,
      List<NotificationActionSpec> actions = const [],
    }) async {
      if (android != null) {
        androidPlans.add(
          android.androidOccurrence(
            id: id,
            title: title,
            body: body,
            scheduledAt: at,
            channel: channel,
            workspace: company.id,
            user: userId,
            rule: rule,
            privacy: settings.hideSensitiveAmounts.toString(),
            window: window,
            repeat: repeat,
            intervalCount: intervalCount,
            endDate: endDate,
            skipDate: skipDate,
            payload: payload,
            quickAdd: actions.isNotEmpty,
            summary: summary,
            calculatedAt: now,
          ),
        );
      } else {
        final previous = previousDates[id];
        if (previous != null &&
            !previous.isAfter(now) &&
            pending?.contains(id) == true &&
            repeat != 'daily' &&
            previous.hour == at.hour &&
            previous.minute == at.minute &&
            (repeat != 'weekly' || previous.weekday == at.weekday) &&
            (repeat != 'month_end' ||
                previous.day ==
                    DateTime(previous.year, previous.month + 1, 0).day)) {
          nextIds.add(id);
          nextDates[id] = previous;
          return;
        }
        if (!at.isAfter(now)) {
          if (previous != at) {
            await _transport.show(
              id: id,
              title: summary?.title ?? title,
              body: summary?.body ?? body,
              channel: channel,
              payload: payload,
              actions: actions,
            );
          }
        } else {
          await _transport.schedule(
            id: id,
            title: summary?.title ?? title,
            body: summary?.body ?? body,
            scheduledAt: at,
            channel: channel,
            payload: payload,
            actions: actions,
          );
        }
      }
      nextIds.add(id);
      nextDates[id] = at;
    }

    final isExpense = company.mode == CompanyMode.expenseTracker;

    if (isExpense && settings.dailyReminderEnabled) {
      await _planDailyExpenseReminder(
        db: db,
        store: store,
        previousDates: previousDates,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        schedule: schedule,
      );
    }

    if (settings.weeklySummaryEnabled) {
      await _planWeeklySummary(
        db: db,
        previousDates: previousDates,
        userId: userId,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        schedule: schedule,
      );
    }

    if (settings.monthlySummaryEnabled) {
      await _planMonthlySummary(
        db: db,
        previousDates: previousDates,
        userId: userId,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        schedule: schedule,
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
        previousDates: previousDates,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        schedule: schedule,
      );
    }

    if (!isExpense && settings.ledgerDueRemindersEnabled) {
      await _planLedgerDueReminders(
        db: db,
        previousDates: previousDates,
        company: company,
        settings: settings,
        now: now,
        allowBackgroundDelivery: allowBackgroundDelivery,
        schedule: schedule,
      );
    }

    if (android != null) {
      await android.replaceAndroidWorkspace(
        userId,
        company.id,
        androidPlans,
        budgetAlerts:
            isExpense &&
            settings.budgetAlertsEnabled &&
            company.isModuleEnabled(AppModule.budgets),
        hideSensitiveAmounts: settings.hideSensitiveAmounts,
      );
    } else {
      await _cancelRemovedIds(previousIds, nextIds);
    }
    await store.saveScheduledDates(company.id, nextDates);
  }

  Future<void> _cancelRemovedIds(Set<int> previousIds, Set<int> nextIds) async {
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
    final row =
        await (db.select(db.expenseTransactions)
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
    required Map<int, DateTime> previousDates,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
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

    final scheduledId = notificationId(company.id, 'daily_next');
    if (!hasExpenseToday &&
        _android == null &&
        (previousDates[scheduledId] == null ||
            previousDates[scheduledId]!.isBefore(todayTarget)) &&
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
    await schedule(
      id: scheduledId,
      title: 'Log today\'s expenses in ${company.name}',
      body: 'No expenses recorded today. Tap to add one in seconds.',
      at: scheduleAt,
      rule:
          'daily:${settings.dailyReminderHour}:${settings.dailyReminderMinute}',
      repeat: 'daily',
      skipDate: hasExpenseToday ? DateFormat('yyyy-MM-dd').format(now) : null,
      channel: NotificationChannelSpec.reminders,
      payload: payload,
      actions: actions,
    );
  }

  Future<void> _planWeeklySummary({
    required AppDatabase db,
    required Map<int, DateTime> previousDates,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
  }) => _planSummary(
    db: db,
    previousDates: previousDates,
    userId: userId,
    company: company,
    settings: settings,
    now: now,
    allowBackgroundDelivery: allowBackgroundDelivery,
    schedule: schedule,
    weekly: true,
  );

  Future<void> _planMonthlySummary({
    required AppDatabase db,
    required Map<int, DateTime> previousDates,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
  }) => _planSummary(
    db: db,
    previousDates: previousDates,
    userId: userId,
    company: company,
    settings: settings,
    now: now,
    allowBackgroundDelivery: allowBackgroundDelivery,
    schedule: schedule,
    weekly: false,
  );

  static String _summaryRule(NotificationSettings settings, bool weekly) =>
      weekly
      ? 'weekly:${settings.weeklySummaryWeekday}:${settings.weeklySummaryHour}:${settings.weeklySummaryMinute}'
      : 'month_end:${settings.monthlySummaryHour}:${settings.monthlySummaryMinute}';

  Future<void> _planSummary({
    required AppDatabase db,
    required Map<int, DateTime> previousDates,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
    required bool weekly,
  }) async {
    final kind = weekly ? 'weekly' : 'monthly';
    final label = weekly ? 'Weekly summary' : 'Monthly summary';
    final id = notificationId(company.id, '${kind}_summary');
    final weekdayOffset = (settings.weeklySummaryWeekday - now.weekday) % 7;
    DateTime occurrence(int offset) => weekly
        ? DateTime(
            now.year,
            now.month,
            now.day + weekdayOffset + offset * 7,
            settings.weeklySummaryHour,
            settings.weeklySummaryMinute,
          )
        : DateTime(
            now.year,
            now.month + offset + 1,
            0,
            settings.monthlySummaryHour,
            settings.monthlySummaryMinute,
          );
    final pivot = occurrence(0).isAfter(now) ? 0 : 1;
    final next = occurrence(pivot);
    final due = occurrence(pivot - 1);
    final window = Duration(days: weekly ? 7 : 32);
    final payload = NotificationPayload(
      workspaceId: company.id,
      type: weekly
          ? PayprNotificationType.weeklySummary
          : PayprNotificationType.monthlySummary,
      route: PayprNotificationRoute.reports,
    ).encode();
    final genericTitle = '${company.name}: $label ready';
    const genericBody = 'Tap to review your financial summary.';

    final store = NotificationPreferencesStore(db);
    final dueKey = '$kind:${DateFormat('yyyy-MM-dd').format(due)}';
    if (_android == null &&
        allowBackgroundDelivery &&
        (previousDates[id] == null || previousDates[id]!.isBefore(due)) &&
        now.difference(due) < window &&
        !(await store.hasDelivered(company.id, dueKey))) {
      final result = await _calculateSummary(
        db: db,
        userId: userId,
        company: company,
        settings: settings,
        at: due,
        weekly: weekly,
      );
      await _transport.show(
        id: notificationId(company.id, '${kind}_now', dueKey),
        title: result?.title ?? genericTitle,
        body: result?.body ?? genericBody,
        channel: NotificationChannelSpec.summaries,
        payload: payload,
      );
      await store.markDelivered(company.id, dueKey, now);
    }
    final summary =
        _android == null || next.difference(now) <= const Duration(hours: 6)
        ? await _calculateSummary(
            db: db,
            userId: userId,
            company: company,
            settings: settings,
            at: next,
            weekly: weekly,
          )
        : null;
    await schedule(
      id: id,
      at: next,
      rule: _summaryRule(settings, weekly),
      repeat: weekly ? 'weekly' : 'month_end',
      title: genericTitle,
      body: genericBody,
      channel: NotificationChannelSpec.summaries,
      payload: payload,
      summary: summary,
      window: window,
    );
  }

  Future<({String title, String body})?> _calculateSummary({
    required AppDatabase db,
    required String userId,
    required Company company,
    required NotificationSettings settings,
    required DateTime at,
    required bool weekly,
  }) async {
    DateTime day(int offset) => DateTime(at.year, at.month, at.day + offset);
    final start = weekly ? day(-6) : DateTime(at.year, at.month);
    try {
      return await _buildPeriodSummaryMessage(
        db: db,
        userId: userId,
        company: company,
        settings: settings,
        currentStart: start,
        currentEnd: at,
        previousStart: weekly
            ? day(-13)
            : DateTime(start.year, start.month - 1),
        previousEnd: weekly ? day(-7) : DateTime(start.year, start.month, 0),
        periodLabel: weekly ? 'Weekly summary' : 'Monthly summary',
      );
    } catch (error) {
      debugPrint('Summary calculation unavailable: ${error.runtimeType}');
      return null;
    }
  }

  /// This worker updates content for the original occurrence only.
  static Future<void> refreshAndroidFinancialData({
    required AppDatabase db,
    required String userId,
    required String workspaceId,
    required DateTime now,
  }) async {
    if (instance._android == null) return;
    final hasExpense = await instance._hasExpenseRecordedOnDay(
      db,
      workspaceId,
      now,
    );
    await FlutterLocalNotificationTransport.androidAlarms.invokeMethod<void>(
      'financialDataChanged',
      {'user': userId, 'workspace': workspaceId, 'expenseToday': hasExpense},
    );
  }

  static Future<void> prepareAndroidSummary(int id) async {
    final bridge = FlutterLocalNotificationTransport.androidAlarms;
    final encoded = await bridge.invokeMethod<String>('preparation', id);
    if (encoded == null) return;
    final plan = jsonDecode(encoded) as Map<String, dynamic>;
    final user = plan['user'] as String;
    final workspace = plan['workspace'] as String;
    final at = DateTime.parse(plan['wall'] as String);
    final db = AppDatabase(null, user);
    try {
      final company = await loadNotificationCompany(db, workspace);
      if (company == null) return;
      final settings = await NotificationPreferencesStore(
        db,
      ).loadSettings(workspace);
      final weekly = plan['repeat'] == 'weekly';
      if (!settings.enabled ||
          !(weekly
              ? settings.weeklySummaryEnabled
              : settings.monthlySummaryEnabled) ||
          plan['privacy'] != settings.hideSensitiveAmounts.toString() ||
          plan['rule'] != _summaryRule(settings, weekly)) {
        return;
      }
      final calculatedAt = DateTime.now();
      final summary = await instance._calculateSummary(
        db: db,
        userId: user,
        company: company,
        settings: settings,
        at: at,
        weekly: weekly,
      );
      if (summary == null) throw StateError('Summary calculation unavailable');
      await bridge.invokeMethod<void>('prepared', {
        'id': id,
        'wall': plan['wall'],
        'privacy': plan['privacy'],
        'workspace': workspace,
        'user': user,
        'rule': plan['rule'],
        'calculatedAt': calculatedAt.millisecondsSinceEpoch,
        'summaryTitle': summary.title,
        'summaryBody': summary.body,
      });
    } finally {
      await db.close();
    }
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
        final topCategory = topEntry != null
            ? (catNames[topEntry.key] ?? 'Other')
            : null;

        final comparison = _formatPeriodComparison(totalCents, prevTotalCents);
        if (settings.hideSensitiveAmounts) {
          final topPart = topCategory != null
              ? 'Top category: $topCategory. '
              : '';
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
    final vouchers =
        await (db.select(db.vouchers)..where(
              (t) =>
                  t.companyId.equals(company.id) &
                  t.isDeleted.equals(false) &
                  t.status.isNotIn(const [
                    'draft',
                    'onHold',
                    'voided',
                    'cancelled',
                    'rejected',
                    'expired',
                  ]) &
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
    Future<void> showBudget({
      required int id,
      required String dedupeKey,
      required String title,
      required String body,
      required String payload,
    }) async {
      if (_android case final android?) {
        final posted = await android.showAndroidBudgetAlert(
          id: id,
          userId: userId,
          workspaceId: company.id,
          occurrence: dedupeKey,
          hideSensitiveAmounts: settings.hideSensitiveAmounts,
          title: title,
          body: body,
          payload: payload,
        );
        if (!posted) return;
      } else {
        await _transport.show(
          id: id,
          title: title,
          body: body,
          payload: payload,
          channel: NotificationChannelSpec.alerts,
        );
      }
      await store.markDelivered(company.id, dedupeKey, now);
    }

    try {
      final budgets = await budgetRepo.getBudgets(includeInactive: false);
      for (final budget in budgets) {
        final progress = await budgetRepo.calculateProgress(
          budget,
          asOfDate: now,
        );
        final periodKey = DateFormat(
          'yyyy-MM-dd',
        ).format(progress.periodStartDate);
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
          await showBudget(
            id: notificationId(company.id, 'budget_exceeded', budget.id),
            dedupeKey: dedupeKey,
            title: 'Budget exceeded: ${progress.categoryName}',
            body: body,
            payload: payload,
          );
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
          await showBudget(
            id: notificationId(company.id, 'budget_warning', budget.id),
            dedupeKey: dedupeKey,
            title: 'Budget alert: ${progress.categoryName}',
            body: body,
            payload: payload,
          );
        } else {
          // Spending dropped below threshold (e.g. transaction deleted/edited).
          await store.clearDeliveredPrefix(
            company.id,
            'budget:${budget.id}:$periodKey:',
          );
          await _transport.cancel(
            notificationId(company.id, 'budget_warning', budget.id),
          );
          await _transport.cancel(
            notificationId(company.id, 'budget_exceeded', budget.id),
          );
        }
      }
    } finally {
      budgetRepo.dispose();
    }
  }

  Future<void> _planRecurringReminders({
    required AppDatabase db,
    required Map<int, DateTime> previousDates,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
  }) async {
    final query = db.select(db.expenseRecurringRules)
      ..where(
        (t) =>
            t.profileId.equals(company.id) &
            t.isActive.equals(true) &
            t.isDeleted.equals(false),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.nextRunDate)]);
    if (_android == null) query.limit(8);
    final rules = await query.get();

    for (final rule in rules) {
      final interval = RecurringIntervalType.fromString(rule.intervalType);
      var occurrence = rule.nextRunDate;
      if (_android != null) {
        final cutoff = DateTime(now.year, now.month, now.day - 1);
        while (occurrence.isBefore(cutoff)) {
          occurrence = RecurringService.advanceDate(
            occurrence,
            interval,
            rule.intervalCount,
          );
        }
      }
      if (rule.endDate != null && occurrence.isAfter(rule.endDate!)) {
        continue;
      }
      final runAt = occurrence.toLocal();
      final payload = NotificationPayload(
        workspaceId: company.id,
        type: PayprNotificationType.recurringReminder,
        route: PayprNotificationRoute.recurring,
        entityId: rule.id,
      ).encode();

      final template = _decodeRecurringTemplate(rule.templateJson);
      final amountText =
          settings.hideSensitiveAmounts || template.amountInCents <= 0
          ? ''
          : ' (${CurrencyFormatter.formatCompact(template.amountInCents, currencyCode: company.currencyCode)})';
      final title = 'Recurring due: ${template.title}$amountText';
      final body = 'Scheduled in ${company.name}. Tap to review.';

      final scheduledId = notificationId(company.id, 'recurring', rule.id);
      if (!runAt.isAfter(now) &&
          previousDates[scheduledId] != runAt &&
          ((_android == null && !allowBackgroundDelivery) ||
              now.difference(runAt) >= const Duration(days: 1))) {
        continue;
      }
      await schedule(
        id: scheduledId,
        rule:
            'recurring_at:${interval.name}:${rule.intervalCount}:${rule.endDate?.toIso8601String()}:${runAt.hour}:${runAt.minute}:${runAt.second}',
        repeat: 'recurring_${interval.name}',
        intervalCount: rule.intervalCount,
        endDate: rule.endDate,
        title: title,
        body: body,
        at: runAt,
        channel: NotificationChannelSpec.reminders,
        payload: payload,
      );
    }
  }

  Future<void> _planLedgerDueReminders({
    required AppDatabase db,
    required Map<int, DateTime> previousDates,
    required Company company,
    required NotificationSettings settings,
    required DateTime now,
    required bool allowBackgroundDelivery,
    required _ScheduleOccurrence schedule,
  }) async {
    final vouchers =
        await (db.select(db.vouchers)
              ..where(
                (t) =>
                    t.companyId.equals(company.id) &
                    t.isDeleted.equals(false) &
                    t.status.isNotIn(const [
                      'draft',
                      'onHold',
                      'voided',
                      'cancelled',
                      'rejected',
                      'expired',
                    ]) &
                    t.dueDate.isBiggerOrEqualValue(
                      DateTime(now.year, now.month, now.day - 1),
                    ) &
                    (t.type.equals(VoucherType.sales.name) |
                        t.type.equals(VoucherType.purchase.name)),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
            .get();
    if (vouchers.isEmpty) return;

    final allocations =
        await (db.select(db.voucherAllocations)..where(
              (t) => t.companyId.equals(company.id) & t.isDeleted.equals(false),
            ))
            .get();
    final paidByTarget = <String, int>{};
    for (final alloc in allocations) {
      paidByTarget[alloc.targetVoucherId] =
          (paidByTarget[alloc.targetVoucherId] ?? 0) + alloc.amountInCents;
    }

    final parties =
        await (db.select(db.parties)..where(
              (t) => t.companyId.equals(company.id) & t.isDeleted.equals(false),
            ))
            .get();
    final partyNames = {for (final p in parties) p.id: p.name};

    var scheduledCount = 0;
    for (final voucher in vouchers) {
      if (_android == null && scheduledCount >= 12) break;
      final dueDate = voucher.dueDate;
      if (dueDate == null) continue;
      final remainingCents =
          voucher.totalAmountInCents - (paidByTarget[voucher.id] ?? 0);
      if (remainingCents <= 0) continue;

      final isReceivable = voucher.type == VoucherType.sales.name;
      final partyName =
          partyNames[voucher.partyId] ??
          (isReceivable ? 'Customer' : 'Supplier');
      final dueAt = DateTime(
        dueDate.year,
        dueDate.month,
        dueDate.day,
        settings.ledgerDueReminderHour,
        settings.ledgerDueReminderMinute,
      );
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

      final scheduledId = notificationId(company.id, 'ledger_due', voucher.id);
      if (!dueAt.isAfter(now) &&
          previousDates[scheduledId] != dueAt &&
          ((_android == null && !allowBackgroundDelivery) ||
              now.difference(dueAt) >= const Duration(days: 1))) {
        continue;
      }
      await schedule(
        id: scheduledId,
        rule: 'ledger_due:${dueAt.toIso8601String()}',
        title: title,
        body: body,
        at: dueAt,
        channel: NotificationChannelSpec.reminders,
        payload: payload,
      );
      scheduledCount++;
    }
  }

  ({String title, int amountInCents}) _decodeRecurringTemplate(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final title =
            (decoded['narration'] ??
                    decoded['title'] ??
                    decoded['description'] ??
                    decoded['note'] ??
                    decoded['payee'])
                as String?;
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
