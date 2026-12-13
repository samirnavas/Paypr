import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';

import '../../data/local/database.dart';
import '../../data/local/drift_budget_repository.dart';
import '../../data/local/drift_expense_repository.dart';
import '../../data/local/guest_workspace_transfer.dart';
import '../../data/models/company_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/services/recurring_service.dart';
import '../network/workspace_sync_engine.dart'
    show pendingGuestWorkspaceTransferKey;
import 'notification_service.dart';
import 'widget_setup_service.dart';
import 'widget_sync_service.dart';

class WidgetBackgroundService {
  static const contextKey = 'widget_background_context';
  static const revisionKey = 'widget_background_revision';
  static const _channel = MethodChannel('paypr/widget_background');

  static Future<void> configure({
    required String userId,
    required Company company,
    required DateTime? nextRecurring,
  }) async {
    if (!WidgetSetupService.isAvailable) return;
    try {
      await HomeWidget.setAppGroupId(WidgetSyncService.appGroupId);
      final value = jsonEncode({
        'user': userId,
        'workspace': company.id,
        'expense': company.isExpense,
        'recurring': company.isModuleEnabled(AppModule.recurring),
        'budgets': company.isModuleEnabled(AppModule.budgets),
      });
      final previous = await HomeWidget.getWidgetData<String>(contextKey);
      if (previous != value) await HomeWidget.saveWidgetData(contextKey, value);
      await _channel.invokeMethod<void>('schedule', {
        'due': nextRecurring?.millisecondsSinceEpoch,
        'refresh': previous != value,
      });
    } on MissingPluginException {
      // Native background scheduling is only provided by mobile runners.
    } catch (error) {
      debugPrint('Could not schedule widget refresh: $error');
    }
  }

  static Future<void> clear() async {
    if (!WidgetSetupService.isAvailable) return;
    try {
      await HomeWidget.setAppGroupId(WidgetSyncService.appGroupId);
      await HomeWidget.saveWidgetData<String>(contextKey, null);
      await _channel.invokeMethod<void>('schedule');
    } on MissingPluginException {
      // No native jobs to cancel.
    } catch (error) {
      debugPrint('Could not cancel widget refresh: $error');
    }
  }

