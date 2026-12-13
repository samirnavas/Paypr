import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/notification_service.dart';
import '../../core/services/notification_transport.dart';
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

final notificationExactAlarmAccessProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(notificationServiceProvider).hasExactAlarmAccess(),
);

final notificationSettingsProvider =
    FutureProvider.family<NotificationSettings, String>((
      ref,
      workspaceId,
    ) async {
      final db = ref.watch(appDatabaseProvider);
      final store = NotificationPreferencesStore(db);
      return store.loadSettings(workspaceId);
    });

final notificationDiagnosticsProvider =
    FutureProvider.autoDispose<NotificationDiagnostics>(
      (ref) => ref
          .watch(notificationServiceProvider)
          .diagnostics(db: ref.watch(appDatabaseProvider)),
    );

/// Subscribes once per session and coalesces local financial changes.
final notificationCoordinatorProvider = Provider<void>((ref) {
  final service = ref.watch(notificationServiceProvider);
  final session = ref.watch(profileSessionProvider);
  final auth = ref.watch(authControllerProvider);
  if (auth.isLoading) return;

  final userId = ref.watch(activeUserIdProvider);
  final guest = session is GuestReadySessionState && userId != 'usr_default';
  final ready = session is ActiveProfileReadySessionState ? session : null;
  if (ready == null && !guest) {
    if (session is UnauthenticatedSessionState ||
        session is NoAccessibleWorkspaceSessionState) {
      unawaited(service.cancelAll().catchError(_logNotificationError));
    }
    return;
  }

  final company = ref.watch(activeCompanyProvider);
  if (company.id.isEmpty ||
      (ready != null && company.id != ready.activeProfile.id)) {
    return;
  }
  final transfer = ref.watch(guestTransferProvider);
  final transferController = ref.read(guestTransferProvider.notifier);
  final ids = {
    company.id,
    ...?ready?.availableProfiles.map((profile) => profile.id),
  };
  if (transfer != null) ids.removeWhere(transferController.isPendingWorkspace);
  final db = ref.watch(appDatabaseProvider);
  final store = NotificationPreferencesStore(db);
  Timer? debounce;
  var disposed = false;
  var evaluateBudgets = false;

  Future<void> reconcile({bool initial = false}) async {
    if (disposed) return;
    if (initial) await service.retainWorkspaces(userId, ids);
    final budgets = evaluateBudgets;
    evaluateBudgets = false;
    final configured = await store.configuredWorkspaces();
    for (final id in ids) {
      if (disposed) return;
      if (id != company.id && !configured.contains(id)) continue;
      final target = await loadNotificationCompany(db, id);
      if (disposed) return;
      if (target == null) continue;
      await service.reconcileWorkspace(
        db: db,
        userId: userId,
        company: target,
        evaluateBudgetAlerts: budgets,
      );
    }
  }

  Future.microtask(
    () => reconcile(initial: true),
  ).catchError(_logNotificationError);
  final changes = db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          db.expenseTransactions,
          db.expenseBudgets,
          db.expenseCategories,
          db.expenseRecurringRules,
          db.vouchers,
          db.voucherAllocations,
          db.parties,
        ]),
      )
      .listen((_) {
        evaluateBudgets = true;
        debounce?.cancel();
        debounce = Timer(const Duration(milliseconds: 350), () {
          unawaited(reconcile().catchError(_logNotificationError));
        });
      });
  ref.onDispose(() {
    disposed = true;
    debounce?.cancel();
    changes.cancel();
  });
});

void _logNotificationError(Object error, StackTrace stack) {
  debugPrint(
    'Offline notification reconciliation failed: ${error.runtimeType}',
  );
}

Future<void> updateWorkspaceNotificationSettings({
  required WidgetRef ref,
  required String workspaceId,
  required NotificationSettings settings,
}) async {
  final session = ref.read(profileSessionProvider);
  final active = ref.read(activeCompanyProvider);
  final userId = ref.read(activeUserIdProvider);
  final authorized = session is ActiveProfileReadySessionState
      ? session.activeProfile.id == workspaceId ||
            session.availableProfiles.any(
              (profile) => profile.id == workspaceId,
            )
      : session is GuestReadySessionState && active.id == workspaceId;
  if (!authorized) return;

  final db = ref.read(appDatabaseProvider);
  final service = ref.read(notificationServiceProvider);
  final company = await loadNotificationCompany(db, workspaceId);
  if (!ref.context.mounted || company == null) return;
  await NotificationPreferencesStore(db).saveSettings(workspaceId, settings);
  if (ref.context.mounted) {
    ref.invalidate(notificationSettingsProvider(workspaceId));
  }
  await service.reconcileWorkspace(db: db, userId: userId, company: company);
  if (!kReleaseMode && ref.context.mounted) {
    ref.invalidate(notificationDiagnosticsProvider);
  }
}
