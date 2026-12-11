import 'dart:async';
import 'dart:developer' show TimelineTask;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/network/sync_engine.dart';
import '../../data/models/company_model.dart';
import '../../data/models/sync_model.dart';
import '../expense/quick_add_transaction_sheet.dart';
import 'auth_providers.dart';
import 'company_providers.dart';
import 'ledger_providers.dart';
import 'profile_provider.dart';

final syncStatusStreamProvider = StreamProvider<SyncStatus>((ref) {
  final engine = ref.watch(syncEngineProvider);
  return engine.statusStream;
});

final pendingSyncCountProvider = StreamProvider.autoDispose<int>((ref) {
  if (ref.watch(isGuestSessionProvider)) return Stream.value(0);
  final engine = ref.watch(syncEngineProvider);
  final companyId = ref.watch(activeCompanyProvider.select((company) => company.id));
  return engine.watchPendingCount(companyId: companyId);
});

class SyncNotifier extends Notifier<SyncStatus> {
  DateTime? _lastSyncTime;
  String? _workspaceIssue;

  String? get workspaceIssue => _workspaceIssue;
  bool _isSyncing = false;
  String? _syncCompanyId;
  String? _syncUserId;
  bool _syncLatestWorkspace = false;

  @override
  SyncStatus build() {
    return SyncStatus.idle;
  }

  DateTime? get lastSyncTime => _lastSyncTime;
  bool get isSyncing => _isSyncing;
  String? get syncCompanyId => _syncCompanyId;
  String? get syncUserId => _syncUserId;

  Future<SyncResult> triggerSync({bool isAutoSync = false}) async {
    if (ref.read(isGuestSessionProvider)) {
      return SyncResult(status: SyncEngineStatus.idle);
    }
    if (_isSyncing) {
      return SyncResult(
        status: SyncEngineStatus.syncing,
        pushedCount: 0,
        pulledCount: 0,
        timestamp: DateTime.now(),
      );
    }

    final activeCompany = ref.read(activeCompanyProvider);
    final userId = ref.read(activeUserIdProvider);
    _syncCompanyId = activeCompany.id;
    _syncUserId = userId;
    _isSyncing = true;
    _workspaceIssue = null;
    state = SyncStatus.syncing;

    try {
      final engine = ref.read(syncEngineProvider);
      final trace = TimelineTask()..start('Paypr workspace sync');
      final SyncResult result;
      try {
        result = await engine.syncAll(companyId: activeCompany.id);
      } finally {
        trace.finish();
      }
      if (!ref.mounted || ref.read(activeUserIdProvider) != userId) return result;
      _workspaceIssue = result.errorMessage ?? (result.tableErrors.isNotEmpty
          ? "Some account or workspace changes could not sync." : null);
      state = result.status;
      _lastSyncTime = DateTime.now();

      // Reload persistent profile and companies from database so newly pulled companies appear immediately
      try {
        await ref.read(userProfileProvider.notifier).reloadFromDatabase();
      } catch (err) {
        debugPrint('Error reloading profile after sync: $err');
      }
      if (!ref.mounted || ref.read(activeUserIdProvider) != userId) return result;

      // Background auto-sync must operate purely in the background without
      // disrupting any active modal or triggering route/tree resets.
      final isModalOpen = QuickAddTransactionSheet.isSheetOpen;
      if (!isModalOpen && !isAutoSync) {
        ref.invalidate(userCompaniesProvider);
        ref.invalidate(activeCompanyProvider);
      }

      // Refresh ledger updates so UI immediately reflects synced changes
      ref.invalidate(businessSummaryProvider);
      ref.invalidate(ledgerUpdatesStreamProvider);

      return result;
    } catch (e) {
      debugPrint('SyncNotifier error during sync: $e');
      if (ref.mounted && ref.read(activeUserIdProvider) == userId) {
        state = SyncStatus.error;
      }
      return SyncResult(
        status: SyncEngineStatus.error,
        errorMessage: e.toString(),
        timestamp: DateTime.now(),
      );
    } finally {
      _isSyncing = false;
      if (_syncLatestWorkspace && ref.mounted) {
        _syncLatestWorkspace = false;
        unawaited(autoSyncOnAppOpen());
      }
    }
  }

  /// Automatically triggers background synchronization each time the app opens
  /// (cold start, app resume from background, or active company change).
  Future<void> autoSyncOnAppOpen() async {
    if (ref.read(isGuestSessionProvider)) return;
    final company = ref.read(activeCompanyProvider);
    final userId = ref.read(activeUserIdProvider);
    final isLoaded = ref.read(userCompaniesProvider).any((item) => item.id == company.id);
    if (!isLoaded || !company.isCloudSyncEnabled) return;
    if (_isSyncing) {
      _syncLatestWorkspace = _syncCompanyId != company.id || _syncUserId != userId;
      return;
    }
    final now = DateTime.now();
    // Debounce to prevent multiple immediate sync triggers (e.g. rapid resume or widget rebuilds)
    if (_syncCompanyId == company.id &&
        _syncUserId == userId &&
        _lastSyncTime != null &&
        now.difference(_lastSyncTime!).inSeconds < 5) {
      return;
    }
    await triggerSync(isAutoSync: true);
  }
}

final syncControllerProvider = NotifierProvider<SyncNotifier, SyncStatus>(
  SyncNotifier.new,
);

/// Provider that listens to app startup, active company changes, and lifecycle events
/// to ensure automatic synchronization is triggered whenever the app opens.
final autoSyncProvider = Provider<void>((ref) {
  // Trigger auto-sync when active company changes
  ref.listen<Company>(activeCompanyProvider, (previous, next) {
    if (previous?.id != next.id ||
        previous?.isCloudSyncEnabled != next.isCloudSyncEnabled) {
      ref.read(syncControllerProvider.notifier).autoSyncOnAppOpen();
    }
  });
  ref.listen(userCompaniesProvider, (previous, next) {
    final id = ref.read(activeCompanyProvider).id;
    if (next.any((company) => company.id == id) &&
        previous?.any((company) => company.id == id) != true) {
      ref.read(syncControllerProvider.notifier).autoSyncOnAppOpen();
    }
  });

  // Automatically trigger sync on provider initialization
  Future.microtask(() {
    if (ref.mounted) ref.read(syncControllerProvider.notifier).autoSyncOnAppOpen();
  });
});

final workspaceSyncStatusProvider = Provider<SyncStatus>((ref) {
  final status = ref.watch(syncControllerProvider);
  final company = ref.watch(activeCompanyProvider);
  final userId = ref.watch(activeUserIdProvider);
  final sync = ref.read(syncControllerProvider.notifier);
  return sync.syncCompanyId == company.id && sync.syncUserId == userId
      ? status
      : SyncStatus.idle;
});
