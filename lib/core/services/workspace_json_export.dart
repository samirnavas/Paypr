import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/local/database.dart';
import '../../data/local/workspace_erasure.dart';
import '../network/workspace_sync_engine.dart'
    show SupabaseWorkspaceCommandGateway;
import 'expense_receipt_store.dart';

typedef WorkspaceExportTarget = ({
  String id,
  String name,
  bool expense,
  bool cloud,
  bool previouslyRemoved,
});

typedef WorkspaceJsonExportResult = ({
  Uint8List bytes,
  int omittedAttachments,
});

/// Returns the default download file name for a workspace or account export.
String workspaceExportFileName({String? workspaceName}) {
  if (workspaceName == null) return 'paypr-workspaces.json';
  final sanitized = workspaceName
      .trim()
      .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  return sanitized.isEmpty
      ? 'paypr_workspace.json'
      : 'paypr_$sanitized.json';
}

/// Builds the JSON export bundle for one or more workspaces.
Future<WorkspaceJsonExportResult> buildWorkspaceJsonExport({
  required AppDatabase db,
  required String account,
  required List<WorkspaceExportTarget> scope,
  SupabaseClient? client,
  bool Function()? shouldContinue,
}) async {
  if (db.userId != account) {
    throw const AuthException('The account changed.');
  }
  final workspaces = <Map<String, Object?>>[];
  var omittedAttachments = 0;

  for (final entry in scope) {
    if (shouldContinue != null && !shouldContinue()) {
      throw StateError('Export aborted.');
    }
    final local = await readWorkspaceExport(db, entry.id);
    final attachments = <String, String>{};
    final unavailable = <String>{};
    final cloudReferences = <String>{};

    for (final source in workspaceReceiptSources(local)) {
      if (source.startsWith(cloudExpenseReceiptPrefix)) {
        cloudReferences.add(source.substring(cloudExpenseReceiptPrefix.length));
      } else {
        try {
          attachments[source] = base64Encode(
            await readLocalExpenseReceipt(source),
          );
        } on FileSystemException {
          unavailable.add(source);
        } on FormatException {
          unavailable.add(source);
        } on ArgumentError {
          unavailable.add(source);
        } on StateError {
          unavailable.add(source);
        }
      }
    }

    Map<String, dynamic>? cloud;
    if (entry.cloud) {
      if (client?.auth.currentUser?.id != account) {
        throw const AuthException('The account changed.');
      }
      cloud = await _readCloudExport(
        client: client!,
        account: account,
        workspace: entry,
        local: local,
      );
      if (cloud != null) {
        final files = await exportCloudWorkspaceFiles(
          client,
          account,
          entry.id,
        );
        attachments.addAll(files.files);
        cloudReferences.addAll(files.unavailable);
        final tables = cloud['tables'] as Map<String, dynamic>;
        for (final rows in tables.values.cast<List>()) {
          for (final row in rows.cast<Map>()) {
            for (final column in [
              'receipt_object_key',
              'logo_object_key',
              'signature_object_key',
            ]) {
              if (row[column] case final String key) {
                cloudReferences.add(key);
              }
            }
          }
        }
      }
    }

    for (final key in cloudReferences) {
      if (!attachments.containsKey(key)) unavailable.add(key);
    }
    omittedAttachments += unavailable.length;
    workspaces.add({
      'id': entry.id,
      'name': entry.name,
      'type': entry.expense ? 'expense' : 'ledger',
      'device_records': local,
      'cloud_snapshot': cloud,
      'attachments_base64': attachments,
      if (unavailable.isNotEmpty)
        'unavailable_attachments': unavailable.toList(),
    });
  }

  final bytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format_version': 1,
        'exported_at': DateTime.now().toUtc().toIso8601String(),
        'workspaces': workspaces,
      }),
    ),
  );
  return (bytes: bytes, omittedAttachments: omittedAttachments);
}

Future<Map<String, dynamic>?> _readCloudExport({
  required SupabaseClient client,
  required String account,
  required WorkspaceExportTarget workspace,
  required Map<String, List<Map<String, Object?>>> local,
}) async {
  Map<String, dynamic> snapshot;
  try {
    try {
      snapshot = await client
          .rpc<Map<String, dynamic>>(
            'ledgerpulse_export_workspace',
            params: {'p_workspace': workspace.id},
          )
          .timeout(const Duration(seconds: 30));
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202' || workspace.previouslyRemoved) {
        rethrow;
      }
      snapshot = await SupabaseWorkspaceCommandGateway(
        client,
        timeout: const Duration(seconds: 30),
      ).snapshot(workspace.id);
    }
  } on PostgrestException catch (error) {
    final profile = local['profiles']?.singleOrNull;
    if (error.code == '42501' &&
        error.message == 'workspace unavailable' &&
        profile?['owner_id'] == account &&
        profile?['revision'] == 0 &&
        profile?['sync_status'] == 'pending') {
      return null;
    }
    rethrow;
  }

  final header = snapshot['workspace'];
  if (header is! Map ||
      header['id'] != workspace.id ||
      header['owner_user_id'] != account ||
      (!workspace.previouslyRemoved &&
          header['lifecycle_state'] == 'deleted' &&
          (snapshot['tables'] as Map).isEmpty)) {
    throw const FormatException('The cloud export is unavailable.');
  }
  return snapshot;
}
