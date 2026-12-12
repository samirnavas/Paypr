import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_links.dart';
import '../../core/services/browser_download.dart';
import '../../core/services/expense_receipt_store.dart' show eraseCloudData;
import '../../core/services/workspace_json_export.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_surface_card.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/illustration_color_mapper.dart';
import '../../data/local/workspace_erasure.dart';
import '../../data/models/company_model.dart';
import '../../domain/models/workspace_profile_header.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/profile_provider.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';
import '../providers/workspace_appearance.dart';

final workspaceExportDownloadProvider =
    Provider<Future<Uri?> Function(String fileName, Uint8List bytes)>(
      (ref) => (fileName, bytes) async {
        if (kIsWeb) {
          downloadInBrowser(fileName, 'application/json', bytes);
          return Uri(path: fileName);
        }
        return FilePicker.saveFile(
          fileName: fileName,
          bytes: bytes,
          mimeType: 'application/json',
          dialogTitle: 'Save Paypr workspace data',
        );
      },
    );

/// Exports the active workspace as a JSON backup using [workspaceExportDownloadProvider].
Future<void> exportActiveWorkspaceJson({
  required BuildContext context,
  required WidgetRef ref,
}) async {
  final company = ref.read(activeCompanyProvider);
  final db = ref.read(appDatabaseProvider);
  final account = ref.read(activeUserIdProvider);
  final client = ref.read(supabaseClientProvider);
  final download = ref.read(workspaceExportDownloadProvider);
  final isCloud =
      !ref.read(isGuestSessionProvider) &&
      (company.ownerId == null || company.ownerId == account);
  var saving = false;
  try {
    final result = await buildWorkspaceJsonExport(
      db: db,
      account: account,
      client: client,
      shouldContinue: () =>
          context.mounted &&
          ref.read(activeUserIdProvider) == account &&
          ref.read(activeCompanyProvider).id == company.id,
      scope: [
        (
          id: company.id,
          name: company.name,
          expense: company.isExpense,
          cloud: isCloud,
          previouslyRemoved: false,
        ),
      ],
    );
    if (!context.mounted ||
        ref.read(activeUserIdProvider) != account ||
        ref.read(activeCompanyProvider).id != company.id) {
      return;
    }
    saving = true;
    final saved = await download(
      workspaceExportFileName(workspaceName: company.name),
      result.bytes,
    );
    if (!context.mounted) return;
    if (saved == null) {
      showAppFeedback(context, 'Export canceled.');
      return;
    }
    final omitted = result.omittedAttachments;
    showAppFeedback(
      context,
      omitted == 0
          ? 'Workspace data saved.'
          : 'Workspace data saved. The file lists $omitted '
                'unavailable ${omitted == 1 ? 'attachment' : 'attachments'}.',
    );
  } catch (error) {
    debugPrint('Workspace export failed (${error.runtimeType}).');
    if (context.mounted) {
      showAppFeedback(
        context,
        saving
            ? 'Could not save the file. Choose a writable location and try again.'
            : 'Could not export workspace JSON. Try again.',
        isError: true,
      );
    }
  }
}

bool _canDeleteAccount(WidgetRef ref) {
  final auth = ref.watch(authControllerProvider);
  final client = ref.watch(supabaseClientProvider);
  return auth.isAuthenticated &&
      auth.userId != null &&
      client?.auth.currentUser?.id == auth.userId;
}

class DeleteAccountSection extends ConsumerWidget {
  const DeleteAccountSection({super.key, this.margin});

  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_canDeleteAccount(ref)) {
      return const SizedBox.shrink();
    }
    final ios = AdaptiveThemeHelper.isIos(context);
    final destructive = ios
        ? CupertinoColors.destructiveRed.resolveFrom(context)
        : Theme.of(context).colorScheme.error;
    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      margin: margin,
      accentColor: destructive.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paypr Account Delete',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: destructive,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const DeleteAccountTile(),
        ],
      ),
    );
  }
}

class DeleteAccountTile extends ConsumerWidget {
  const DeleteAccountTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_canDeleteAccount(ref)) {
      return const SizedBox.shrink();
    }
    final auth = ref.watch(authControllerProvider);
    final ios = AdaptiveThemeHelper.isIos(context);
    final color = ios
        ? CupertinoColors.destructiveRed.resolveFrom(context)
        : Theme.of(context).colorScheme.error;
    void open() => Navigator.of(
      context,
      rootNavigator: true,
    ).push(createAdaptivePageRoute<void>(builder: (_) => const DeletionPage()));
    const title = 'Delete Paypr account';
    return ios
        ? CupertinoListTile(
            leading: Icon(CupertinoIcons.trash, color: color),
            title: Text(title, style: TextStyle(color: color)),
            trailing: const CupertinoListTileChevron(),
            onTap: auth.isLoading ? null : open,
          )
        : ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: color),
            title: Text(title, style: TextStyle(color: color)),
            subtitle: const Text(
              'Permanently delete your account and owned workspaces',
            ),
            onTap: auth.isLoading ? null : open,
          );
  }
}