  static Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'run') throw MissingPluginException();
      await HomeWidget.setAppGroupId(WidgetSyncService.appGroupId);
      final context = await HomeWidget.getWidgetData<String>(contextKey);
      if (context == null) return {'context': null, 'due': null};
      final scope = jsonDecode(context) as Map<String, dynamic>;
      final user = scope['user'] as String;
      final workspace = scope['workspace'] as String;
      if (scope['expense'] != true) {
        final db = AppDatabase(null, user);
        try {
          await _reconcileNotificationsInBackground(
            db: db,
            user: user,
            workspace: workspace,
            now: DateTime.now(),
          );
        } finally {
          await db.close();
        }
        return {'context': context, 'due': null};
      }

      final db = AppDatabase(null, user);
      try {
        final now = DateTime.now();
        final due = await runExpense(
          db: db,
          user: user,
          workspace: workspace,
          recurringEnabled: scope['recurring'] == true,
          budgetsEnabled: scope['budgets'] == true,
          widgetInstalled: call.arguments == true,
          now: now,
          isCurrent: () async =>
              await HomeWidget.getWidgetData<String>(contextKey) == context,
        );
        await _reconcileNotificationsInBackground(
          db: db,
          user: user,
          workspace: workspace,
          now: now,
        );
        return {'context': context, 'due': due?.millisecondsSinceEpoch};
      } finally {
        await db.close();
      }
    });
    await _channel.invokeMethod<void>('ready');
  }

  static Future<void> _reconcileNotificationsInBackground({
    required AppDatabase db,
    required String user,
    required String workspace,
    required DateTime now,
  }) async {
    try {
      final profile = await (db.select(db.profiles)
            ..where(
              (row) =>
                  row.id.equals(workspace) &
                  row.isActive.equals(true) &
                  row.isDeleted.equals(false),
            ))
          .getSingleOrNull();
      if (profile == null) return;
      final mode =
          CompanyMode.tryParse(profile.profileType) ?? CompanyMode.ledger;
      final companyRow = await (db.select(db.companies)
            ..where((row) => row.id.equals(workspace)))
          .getSingleOrNull();
      final company = Company(
        id: workspace,
        name: companyRow?.name ?? profile.name,
        legalName: companyRow?.legalName ?? profile.name,
        currencyCode: companyRow?.currencyCode ?? profile.currencyCode,
        mode: mode,
        enabledModules: companyRow != null
            ? AppModule.parseSet(companyRow.enabledModulesJson)
            : (mode == CompanyMode.expenseTracker
                  ? const {
                      AppModule.vouchers,
                      AppModule.recurring,
                      AppModule.budgets,
                    }
                  : AppModule.values.toSet()),
        createdAt: profile.createdAt,
        updatedAt: profile.updatedAt,
      );
      await NotificationService.instance.reconcileWorkspace(
        db: db,
        userId: user,
        company: company,
        now: now,
        allowBackgroundDelivery: true,
        evaluateBudgetAlerts: true,
      );
    } catch (error) {
      debugPrint('Background notification reconcile failed: $error');
    }
  }

  static Future<DateTime?> runExpense({
    required AppDatabase db,
    required String user,
    required String workspace,
    required bool recurringEnabled,
    required bool budgetsEnabled,
    required bool widgetInstalled,
    required DateTime now,
    required Future<bool> Function() isCurrent,
  }) async {
    final profile =
        await (db.select(db.profiles)..where(
              (row) =>
                  row.id.equals(workspace) &
                  row.isActive.equals(true) &
                  row.isDeleted.equals(false),
            ))
            .getSingleOrNull();
    if (profile == null ||
        CompanyMode.tryParse(profile.profileType) !=
            CompanyMode.expenseTracker) {
      return null;
    }
    final membership =
        await (db.select(db.sharedMemberships)..where(
              (row) =>
                  row.profileId.equals(workspace) & row.accountId.equals(user),
            ))
            .getSingleOrNull();
    if (membership == null && profile.ownerId != user) return null;
    final role = switch (membership?.role) {
      null || 'owner' || 'admin' => Role.admin,
      'editor' => Role.accountant,
      _ => Role.warehouseOperator,
    };
    final canPost = recurringEnabled && role != Role.warehouseOperator;
    final transfer =
        await (db.select(db.userPreferences)
              ..where(
                (row) =>
                    (row.profileId.equals(user) &
                        row.key.equals(guestTransferSourceKey)) |
                    (row.profileId.equals(workspace) &
                        row.key.equals(pendingGuestWorkspaceTransferKey)),
              )
              ..limit(1))
            .getSingleOrNull();
    if (transfer != null || !await isCurrent()) return null;
    final company = Company(
      id: workspace,
      name: profile.name,
      legalName: profile.name,
      currencyCode: profile.currencyCode,
      mode: CompanyMode.expenseTracker,
      enabledModules: {
        AppModule.vouchers,
        if (canPost) AppModule.recurring,
        if (budgetsEnabled) AppModule.budgets,
      },
      createdAt: profile.createdAt,
      updatedAt: profile.updatedAt,
    );
    final expenses = DriftExpenseRepository(
      db: db,
      currentCompanyId: workspace,
      currentUserId: user,
      currentRole: role,
      company: company,
    );
    final recurring = RecurringService(
      db: db,
      expenseRepo: expenses,
      currentCompanyId: workspace,
      currentUserId: user,
      currentRole: role,
      company: company,
    );
    DriftBudgetRepository? budgets;
    try {
      DateTime? due;
      if (canPost) {
        due = await recurring.nextRun();
        if (due != null && !due.isAfter(now) && await isCurrent()) {
          try {
            await recurring.generateDue(
              now,
              maxIterations: 32,
              canContinue: isCurrent,
            );
          } catch (error) {
            // A rule with an invalid wallet/category must not starve widget rollover.
            debugPrint('Could not finish background automation: $error');
          }
          if (await isCurrent()) {
            await HomeWidget.saveWidgetData(
              revisionKey,
              now.microsecondsSinceEpoch.toString(),
            );
          }
          due = backgroundRetryDate(await recurring.nextRun(), now);
        }
      }
      if (widgetInstalled) {
        budgets = DriftBudgetRepository(
          db: db,
          currentCompanyId: workspace,
          currentUserId: user,
          currentRole: role,
          company: company,
        );
        final refreshed = await refreshExpenseWidgetData(
          company: company,
          expenses: expenses,
          budgets: budgets,
          now: now,
          canPublish: isCurrent,
        );
        if (!refreshed && await isCurrent()) {
          throw StateError('Widget snapshot was not published.');
        }
      }
      return due;
    } finally {
      budgets?.dispose();
      recurring.dispose();
      expenses.dispose();
    }
  }
}

DateTime? backgroundRetryDate(DateTime? due, DateTime now) =>
    due != null && !due.isAfter(now) ? now.add(const Duration(hours: 1)) : due;
