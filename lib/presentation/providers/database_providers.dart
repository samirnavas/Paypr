import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/network/drift_workspace_replica.dart';
import '../../core/network/sync_engine.dart';
import '../../core/network/workspace_sync_engine.dart';
import '../../core/services/expense_receipt_store.dart';
import '../../data/local/database.dart';
import '../../data/local/guest_workspace_transfer.dart';
import 'auth_providers.dart';

/// Reactively resolves the active user ID for database partitioning.
/// Emits the authenticated Supabase user UUID if authenticated,
/// a local guest UUID, or 'usr_default' while signed out.
final activeUserIdProvider = Provider<String>((ref) {
  final authState = ref.watch(authControllerProvider);
  if (authState.isAuthenticated &&
      authState.userId != null &&
      authState.userId!.isNotEmpty) {
    return authState.userId!;
  }
  final guest = ref.watch(guestSessionProvider);
  if (guest != null && guest.accountId == null) return guest.id;
  // Secondary fallback: inspect authRepositoryProvider (e.g. for mocked unit tests or initial sync)
  final authRepo = ref.watch(authRepositoryProvider);
  if (authRepo.isAuthenticated &&
      authRepo.currentUserId != null &&
      authRepo.currentUserId!.isNotEmpty) {
    return authRepo.currentUserId!;
  }
  return 'usr_default';
});

/// Reactive Drift database provider scoped to the active user session.
/// Automatically closes the database on user logout or account switch,
/// and rebinds all dependent repositories and sync engines.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final uid = ref.watch(activeUserIdProvider);
  final db = AppDatabase(null, uid);
  ref.onDispose(() {
    try {
      db.close();
    } catch (e) {
      debugPrint('AppDatabase: Error closing database for $uid: $e');
    }
  });
  return db;
});

/// Reactive SyncEngine provider scoped to the active user's Drift database.
final syncEngineProvider = Provider<SyncEngine>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final uid = ref.watch(activeUserIdProvider);
  final guest = ref.watch(isGuestSessionProvider);
  final client = guest ? null : _configuredClient();
  final engine = SyncEngine(
    db: db,
    activeUserId: uid,
    localOnly: guest,
    gateway: client == null
        ? null
        : SupabaseGateway(client, usePersonalAccounts: true),
    workspaceSync: client == null
        ? null
        : WorkspaceSyncEngine(
            db: db,
            gateway: SupabaseWorkspaceCommandGateway(client),
            replica: DriftWorkspaceReplica(db),
            prepareWrite: (workspace, command) async {
              final fields = command['fields'];
              if (fields is! Map || fields['receipt_object_key'] is! String) {
                return;
              }
              final key = fields['receipt_object_key'] as String;
              if (!key.startsWith('workspaces/$workspace/')) {
                throw StateError('Receipt belongs to another workspace.');
              }
              final source = await guestReceiptSourceFor(db, workspace, key);
              if (source != null) {
                await uploadExpenseReceipt(client, uid, key, source);
              }
            },
          ),
  );
  if (client != null && uid != 'usr_default') engine.startUploadingEdits();
  ref.onDispose(() {
    try {
      engine.dispose();
    } catch (e) {
      debugPrint('SyncEngine: Error disposing sync engine: $e');
    }
  });
  return engine;
});

SupabaseClient? _configuredClient() {
  try {
    return Supabase.instance.client;
  } catch (_) {
    return null;
  }
}