typedef _DeletionWorkspace = ({
  String id,
  String name,
  bool expense,
  bool cloud,
  String status,
});

class DeletionPage extends ConsumerStatefulWidget {
  const DeletionPage({super.key, this.workspace});

  final Company? workspace;

  @override
  ConsumerState<DeletionPage> createState() => _DeletionPageState();
}

class _DeletionPageState extends ConsumerState<DeletionPage> {
  static const _accountPhrase = 'DELETE MY ACCOUNT';

  final _input = TextEditingController();
  late final _account = ref.read(activeUserIdProvider);
  late Future<List<_DeletionWorkspace>> _scope;
  bool _acknowledged = false;
  bool _deleting = false;
  bool _exporting = false;
  bool _cloudErased = false;
  String? _status;
  String? _downloadFeedback;

  bool get _accountDeletion => widget.workspace == null;
  bool get _busy => _deleting || _exporting;
  String get _phrase => widget.workspace?.name ?? _accountPhrase;

  @override
  void initState() {
    super.initState();
    _scope = _loadScope();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<List<_DeletionWorkspace>> _loadScope() async {
    final account = _account;
    final workspace = widget.workspace;
    if (workspace != null) {
      return [
        (
          id: workspace.id,
          name: workspace.name,
          expense: workspace.isExpense,
          cloud: !ref.read(isGuestSessionProvider),
          status: '',
        ),
      ];
    }
    final db = ref.read(appDatabaseProvider);
    final client = ref.read(supabaseClientProvider);
    if (client?.auth.currentUser?.id != account || db.userId != account) {
      throw const AuthException('Sign in again to review your account.');
    }
    final rows = await _ownedWorkspaceRows(client!, account);
    final owned = <String, _DeletionWorkspace>{};
    for (final row in rows.cast<Map>()) {
      final id = row['id'] as String;
      owned[id] = (
        id: id,
        name: row['name'] as String,
        expense: row['workspace_type'] == 'expense',
        cloud: true,
        status: switch (row['lifecycle_state']) {
          'archived' => 'Archived',
          'deleted' => 'Previously removed',
          _ => '',
        },
      );
    }
    final local =
        await (db.select(db.profiles)..where(
              (row) =>
                  row.ownerId.equals(account) & row.isDeleted.equals(false),
            ))
            .get();
    for (final row in local) {
      owned.putIfAbsent(
        row.id,
        () => (
          id: row.id,
          name: row.name,
          expense: row.profileType == 'expense',
          cloud: false,
          status: 'On this device',
        ),
      );
    }
    return owned.values.toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> _ownedWorkspaceRows(
    SupabaseClient client,
    String account,
  ) async {
    try {
      final rows = await client
          .rpc<List<dynamic>>('ledgerpulse_deletion_workspaces')
          .timeout(const Duration(seconds: 20));
      return rows.cast<Map<String, dynamic>>();
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202') rethrow;
    }

    final rows = <Map<String, dynamic>>[];
    const pageSize = 100;
    for (var offset = 0; ; offset += pageSize) {
      if (client.auth.currentUser?.id != account) {
        throw const AuthException('The account changed.');
      }
      final page = await client
          .from('workspaces')
          .select('id,name,workspace_type,lifecycle_state')
          .eq('owner_user_id', account)
          .order('id')
          .range(offset, offset + pageSize - 1)
          .timeout(const Duration(seconds: 20));
      rows.addAll(page);
      if (page.length < pageSize) return rows;
    }
  }

  void _reloadScope() {
    _input.clear();
    setState(() {
      _acknowledged = false;
      _status = null;
      _downloadFeedback = null;
      _scope = _loadScope();
    });
  }

  Future<void> _delete(List<_DeletionWorkspace> scope) async {
    if (_busy ||
        _input.text != _phrase ||
        (_accountDeletion && !_acknowledged)) {
      return;
    }
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    setState(() {
      _deleting = true;
      _status = null;
    });
    try {
      if (_accountDeletion) {
        final client = ref.read(supabaseClientProvider);
        final db = ref.read(appDatabaseProvider);
        final auth = ref.read(authControllerProvider.notifier);
        final session = ref.read(profileSessionProvider.notifier);
        final prefs = ref.read(sharedPreferencesProvider);
        final sync = ref.read(syncEngineProvider);
        if (db.userId != _account) {
          throw const AuthException('The account changed.');
        }
        if (!_cloudErased && client?.auth.currentUser?.id != _account) {
          throw const AuthException('Sign in again to delete this account.');
        }
        if (!_cloudErased) {
          await eraseCloudData(
            client!,
            _account,
            _input.text,
            reviewedWorkspaceIds: [
              for (final entry in scope)
                if (entry.cloud) entry.id,
            ],
            beforeFinalizing: () async {
              sync.dispose();
              await eraseLocalAccount(db);
              for (final key in prefs?.getKeys() ?? const <String>{}) {
                if (key.startsWith('workspace_appearance.$_account.') ||
                    key.startsWith('dashboard_setup_${_account}_') ||
                    key == activeWorkspacePreferenceKey(_account) ||
                    key == 'last_active_company_id_$_account' ||
                    key == firstUseWorkspacePreferenceKey(_account)) {
                  await prefs?.remove(key);
                }
              }
            },
          );
        }
        _cloudErased = true;
        if (mounted && ref.read(activeUserIdProvider) == _account) {
          await auth.logout();
          if (mounted) session.logout();
        }
        if (navigator.mounted && route?.isCurrent == true) {
          navigator.popUntil((item) => item.isFirst);
        }
      } else {
        if (ref.read(activeUserIdProvider) != _account) {
          throw const AuthException('The account changed.');
        }
        final success = await ref
            .read(companyControllerProvider.notifier)
            .deleteCompany(widget.workspace!.id, confirmation: _input.text);
        if (!success) {
          throw StateError('The workspace name or availability changed.');
        }
        if (navigator.mounted && route?.isCurrent == true) navigator.pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _status = _cloudErased
            ? 'Your cloud account was deleted. Try again to finish signing out.'
            : _errorMessage(error),
      );
      if (_accountDeletion &&
          error is PostgrestException &&
          error.code == '40001') {
        _reloadScope();
        setState(
          () => _status =
              'Your owned workspaces changed. Review the updated list and confirm again.',
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  String _errorMessage(Object error) {
    if (error is PostgrestException && error.code == 'PGRST202') {
      return 'Deletion is unavailable until the server update is installed.';
    }
    if ((error is AuthException && error is! AuthRetryableFetchException) ||
        (error is PostgrestException &&
            (error.message == 'authentication required' ||
                const {'PGRST301', 'PGRST303'}.contains(error.code)))) {
      return 'Your session could not be verified. Sign in again and retry.';
    }
    if (error is PostgrestException && error.code == '55000') {
      return 'Account deletion is already in progress. Open Delete Paypr account to finish it.';
    }
    if (error is PostgrestException && error.code == '22023') {
      return 'The workspace name changed. Open deletion again to review the current name.';
    }
    return 'Deletion could not be confirmed. Check your connection and retry. A request already started may still need cleanup.';
  }

  Future<void> _export(List<_DeletionWorkspace> scope) async {
    if (_busy) return;
    setState(() {
      _exporting = true;
      _status = null;
      _downloadFeedback = null;
    });
    final db = ref.read(appDatabaseProvider);
    final client = ref.read(supabaseClientProvider);
    final download = ref.read(workspaceExportDownloadProvider);
    var saving = false;
    try {
      final result = await buildWorkspaceJsonExport(
        db: db,
        account: _account,
        client: client,
        shouldContinue: () =>
            mounted && ref.read(activeUserIdProvider) == _account,
        scope: [
          for (final entry in scope)
            (
              id: entry.id,
              name: entry.name,
              expense: entry.expense,
              cloud: entry.cloud,
              previouslyRemoved: entry.status == 'Previously removed',
            ),
        ],
      );
      if (!mounted || ref.read(activeUserIdProvider) != _account) return;
      saving = true;
      final saved = await download(
        workspaceExportFileName(workspaceName: widget.workspace?.name),
        result.bytes,
      );
      if (mounted) {
        final omittedAttachments = result.omittedAttachments;
        setState(
          () => _downloadFeedback = saved == null
              ? 'Download canceled.'
              : omittedAttachments == 0
              ? 'Workspace data saved.'
              : 'Workspace data saved. The file lists $omittedAttachments '
                    'unavailable ${omittedAttachments == 1 ? 'attachment' : 'attachments'}.',
        );
      }
    } catch (error) {
      debugPrint('Workspace export failed (${error.runtimeType}).');
      if (mounted) {
        setState(
          () => _downloadFeedback = saving
              ? 'Could not save the file. Choose a writable location and try again.'
              : 'Could not prepare the workspace data. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = AdaptiveThemeHelper.isIos(context);
    final colors = Theme.of(context).colorScheme;
    final destructive = ios
        ? CupertinoColors.destructiveRed.resolveFrom(context)
        : colors.error;
    final session = ref.watch(profileSessionProvider);
    final role = session is ActiveProfileReadySessionState
        ? session.availableProfiles
              .where((item) => item.id == widget.workspace?.id)
              .firstOrNull
              ?.role
        : null;
    final ownerId = widget.workspace?.ownerId;
    final guest = ref.watch(isGuestSessionProvider);
    final canDelete =
        ref.watch(activeUserIdProvider) == _account &&
        (role == null || role == ProfileRole.owner) &&
        (ownerId == null || ownerId == _account);
    final title = _accountDeletion
        ? 'Delete Paypr account'
        : 'Delete workspace';
    return PopScope(
      canPop: !_busy,
      child: AdaptiveScaffold(
        title: title,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: FutureBuilder<List<_DeletionWorkspace>>(
              future: _scope,
              builder: (context, snapshot) {
                final scope = snapshot.connectionState == ConnectionState.done
                    ? snapshot.data
                    : null;
                final items = <Widget>[
                  AdaptiveSurfaceCard(
                    accentColor: destructive,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: ExcludeSemantics(
                            child: SvgPicture.asset(
                              'assets/icons/workspace_delete.svg',
                              height: 76,
                              colorMapper: IllustrationColorMapper(colors),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Semantics(
                          header: true,
                          child: Text(
                            'Deletion is permanent',
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(color: destructive),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _accountDeletion
                              ? 'Deleting your Paypr account permanently deletes all workspaces you own and their associated financial records. This cannot be undone.'
                              : 'Deleting this workspace permanently removes its records and files for everyone who has access. This cannot be undone. Your account and other workspaces stay available.',
                        ),
                      ],
                    ),
                  ),
                  if (scope != null) ...[
                    if (_accountDeletion)
                      _heading('Owned workspaces (${scope.length})'),
                    if (scope.isEmpty)
                      const Text('There are no owned workspaces to delete.'),
                    for (final entry in scope) _workspaceRow(entry, ios),
                    _heading('Data that will be deleted'),
                    Text(
                      _accountDeletion || widget.workspace!.isExpense
                          ? 'Transactions, wallets, budgets, categories, recurring rules, receipts, attachments and workspace preferences.'
                          : 'Ledger entries, accounts, parties, inventory, vouchers, journals, receipts, attachments and workspace preferences.',
                    ),
                    Text(
                      guest
                          ? 'This guest workspace is stored on this device. You can delete it offline.'
                          : 'This removes data from the live Paypr service and clears this device’s workspace records.',
                    ),
                    if (_accountDeletion) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'Business ledgers, account preferences and your Paypr sign-in will also be removed. Workspaces others own stay with their owners. Registering again with the same email starts a new account with no deleted data.',
                      ),
                    ],
                    if (canDelete && scope.isNotEmpty)
                      _action(
                        ios,
                        _accountDeletion
                            ? 'Download all workspace data'
                            : 'Download workspace data',
                        _busy || _cloudErased ? null : () => _export(scope),
                      ),
                    if (_exporting)
                      Semantics(
                        liveRegion: true,
                        child: const Text('Preparing download…'),
                      ),
                    if (_downloadFeedback case final String message)
                      Semantics(liveRegion: true, child: Text(message)),
                  ] else if (snapshot.hasError) ...[
                    const Text(
                      'Could not verify your owned workspaces. Check your connection and sign-in, then retry.',
                    ),
                    _action(ios, 'Retry', _reloadScope),
                  ] else
                    Center(
                      child: ios
                          ? const CupertinoActivityIndicator()
                          : const CircularProgressIndicator(),
                    ),
                  if (_accountDeletion) ...[
                    _heading('Privacy and retention'),
                    const Text(
                      'Deletion removes records and files from the live Paypr service. Paypr retains workspace IDs to prevent old sync requests from recreating them. Backups and records kept for legal or security purposes may follow different retention periods. Offline devices may still contain cached copies. You control copies you exported.',
                    ),
                    for (final (label, uri) in [
                      ('Privacy Policy', AppLinks.privacyPolicyUri),
                      ('Terms of Service', AppLinks.termsOfServiceUri),
                      ('Account Deletion Policy', AppLinks.accountDeletionUri),
                    ])
                      if (uri != null)
                        _action(
                          ios,
                          label,
                          _busy
                              ? null
                              : () async {
                                  try {
                                    if (await launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    )) {
                                      return;
                                    }
                                  } catch (_) {
                                    // Report an unavailable browser or URL on the page.
                                  }
                                  if (mounted) {
                                    setState(
                                      () => _status = 'Could not open $label.',
                                    );
                                  }
                                },
                        ),
                  ],
                  if (!canDelete)
                    const Text(
                      'Only the owner can delete a workspace. Leaving a shared workspace removes your access and preserves its records for other members.',
                    )
                  else if (scope != null) ...[
                    _heading('Confirm deletion'),
                    if (_accountDeletion)
                      if (ios)
                        MergeSemantics(
                          child: Row(
                            children: [
                              CupertinoCheckbox(
                                value: _acknowledged,
                                onChanged: _busy ? null : _acknowledge,
                              ),
                              Expanded(
                                child: GestureDetector(
                                  onTap: _busy
                                      ? null
                                      : () => _acknowledge(!_acknowledged),
                                  child: const Text(
                                    'I understand that all my owned workspaces and their records will be permanently deleted.',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'I understand that all my owned workspaces and their records will be permanently deleted.',
                          ),
                          value: _acknowledged,
                          onChanged: _busy ? null : _acknowledge,
                        ),
                    Text(
                      _accountDeletion
                          ? 'Type $_phrase to confirm.'
                          : 'Type the exact workspace name to confirm.',
                    ),
                    const SizedBox(height: 8),
                    if (ios)
                      Semantics(
                        label: 'Deletion confirmation',
                        child: CupertinoTextField(
                          controller: _input,
                          enabled: !_busy,
                          autocorrect: false,
                          enableSuggestions: false,
                          placeholder: _phrase,
                          onChanged: (_) => setState(() {}),
                        ),
                      )
                    else
                      TextField(
                        controller: _input,
                        enabled: !_busy,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: 'Deletion confirmation',
                          hintText: _phrase,
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    const SizedBox(height: 12),
                    _action(
                      ios,
                      _deleting
                          ? 'Deleting…'
                          : _accountDeletion
                          ? 'Delete account permanently'
                          : 'Delete workspace permanently',
                      !_busy &&
                              _input.text == _phrase &&
                              (!_accountDeletion || _acknowledged)
                          ? () => _delete(scope)
                          : null,
                      destructive: destructive,
                    ),
                  ],
                  if (_status case final String message)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: TextStyle(color: destructive),
                      ),
                    ),
                ];
                return ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [
                    for (final item in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: item,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _acknowledge(bool? value) =>
      setState(() => _acknowledged = value ?? false);

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    ),
  );

  Widget _workspaceRow(_DeletionWorkspace workspace, bool ios) {
    final appearance = ref.watch(
      workspaceAppearanceProvider((_account, workspace.id)),
    );
    final accent = appearance?.color.resolve(Theme.of(context).colorScheme);
    final icon =
        appearance?.profileIcon?.icon ??
        (workspace.expense
            ? (ios
                  ? CupertinoIcons.money_dollar_circle
                  : Icons.account_balance_wallet_outlined)
            : (ios ? CupertinoIcons.building_2_fill : Icons.business_outlined));
    final type = workspace.expense
        ? 'Personal Expense Tracker'
        : 'Business Ledger';
    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: accent?.$1,
            child: Icon(icon, color: accent?.$2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  workspace.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  workspace.status.isEmpty
                      ? type
                      : '$type · ${workspace.status}',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _action(
    bool ios,
    String label,
    VoidCallback? callback, {
    Color? destructive,
  }) {
    if (ios) {
      return destructive == null
          ? CupertinoButton(
              onPressed: callback,
              child: Text(label, textAlign: TextAlign.center),
            )
          : CupertinoButton(
              color: destructive,
              onPressed: callback,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(color: CupertinoColors.white),
              ),
            );
    }
    return destructive == null
        ? OutlinedButton(
            onPressed: callback,
            child: Text(label, textAlign: TextAlign.center),
          )
        : FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: destructive,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: callback,
            child: Text(label, textAlign: TextAlign.center),
          );
  }
}
