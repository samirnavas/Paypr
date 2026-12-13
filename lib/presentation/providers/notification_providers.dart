import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/notification_service.dart';
import '../../data/local/notification_preferences_store.dart';
import '../../data/models/notification_settings.dart';
import 'auth_providers.dart';
import 'company_providers.dart';
import 'database_providers.dart';
import 'guest_transfer_provider.dart';
import 'profile_session_controller.dart';
import 'profile_session_state.dart';

final notificationServiceProvider = Provider<NotificationService>(
  (ref) => NotificationService.instance,
);

final notificationPermissionProvider = FutureProvider<bool>((ref) async {
  final service = ref.watch(notificationServiceProvider);
  return service.areNotificationsEnabled();
});

final notificationSettingsProvider =
    FutureProvider.family<NotificationSettings, String>((
      ref,
      workspaceId,
    ) async {
      final db = ref.watch(appDatabaseProvider);
      final store = NotificationPreferencesStore(db);
      return store.loadSettings(workspaceId);
    });

/// Event-driven coordinator that keeps local notifications reconciled with
/// active session state, workspace isolation, and Drift financial mutations.
final notificationCoordinatorProvider = Provider<void>((ref) {
  final service = ref.watch(notificationServiceProvider);
  final session = ref.watch(profileSessionProvider);
  final auth = ref.watch(authControllerProvider);
  if (auth.isLoading) return;

  if (session is UnauthenticatedSessionState || session is SessionErrorState) {
    Future.microtask(() async {
      if (ref.mounted) await service.cancelAll();
    });
    return;
  }

  if (session is! ActiveProfileReadySessionState) return;
  final company = ref.watch(activeCompanyProvider);
  if (company.id != session.activeProfile.id) return;

  final transfer = ref.watch(guestTransferProvider);
  if (transfer != null &&
      ref.read(guestTransferProvider.notifier).isPendingWorkspace(company.id)) {
    return;
  }

  final db = ref.watch(appDatabaseProvider);
  Timer? debounce;

  void scheduleReconcile({bool evaluateBudgets = false}) {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 350), () {
      if (!ref.mounted) return;
      unawaited(
        service.reconcileWorkspace(
          db: db,
          userId: session.userId,
          company: company,
          evaluateBudgetAlerts: evaluateBudgets,
        ),
      );
    });
  }

  // Initial scope save & reconciliation for this workspace.
  Future.microtask(() async {
    if (!ref.mounted) return;
    await NotificationService.saveBackgroundScope(
      userId: session.userId,
      workspaceId: company.id,
    );
    if (!ref.mounted) return;
    await service.reconcileWorkspace(
      db: db,
      userId: session.userId,
      company: company,
    );
  });

  // React to Drift mutations in financial records and notification settings.
  final budgetSub = db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          db.expenseTransactions,
          db.expenseBudgets,
        ]),
      )
      .listen((_) => scheduleReconcile(evaluateBudgets: true));

  final scheduleSub = db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          db.expenseRecurringRules,
          db.vouchers,
          db.voucherAllocations,
          db.parties,
          db.userPreferences,
        ]),
      )
      .listen((_) => scheduleReconcile(evaluateBudgets: false));

  ref.onDispose(() {
    debounce?.cancel();
    budgetSub.cancel();
    scheduleSub.cancel();
  });
});

Future<void> updateWorkspaceNotificationSettings({
  required WidgetRef ref,
  required String workspaceId,
  required NotificationSettings settings,
}) async {
  final db = ref.read(appDatabaseProvider);
  final store = NotificationPreferencesStore(db);
  await store.saveSettings(workspaceId, settings);
  ref.invalidate(notificationSettingsProvider(workspaceId));

  final session = ref.read(profileSessionProvider);
  if (session is ActiveProfileReadySessionState) {
    final company = ref.read(activeCompanyProvider);
    if (company.id == workspaceId) {
      await ref.read(notificationServiceProvider).reconcileWorkspace(
            db: db,
            userId: session.userId,
            company: company,
          );
    }
  }
}
