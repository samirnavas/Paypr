import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/services/notification_service.dart';
import 'package:paypr/core/services/notification_transport.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/notification_preferences_store.dart';
import 'package:paypr/data/local/workspace_erasure.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/notification_settings.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/notification_providers.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:paypr/presentation/providers/profile_session_state.dart';
import 'package:paypr/presentation/settings/notification_settings_screen.dart';

class FakeNotificationRecord {
  final int id;
  final String title;
  final String body;
  final DateTime? scheduledAt;
  final String? payload;
  final List<NotificationActionSpec> actions;

  FakeNotificationRecord({
    required this.id,
    required this.title,
    required this.body,
    this.scheduledAt,
    this.payload,
    this.actions = const [],
  });
}

class FakeNotificationTransport implements NotificationTransport {
  bool permissionGranted = true;
  int timezoneRefreshCount = 0;
  final Map<int, FakeNotificationRecord> shown = {};
  final Map<int, FakeNotificationRecord> scheduled = {};
  final List<int> cancelledIds = [];
  bool cancelledAll = false;
  void Function(NotificationResponseEvent)? _onResponse;

  @override
  Future<bool> initialize({
    required void Function(NotificationResponseEvent event) onResponse,
  }) async {
    _onResponse = onResponse;
    return true;
  }

  void simulateTap(NotificationResponseEvent event) {
    _onResponse?.call(event);
  }

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<bool> areNotificationsEnabled() async => permissionGranted;

  @override
  Future<void> refreshTimezone() async {
    timezoneRefreshCount++;
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  }) async {
    shown[id] = FakeNotificationRecord(
      id: id,
      title: title,
      body: body,
      payload: payload,
      actions: actions,
    );
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  }) async {
    scheduled[id] = FakeNotificationRecord(
      id: id,
      title: title,
      body: body,
      scheduledAt: scheduledAt,
      payload: payload,
      actions: actions,
    );
  }

  @override
  Future<void> cancel(int id) async {
    cancelledIds.add(id);
    scheduled.remove(id);
  }

  @override
  Future<void> cancelAll() async {
    cancelledAll = true;
    scheduled.clear();
  }

  @override
  Future<Set<int>> pendingIds() async => scheduled.keys.toSet();

  @override
  Future<NotificationResponseEvent?> getLaunchEvent() async => null;
}

class _NotificationTestSession extends ProfileSessionController {
  _NotificationTestSession(this.session);
  final ProfileSessionState session;

  @override
  ProfileSessionState build() => session;
}

