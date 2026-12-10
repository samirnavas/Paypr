import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/models/rbac_model.dart';
import '../../data/security/workspace_membership_service.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';

final workspaceMembersProvider =
    FutureProvider.family<List<WorkspaceMember>, String>((ref, workspaceId) async {
  final db = ref.watch(appDatabaseProvider);
  SupabaseClient? sb;
  try {
    sb = Supabase.instance.client;
  } catch (_) {}
  return WorkspaceMembershipService(db, supabase: sb).listMembers(workspaceId);
});

class TeamPermissionsScreen extends ConsumerWidget {
  const TeamPermissionsScreen({super.key});

  Future<void> _showAddMemberDialog(
    BuildContext context,
    WidgetRef ref,
    String workspaceId,
    Role actorRole,
    String actorUserId,
  ) async {
    final userCtrl = TextEditingController();
    String selectedRole = 'accountant';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Team Member'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: userCtrl,
                decoration: const InputDecoration(
                  labelText: 'User ID (UUID)',
                  hintText: 'Paste member account UUID',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: selectedRole,
                decoration: const InputDecoration(labelText: 'Role'),
                items: WorkspaceMembershipService.assignableRoles.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDialogState(() => selectedRole = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true && userCtrl.text.trim().isNotEmpty) {
      final db = ref.read(appDatabaseProvider);
      await WorkspaceMembershipService(db).addOrUpdateMember(
        workspaceId: workspaceId,
        targetUserId: userCtrl.text.trim(),
        role: selectedRole,
        actorRole: actorRole,
        actorUserId: actorUserId,
      );
      ref.invalidate(workspaceMembersProvider(workspaceId));
    }
    userCtrl.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final company = ref.watch(activeCompanyProvider);
    final role = ref.watch(activeUserRoleProvider);
    final userId = ref.watch(activeUserIdProvider);
    final canManageUsers = ref.watch(rbacPermissionProvider(UserAction.manageUsersAndRoles));
    final membersAsync = ref.watch(workspaceMembersProvider(company.id));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Team & Permissions'),
        actions: [
          if (canManageUsers)
            IconButton(
              icon: const Icon(Icons.person_add_alt_1_outlined),
              tooltip: 'Add Member',
              onPressed: () => _showAddMemberDialog(
                context,
                ref,
                company.id,
                role,
                userId,
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: Text('Your Role: ${role.name.toUpperCase()}'),
              subtitle: Text('Workspace: ${company.name}'),
            ),
          ),
          const SizedBox(height: 12),
          membersAsync.when(
            data: (members) {
              if (members.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No additional members configured.'),
                );
              }
              return Column(
                children: members.map((m) {
                  return Card(
                    child: ListTile(
                      leading: CircleAvatar(
                        child: Text(m.role.substring(0, 1).toUpperCase()),
                      ),
                      title: Text(m.userId),
                      subtitle: Text('Role: ${m.role.toUpperCase()}'),
                      trailing: m.isOwner
                          ? const Chip(label: Text('Owner'))
                          : (canManageUsers
                              ? PopupMenuButton<String>(
                                  onSelected: (action) async {
                                    final svc = WorkspaceMembershipService(
                                        ref.read(appDatabaseProvider));
                                    if (action == 'revoke') {
                                      await svc.revokeMember(
                                        workspaceId: company.id,
                                        targetUserId: m.userId,
                                        actorRole: role,
                                        actorUserId: userId,
                                      );
                                    } else {
                                      await svc.addOrUpdateMember(
                                        workspaceId: company.id,
                                        targetUserId: m.userId,
                                        role: action,
                                        actorRole: role,
                                        actorUserId: userId,
                                      );
                                    }
                                    ref.invalidate(
                                        workspaceMembersProvider(company.id));
                                  },
                                  itemBuilder: (_) => [
                                    ...WorkspaceMembershipService
                                        .assignableRoles.entries
                                        .map((e) => PopupMenuItem(
                                              value: e.key,
                                              child: Text('Set ${e.value}'),
                                            )),
                                    const PopupMenuDivider(),
                                    const PopupMenuItem(
                                      value: 'revoke',
                                      child: Text('Revoke Access',
                                          style: TextStyle(color: Colors.red)),
                                    ),
                                  ],
                                )
                              : null),
                    ),
                  );
                }).toList(),
              );
            },
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => Text('Error loading team: $e'),
          ),
        ],
      ),
    );
  }
}
