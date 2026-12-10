import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/workspace_backup_service.dart';
import '../../data/models/rbac_model.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';
import 'delete_account_tile.dart';

class BackupRestoreScreen extends ConsumerStatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  ConsumerState<BackupRestoreScreen> createState() =>
      _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends ConsumerState<BackupRestoreScreen> {
  String? _selectedJson;
  BackupValidationResult? _validation;
  bool _busy = false;

  Future<void> _pickAndValidate() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    final bytes = await file.readAsBytes();
    final raw = utf8.decode(bytes, allowMalformed: true);

    final company = ref.read(activeCompanyProvider);
    final svc = WorkspaceBackupService(ref.read(appDatabaseProvider));
    final validation = svc.validateBackupJson(
      raw,
      expectedWorkspaceId: company.id,
      expectedWorkspaceType: company.isLedger ? 'ledger' : 'expense',
    );
    setState(() {
      _selectedJson = raw;
      _validation = validation;
    });
  }

  Future<void> _restore() async {
    if (_selectedJson == null || _validation == null || !_validation!.isValid) {
      return;
    }
    setState(() => _busy = true);
    try {
      final company = ref.read(activeCompanyProvider);
      final svc = WorkspaceBackupService(ref.read(appDatabaseProvider));
      final res = await svc.restoreWorkspaceBackup(
        _selectedJson!,
        actorRole: ref.read(activeUserRoleProvider),
        actorUserId: ref.read(activeUserIdProvider),
        targetWorkspaceId: company.id,
      );
      ref.invalidate(companiesProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Restored ${res.restoredEntityCount} record(s) and ${res.restoredAttachmentCount} attachment(s).',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Restore failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final canRestore =
        ref.watch(rbacPermissionProvider(UserAction.editCompanySettings));

    return Scaffold(
      appBar: AppBar(title: const Text('Workspace Backup & Restore')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.download_outlined),
              title: Text('Export ${company.name} Backup (JSON)'),
              subtitle: const Text(
                'Includes workspace records, cloud snapshot, and receipt attachments.',
              ),
              trailing: FilledButton(
                onPressed: () =>
                    exportActiveWorkspaceJson(context: context, ref: ref),
                child: const Text('Export'),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Validate & Restore Workspace Backup',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Select a workspace-scoped JSON backup file. Validation checks schema version, domain boundaries, and double-entry balance before restoring.',
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    children: [
                      OutlinedButton.icon(
                        onPressed: canRestore ? _pickAndValidate : null,
                        icon: const Icon(Icons.folder_open),
                        label: const Text('Select & Validate Backup'),
                      ),
                      if (_validation != null && _validation!.isValid && canRestore)
                        FilledButton.icon(
                          onPressed: _busy ? null : _restore,
                          icon: const Icon(Icons.restore),
                          label: Text(_busy ? 'Restoring...' : 'Restore Now'),
                        ),
                    ],
                  ),
                  if (_validation != null) ...[
                    const Divider(height: 24),
                    Row(
                      children: [
                        Icon(
                          _validation!.isValid
                              ? Icons.check_circle
                              : Icons.error,
                          color:
                              _validation!.isValid ? Colors.green : Colors.red,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _validation!.isValid
                              ? 'Backup Valid (${_validation!.workspaceCount} workspace)'
                              : 'Validation Failed',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    if (_validation!.errors.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      for (final err in _validation!.errors)
                        Text('• $err', style: const TextStyle(color: Colors.red)),
                    ],
                    if (_validation!.entityCounts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: _validation!.entityCounts.entries
                            .map((e) => Chip(label: Text('${e.key}: ${e.value}')))
                            .toList(),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
