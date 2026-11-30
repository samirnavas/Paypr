import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/database.dart';
import '../../data/local/guest_workspace_transfer.dart';
import 'auth_providers.dart';
import 'database_providers.dart';
import 'expense_providers.dart';
import 'workspace_appearance.dart';

typedef GuestTransferProgress = ({int completed, int total, bool failed});

final guestTransferSourceProvider = Provider<AppDatabase Function(String)>(
  (ref) =>
      (id) => AppDatabase(null, id),
);

final guestTransferProvider =
    NotifierProvider<GuestTransferController, GuestTransferProgress?>(
      GuestTransferController.new,
    );

class GuestTransferController extends Notifier<GuestTransferProgress?> {
  String? _account;
  String? _guest;
  List<String> _workspaces = [];
  Object? _upload;

  bool isPendingWorkspace(String workspace) =>
      _guest != null && _workspaces.contains(workspace);

  @override
  GuestTransferProgress? build() {
    _account = ref.watch(activeUserIdProvider);
    _guest = null;
    _workspaces = [];
    _upload = null;
    return null;
  }

  Future<void> prepare(String account) async {
    final guest = ref.read(guestSessionProvider);
    if (guest == null ||
        guest.id == account ||
        (guest.accountId != null && guest.accountId != account)) {
      return;
    }
    final auth = ref.read(authControllerProvider);
    final sync = ref.read(syncEngineProvider).workspaceSync;
    if (!auth.isAuthenticated || sync?.gateway.session?.userId != account) {
      throw StateError('Sign in again to continue transferring guest data.');
    }

    await ref.read(guestSessionProvider.notifier).bind(guest.id, account);
    if (!_isCurrent(account)) return;
    final destination = ref.read(appDatabaseProvider);
    final source = ref.read(guestTransferSourceProvider)(guest.id);
    final List<String> workspaces;
    try {
      workspaces = await GuestWorkspaceTransfer(
        source,
        destination,
        sync!,
      ).stage(name: auth.userName, email: auth.email, phone: auth.phoneNumber);
    } finally {
      await source.close();
    }
    if (!_isCurrent(account)) return;
    final prefs = ref.read(sharedPreferencesProvider);
    for (final workspace in workspaces) {
      final from = dashboardSetupPreferenceKey(guest.id, workspace);
      final to = dashboardSetupPreferenceKey(account, workspace);
      final saved = prefs?.getBool(from);
      if (saved != null && prefs?.containsKey(to) == false) {
        if (!await prefs!.setBool(to, saved)) {
          throw StateError('Could not copy the dashboard preference.');
        }
      }
      final appearanceFrom = workspaceAppearanceKey(guest.id, workspace);
      final appearanceTo = workspaceAppearanceKey(account, workspace);
      final appearance = prefs?.getStringList(appearanceFrom);
      if (appearance != null && prefs?.containsKey(appearanceTo) == false) {
        if (!await prefs!.setStringList(appearanceTo, appearance)) {
          throw StateError('Could not copy the workspace appearance.');
        }
      }
    }
    if (!_isCurrent(account)) return;
    _guest = guest.id;
    _workspaces = workspaces;
    unawaited(resume());
  }

  Future<void> resume() async {
    final account = _account;
    final guest = _guest;
    if (account == null || guest == null || _upload != null) return;
    final attempt = Object();
    _upload = attempt;
    final engine = ref.read(syncEngineProvider);
    final workspaces = _workspaces;
    var completed = 0;
    state = (completed: completed, total: workspaces.length, failed: false);
    try {
      for (final workspace in workspaces) {
        if (!_isCurrent(account)) return;
        await engine.syncAll(companyId: workspace);
        if (!_isCurrent(account)) return;
        await engine.workspaceSync!.finishGuestTransfer(workspace, guest);
        if (!_isCurrent(account)) return;
        completed++;
        if (completed < workspaces.length) {
          state = (
            completed: completed,
            total: workspaces.length,
            failed: false,
          );
        }
      }
      await ref.read(guestSessionProvider.notifier).finish(guest, account);
      if (!_isCurrent(account)) return;
      _guest = null;
      state = workspaces.isEmpty
          ? null
          : (completed: completed, total: workspaces.length, failed: false);
    } catch (error) {
      debugPrint('Guest transfer paused: ${error.runtimeType}');
      if (_isCurrent(account)) {
        state = (completed: completed, total: workspaces.length, failed: true);
      }
    } finally {
      if (identical(_upload, attempt)) _upload = null;
    }
  }

  bool _isCurrent(String account) =>
      ref.mounted && ref.read(activeUserIdProvider) == account;
}