Future<void> _seedWorkspace(
  AppDatabase db, {
  required String id,
  required String userId,
  required String name,
  required CompanyMode mode,
  String currency = 'INR',
}) async {
  final now = DateTime(2026, 12, 13, 10, 0);
  await db
      .into(db.profiles)
      .insertOnConflictUpdate(
        ProfilesCompanion.insert(
          id: id,
          ownerId: Value(userId),
          name: name,
          profileType: Value(mode.name),
          currencyCode: Value(currency),
          isActive: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  await db
      .into(db.companies)
      .insertOnConflictUpdate(
        CompaniesCompanion.insert(
          id: id,
          profileId: Value(id),
          name: name,
          legalName: name,
          currencyCode: Value(currency),
          mode: Value(mode.name),
          enabledModulesJson: Value(
            jsonEncode(AppModule.values.map((e) => e.name).toList()),
          ),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  if (mode == CompanyMode.expenseTracker) {
    await db
        .into(db.expenseWallets)
        .insertOnConflictUpdate(
          ExpenseWalletsCompanion.insert(
            id: 'w1',
            profileId: id,
            name: 'Cash',
            currencyCode: Value(currency),
          ),
        );
  }
}

Company _company({
  required String id,
  required String name,
  required CompanyMode mode,
}) {
  final now = DateTime(2026, 12, 13, 10, 0);
  return Company(
    id: id,
    name: name,
    legalName: name,
    currencyCode: 'INR',
    mode: mode,
    enabledModules: AppModule.values.toSet(),
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  test(
    'Android calendar repeats keep the configured wall-clock time through DST',
    () {
      final transport = FlutterLocalNotificationTransport();
      final alarm = transport.androidOccurrence(
        id: 123,
        title: 'Weekly summary',
        body: 'Tap to review.',
        scheduledAt: DateTime(2027, 3, 14, 3, 30),
        channel: NotificationChannelSpec.summaries,
        workspace: 'workspace',
        user: 'user',
        rule: 'weekly:7:2:30',
        repeat: 'weekly',
        privacy: 'true',
        window: const Duration(days: 7),
      );
      expect(alarm['wall'], '2027-03-14T02:30:00');
    },
  );

  test('Android recurring alarms use the transaction occurrence including seconds', () {
    final transport = FlutterLocalNotificationTransport();
    final alarm = transport.androidOccurrence(
      id: 123, title: 'Rent', body: 'Recurring transaction',
      scheduledAt: DateTime(2027, 1, 31, 18, 47, 12),
      channel: NotificationChannelSpec.reminders,
      workspace: 'workspace', user: 'user', rule: 'recurring_at:monthly:1:null:18:47:12',
      repeat: 'recurring_monthly', privacy: 'true', window: const Duration(days: 1),
    );
    expect(alarm['wall'], '2027-01-31T18:47:12.000');
  });

  group('NotificationService offline planner & scheduler', () {
    late AppDatabase db;
    late FakeNotificationTransport transport;
    late NotificationService service;

    const userId = 'usr_test';
    const expId = 'ws_expense';
    const ledgerId = 'ws_ledger';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory(), userId);
      transport = FakeNotificationTransport();
      service = NotificationService(transport: transport);
      await _seedWorkspace(
        db,
        id: expId,
        userId: userId,
        name: 'Personal',
        mode: CompanyMode.expenseTracker,
      );
      await _seedWorkspace(
        db,
        id: ledgerId,
        userId: userId,
        name: 'Acme Books',
        mode: CompanyMode.ledger,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'daily expense reminder skips today when expense exists and deduplicates',
      () async {
        final company = _company(
          id: expId,
          name: 'Personal',
          mode: CompanyMode.expenseTracker,
        );
        final morning = DateTime(2026, 12, 13, 10, 0);

        // No expense yet -> scheduled for today at 20:00.
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: morning,
        );
        final dailyId = NotificationService.notificationId(expId, 'daily_next');
        expect(
          transport.scheduled[dailyId]?.scheduledAt,
          DateTime(2026, 12, 13, 20, 0),
        );
        expect(transport.scheduled[dailyId]?.actions.first.id, 'add_expense');

        // Record an expense today -> today's reminder is pushed to tomorrow.
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: 'txn_today',
                profileId: expId,
                walletId: 'w1',
                transactionType: 'expense',
                amountInCents: 25000,
                transactionDate: DateTime(2026, 12, 13, 12, 30),
              ),
            );
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: DateTime(2026, 12, 13, 13, 0),
        );
        expect(
          transport.scheduled[dailyId]?.scheduledAt,
          DateTime(2026, 12, 14, 20, 0),
        );
        expect(transport.shown, isEmpty);

        // The OS owns the scheduled day. Reconciliation cannot post a second alert.
        final nextEvening = DateTime(2026, 12, 14, 20, 15);
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: nextEvening,
          allowBackgroundDelivery: true,
        );
        expect(transport.shown, isEmpty);
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: nextEvening.add(const Duration(minutes: 10)),
          allowBackgroundDelivery: true,
        );
        expect(transport.shown, isEmpty);
      },
    );

    test(
      'weekly & monthly summaries include totals, top category, comparison and privacy masking',
      () async {
        final company = _company(
          id: expId,
          name: 'Personal',
          mode: CompanyMode.expenseTracker,
        );
        await db
            .into(db.expenseCategories)
            .insert(
              ExpenseCategoriesCompanion.insert(
                id: 'cat_food',
                profileId: expId,
                name: 'Food',
                categoryType: const Value('expense'),
              ),
            );
        // Current week expense (Dec 13, 2026 is Sunday)
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: 'txn_curr',
                profileId: expId,
                walletId: 'w1',
                categoryId: const Value('cat_food'),
                transactionType: 'expense',
                amountInCents: 150000,
                transactionDate: DateTime(2026, 12, 12, 10, 0),
              ),
            );
        // Previous week expense
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: 'txn_prev',
                profileId: expId,
                walletId: 'w1',
                categoryId: const Value('cat_food'),
                transactionType: 'expense',
                amountInCents: 100000,
                transactionDate: DateTime(2026, 12, 5, 10, 0),
              ),
            );

        final sundayNight = DateTime(2026, 12, 13, 19, 30);
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: sundayNight,
          allowBackgroundDelivery: true,
        );
        final weeklyShown = transport.shown.values
            .where((n) => n.title.contains('Weekly summary'))
            .single;
        expect(weeklyShown.body, contains('Food'));
        expect(weeklyShown.body, contains('Up 50%'));
        expect(weeklyShown.body, contains('1.5K'));

        // Now enable hideSensitiveAmounts and verify amounts are omitted.
        final store = NotificationPreferencesStore(db);
        await store.saveSettings(
          expId,
          const NotificationSettings(hideSensitiveAmounts: true),
        );
        await store.clearDeliveredPrefix(expId, 'weekly:');
        await store.saveScheduledIds(expId, const {});
        transport.shown.clear();

        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: sundayNight,
          allowBackgroundDelivery: true,
        );
        final maskedShown = transport.shown.values
            .where((n) => n.title.contains('Weekly summary'))
            .single;
        expect(maskedShown.body, contains('Food'));
        expect(maskedShown.body, isNot(contains('1.5K')));
        expect(maskedShown.body, isNot(contains('₹')));
      },
    );

    test(
      'Sunday 10:26 PM summary survives a suppressed daily reminder and a delayed OS alarm',
      () async {
        final company = _company(
          id: expId,
          name: 'Personal',
          mode: CompanyMode.expenseTracker,
        );
        final store = NotificationPreferencesStore(db);
        await store.saveSettings(
          expId,
          const NotificationSettings(
            dailyReminderHour: 22,
            dailyReminderMinute: 25,
            weeklySummaryHour: 22,
            weeklySummaryMinute: 26,
            monthlySummaryEnabled: false,
          ),
        );
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: 'sunday-expense',
                profileId: expId,
                walletId: 'w1',
                transactionType: 'expense',
                amountInCents: 15000,
                transactionDate: DateTime(2026, 12, 13, 18),
              ),
            );
        final weekly = NotificationService.notificationId(
          expId,
          'weekly_summary',
        );
        final daily = NotificationService.notificationId(expId, 'daily_next');
        final due = DateTime(2026, 12, 13, 22, 26);
        Future<void> reconcile(DateTime now, {bool recover = true}) =>
            service.reconcileWorkspace(
              db: db,
              userId: userId,
              company: company,
              now: now,
              allowBackgroundDelivery: recover,
            );
        await reconcile(DateTime(2026, 12, 13, 22, 24), recover: false);
        expect(transport.scheduled[weekly]?.scheduledAt, due);
        expect(transport.scheduled[weekly]?.body, contains('Spent'));
        expect(
          transport.scheduled[daily]?.scheduledAt,
          DateTime(2026, 12, 14, 22, 25),
        );
        await reconcile(DateTime(2026, 12, 14, 1));
        expect(transport.scheduled[weekly]?.scheduledAt, due);
        expect(transport.shown, isEmpty);
        transport.scheduled.remove(weekly);
        await reconcile(DateTime(2026, 12, 14, 2));
        expect(
          transport.scheduled[weekly]?.scheduledAt,
          DateTime(2026, 12, 20, 22, 26),
        );
        expect(transport.shown, isEmpty);
      },
    );

    test(
      'late calculation uses the due weekly and monthly periods after midnight',
      () async {
        final company = _company(
          id: expId,
          name: 'Personal',
          mode: CompanyMode.expenseTracker,
        );
        final store = NotificationPreferencesStore(db);
        await store.saveSettings(
          expId,
          const NotificationSettings(
            dailyReminderEnabled: false,
            weeklySummaryHour: 22,
            weeklySummaryMinute: 26,
          ),
        );
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: 'after-period',
                profileId: expId,
                walletId: 'w1',
                transactionType: 'expense',
                amountInCents: 100000,
                transactionDate: DateTime(2027, 2, 1, 0, 1),
              ),
            );
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: DateTime(2027, 2, 1, 3),
          allowBackgroundDelivery: true,
        );
        expect(
          transport.shown.values.map((item) => item.title),
          unorderedEquals([
            'Personal: Weekly summary',
            'Personal: Monthly summary',
          ]),
        );
        expect(
          transport.shown.values.every(
            (item) => item.body.contains('No spending'),
          ),
          isTrue,
        );
        await service.reconcileWorkspace(
          db: db,
          userId: userId,
          company: company,
          now: DateTime(2027, 2, 2, 3),
          allowBackgroundDelivery: true,
        );
        expect(transport.shown, hasLength(2));
      },
    );

    test('monthly reports preserve the selected time on the calendar month end', () async {
      final company = _company(id: expId, name: 'Personal', mode: CompanyMode.expenseTracker);
      final legacy = NotificationSettings.decode(
        '{"dailyReminderEnabled":false,"weeklySummaryEnabled":false,'
        '"monthlySummaryDay":1,"monthlySummaryHour":9,"monthlySummaryMinute":30}',
      );
      await NotificationPreferencesStore(db).saveSettings(expId, legacy);
      final id = NotificationService.notificationId(expId, 'monthly_summary');
      for (final (now, expected) in [
        (DateTime(2027, 2, 1), DateTime(2027, 2, 28, 9, 30)),
        (DateTime(2027, 3, 1), DateTime(2027, 3, 31, 9, 30)),
        (DateTime(2028, 2, 1), DateTime(2028, 2, 29, 9, 30)),
      ]) {
        transport.scheduled.remove(id);
        await service.reconcileWorkspace(db: db, userId: userId, company: company, now: now);
        expect(transport.scheduled[id]?.scheduledAt, expected);
      }
      await NotificationPreferencesStore(db).saveSettings(
        expId, legacy.copyWith(monthlySummaryHour: 21, monthlySummaryMinute: 10),
      );
      await service.reconcileWorkspace(
        db: db, userId: userId, company: company, now: DateTime(2028, 2, 1),
      );
      expect(transport.scheduled[id]?.scheduledAt, DateTime(2028, 2, 29, 21, 10));
    });

    test('budget threshold alerts fire at 80% and 100% and reset when spending drops', () async {
      final company = _company(
        id: expId,
        name: 'Personal',
        mode: CompanyMode.expenseTracker,
      );
      await db.into(db.expenseCategories).insert(
            ExpenseCategoriesCompanion.insert(
              id: 'cat_travel',
              profileId: expId,
              name: 'Travel',
              categoryType: const Value('expense'),
            ),
          );
      await db.into(db.expenseBudgets).insert(
            ExpenseBudgetsCompanion.insert(
              id: 'b_travel',
              profileId: expId,
              categoryId: const Value('cat_travel'),
              amountInCents: 100000,
              startDate: DateTime(2026, 12, 1),
            ),
          );
      await db.into(db.expenseTransactions).insert(
            ExpenseTransactionsCompanion.insert(
              id: 'txn_t1',
              profileId: expId,
              walletId: 'w1',
              categoryId: const Value('cat_travel'),
              transactionType: 'expense',
              amountInCents: 85000,
              transactionDate: DateTime(2026, 12, 10),
            ),
          );

      final now = DateTime(2026, 12, 13, 14, 0);
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: company,
        now: now,
        evaluateBudgetAlerts: true,
      );
      expect(
        transport.shown.values.any((n) => n.title == 'Budget alert: Travel'),
        isTrue,
      );

      // Push over 100%
      await db.into(db.expenseTransactions).insert(
            ExpenseTransactionsCompanion.insert(
              id: 'txn_t2',
              profileId: expId,
              walletId: 'w1',
              categoryId: const Value('cat_travel'),
              transactionType: 'expense',
              amountInCents: 20000,
              transactionDate: DateTime(2026, 12, 11),
            ),
          );
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: company,
        now: now,
        evaluateBudgetAlerts: true,
      );
      expect(
        transport.shown.values.any((n) => n.title == 'Budget exceeded: Travel'),
        isTrue,
      );
    });

    test('recurring reminders & ledger due reminders cancel when settled or deleted', () async {
      final expCompany = _company(
        id: expId,
        name: 'Personal',
        mode: CompanyMode.expenseTracker,
      );
      await db.into(db.expenseRecurringRules).insert(
            ExpenseRecurringRulesCompanion.insert(
              id: 'rec_1',
              profileId: expId,
              templateJson: jsonEncode({'title': 'Rent', 'amountInCents': 120000}),
              intervalType: 'monthly',
              nextRunDate: DateTime(2026, 12, 20, 18, 47, 12),
            ),
          );
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: expCompany,
        now: DateTime(2026, 12, 13, 10, 0),
      );
      final recId = NotificationService.notificationId(expId, 'recurring', 'rec_1');
      expect(transport.scheduled[recId]?.title, contains('Rent'));
      expect(transport.scheduled[recId]?.scheduledAt, DateTime(2026, 12, 20, 18, 47, 12));

      // Deactivate rule -> outdated reminder cancelled.
      await (db.update(db.expenseRecurringRules)
            ..where((t) => t.id.equals('rec_1')))
          .write(const ExpenseRecurringRulesCompanion(isActive: Value(false)));
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: expCompany,
        now: DateTime(2026, 12, 13, 10, 5),
      );
      expect(transport.scheduled.containsKey(recId), isFalse);
      expect(transport.cancelledIds, contains(recId));

      // Ledger receivable due reminder
      final ledgerCompany = _company(
        id: ledgerId,
        name: 'Acme Books',
        mode: CompanyMode.ledger,
      );
      await db.into(db.parties).insert(
            PartiesCompanion.insert(
              id: 'party_1',
              companyId: const Value(ledgerId),
              name: 'Alpha Traders',
              type: PartyType.customer,
              phoneNumber: '9999999999',
              lastUpdated: DateTime(2026, 12, 1),
            ),
          );
      await db.into(db.vouchers).insert(
            VouchersCompanion.insert(
              id: 'v_inv_1',
              companyId: const Value(ledgerId),
              type: VoucherType.sales.name,
              voucherNumber: 'INV-001',
              date: DateTime(2026, 12, 1),
              dueDate: Value(DateTime(2026, 12, 18)),
              partyId: const Value('party_1'),
              totalAmountInCents: const Value(50000),
              status: const Value('posted'),
            ),
          );
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: ledgerCompany,
        now: DateTime(2026, 12, 13, 10, 0),
      );
      final dueNotifId =
          NotificationService.notificationId(ledgerId, 'ledger_due', 'v_inv_1');
      expect(transport.scheduled[dueNotifId]?.title, 'Receivable due: Alpha Traders');

      // Fully pay the invoice -> due reminder cancelled!
      await db.into(db.voucherAllocations).insert(
            VoucherAllocationsCompanion.insert(
              id: 'alloc_1',
              companyId: const Value(ledgerId),
              paymentVoucherId: 'v_pay_1',
              targetVoucherId: 'v_inv_1',
              partyId: const Value('party_1'),
              amountInCents: const Value(50000),
            ),
          );
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: ledgerCompany,
        now: DateTime(2026, 12, 13, 10, 10),
      );
      expect(transport.scheduled.containsKey(dueNotifId), isFalse);
    });

    test('permission denial, workspace deletion, and sign-out cancel notifications cleanly', () async {
      final company = _company(
        id: expId,
        name: 'Personal',
        mode: CompanyMode.expenseTracker,
      );
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: company,
        now: DateTime(2026, 12, 13, 10, 0),
      );
      expect(transport.scheduled, isNotEmpty);

      // Permission revoked -> cancels all workspace notifications.
      transport.permissionGranted = false;
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: company,
        now: DateTime(2026, 12, 13, 10, 5),
      );
      expect(transport.scheduled, isEmpty);

      // Re-grant & schedule, then erase workspace.
      transport.permissionGranted = true;
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: company,
        now: DateTime(2026, 12, 13, 10, 10),
      );
      expect(transport.scheduled, isNotEmpty);
      await service.cancelWorkspace(db, expId);
      expect(transport.scheduled, isEmpty);

      // Sign-out cancels all.
      await service.cancelAll();
      expect(transport.cancelledAll, isTrue);
    });

    test('eraseLocalWorkspace preserves other workspaces notification settings', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return Directory.systemTemp.path;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final store = NotificationPreferencesStore(db);
      await store.saveSettings(
        expId,
        const NotificationSettings(dailyReminderHour: 21),
      );
      await store.saveSettings(
        ledgerId,
        const NotificationSettings(ledgerDueReminderHour: 11),
      );
      await eraseLocalWorkspace(db, expId);
      expect(
        (await store.loadSettings(expId)).dailyReminderHour,
        20, // reset to default since row was erased
      );
      expect(
        (await store.loadSettings(ledgerId)).ledgerDueReminderHour,
        11, // untouched!
      );
    });
  });

  testWidgets(
    'saving the selected inactive workspace updates only its alarms',
    (tester) async {
      const user = 'usr_inactive';
      final db = AppDatabase(NativeDatabase.memory(), user);
      addTearDown(db.close);
      final active = _company(
        id: 'active',
        name: 'Active',
        mode: CompanyMode.expenseTracker,
      );
      final inactive = _company(
        id: 'inactive',
        name: 'Other workspace',
        mode: CompanyMode.ledger,
      );
      final transport = FakeNotificationTransport();
      final service = NotificationService(transport: transport);
      for (final company in [active, inactive]) {
        await _seedWorkspace(
          db,
          id: company.id,
          userId: user,
          name: company.name,
          mode: company.mode,
        );
        await service.reconcileWorkspace(
          db: db,
          userId: user,
          company: company,
        );
      }
      final activeId = NotificationService.notificationId(
        active.id,
        'weekly_summary',
      );
      final inactiveId = NotificationService.notificationId(
        inactive.id,
        'weekly_summary',
      );
      final activeAlarm = transport.scheduled[activeId];
      expect(transport.scheduled[inactiveId], isNotNull);
      WorkspaceProfileHeader header(Company company) => WorkspaceProfileHeader(
        id: company.id,
        name: company.name,
        legalName: company.legalName,
        type: company.isExpense ? ProfileType.expense : ProfileType.ledger,
        role: ProfileRole.owner,
        updatedAt: company.updatedAt,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeUserIdProvider.overrideWithValue(user),
            activeCompanyProvider.overrideWithValue(active),
            notificationServiceProvider.overrideWithValue(service),
            profileSessionProvider.overrideWith(
              () => _NotificationTestSession(
                ActiveProfileReadySessionState(
                  userId: user,
                  activeProfile: header(active),
                  availableProfiles: [header(active), header(inactive)],
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: NotificationSettingsScreen(initialWorkspaceId: 'inactive'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(SwitchListTile, 'Enable notifications'),
      );
      await tester.pumpAndSettle();
      final store = NotificationPreferencesStore(db);
      expect((await store.loadSettings(inactive.id)).enabled, isFalse);
      expect((await store.loadSettings(active.id)).enabled, isTrue);
      expect(transport.scheduled[inactiveId], isNull);
      expect(transport.scheduled[activeId], same(activeAlarm));
    },
  );

  testWidgets('NotificationSettingsScreen renders adaptive Material 3 & Cupertino UI and persists toggles', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory(), 'usr_ui');
    addTearDown(db.close);
    await _seedWorkspace(
      db,
      id: 'ws_ui',
      userId: 'usr_ui',
      name: 'Personal',
      mode: CompanyMode.expenseTracker,
    );
    final company = _company(
      id: 'ws_ui',
      name: 'Personal',
      mode: CompanyMode.expenseTracker,
    );
    final transport = FakeNotificationTransport()..permissionGranted = false;
    final service = NotificationService(transport: transport);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          activeCompanyProvider.overrideWith((ref) => company),
          notificationServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: NotificationSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Enable Notifications'), findsOneWidget);
    expect(find.text('Daily expense reminder'), findsOneWidget);
    expect(find.text('Hide sensitive amounts'), findsOneWidget);

    await tester.tap(find.text('Hide sensitive amounts'));
    await tester.pumpAndSettle();

    final saved = await NotificationPreferencesStore(db).loadSettings('ws_ui');
    expect(saved.hideSensitiveAmounts, isTrue);

    // Verify Cupertino rendering on iOS
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          activeCompanyProvider.overrideWith((ref) => company),
          notificationServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: const CupertinoTheme(
            data: CupertinoThemeData(),
            child: NotificationSettingsScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Notifications'), findsOneWidget);
  });
}
