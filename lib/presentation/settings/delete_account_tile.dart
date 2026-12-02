import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/services/expense_receipt_store.dart';
import '../../data/models/company_model.dart';
import '../providers/auth_providers.dart';
import '../providers/profile_session_controller.dart';

class DeleteAccountTile extends ConsumerWidget {
  const DeleteAccountTile({super.key, required this.workspace});

  final Company workspace;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final client = ref.watch(supabaseClientProvider);
    final userId = auth.userId;
    if (workspace.name.trim().isEmpty ||
        !auth.isAuthenticated ||
        userId == null ||
        client == null ||
        client.auth.currentUser?.id != userId) {
      return const SizedBox.shrink();
    }

    final error = AdaptiveThemeHelper.isIos(context)
        ? CupertinoColors.destructiveRed.resolveFrom(context)
        : Theme.of(context).colorScheme.error;
    return ListTile(
      leading: Icon(Icons.delete_forever_outlined, color: error),
      title: Text('Delete Paypr account', style: TextStyle(color: error)),
      subtitle: const Text(
        'Permanently delete your account and owned workspaces',
      ),
      onTap: auth.isLoading
          ? null
          : () => _confirmDeletion(context, ref, client, userId),
    );
  }

  Future<void> _confirmDeletion(
    BuildContext context,
    WidgetRef ref,
    SupabaseClient client,
    String userId,
  ) async {
    final auth = ref.read(authControllerProvider.notifier);
    final profileSession = ref.read(profileSessionProvider.notifier);
    final navigator = Navigator.of(context, rootNavigator: true);
    var confirmation = '';
    var deleting = false;
    String? error;

    final deleted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final colors = Theme.of(context).colorScheme;
          return PopScope(
            canPop: !deleting,
            child: AlertDialog(
              title: const Text('Delete Paypr account?'),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'This permanently deletes your Paypr sign-in and all workspaces you own, including their synced records.',
                  ),
                  const SizedBox(height: 16),
                  Text('Type “${workspace.name}” to confirm.'),
                  const SizedBox(height: 8),
                  TextField(
                    enabled: !deleting,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'Workspace name',
                      errorText: error,
                      errorMaxLines: 3,
                    ),
                    onChanged: (value) => setDialogState(() {
                      confirmation = value;
                      error = null;
                    }),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: deleting
                      ? null
                      : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  ),
                  onPressed: deleting || confirmation != workspace.name
                      ? null
                      : () async {
                          setDialogState(() {
                            deleting = true;
                            error = null;
                          });
                          try {
                            if (client.auth.currentUser?.id != userId) {
                              throw StateError('The account changed.');
                            }
                            final owned = await client
                                .from('workspaces')
                                .select('id')
                                .eq('owner_user_id', userId)
                                .timeout(const Duration(seconds: 20));
                            final workspaceIds = (owned as List)
                                .map((row) => row['id']?.toString())
                                .whereType<String>()
                                .toList();
                            await purgeOwnedWorkspaceReceipts(
                              client,
                              userId,
                              workspaceIds,
                            );
                            await client.rpc(
                              'ledgerpulse_delete_account',
                              params: {
                                'p_workspace': workspace.id,
                                'p_confirmation': confirmation,
                              },
                            );
                          } catch (failure) {
                            if (!context.mounted) return;
                            setDialogState(() {
                              deleting = false;
                              error =
                                  failure is PostgrestException &&
                                      failure.code == '22023'
                                  ? 'The workspace name could not be verified. Sync your workspace and try again.'
                                  : 'Could not complete deletion. Please try again.';
                            });
                            return;
                          }
                          if (context.mounted) {
                            Navigator.pop(dialogContext, true);
                          }
                        },
                  child: Text(deleting ? 'Deleting…' : 'Delete account'),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (deleted != true) return;
    await auth.logout();
    profileSession.logout();
    if (navigator.mounted) navigator.popUntil((route) => route.isFirst);
  }
}
