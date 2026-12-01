import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

const _bucket = 'ledgerpulse-private';
const cloudExpenseReceiptPrefix = 'paypr-receipt:';

Future<String> persistExpenseReceipt(XFile photo) async {
  if (kIsWeb) {
    return 'data:image/jpeg;base64,${base64Encode(await photo.readAsBytes())}';
  }
  final folder = await _receiptDirectory();
  final path = '${folder.path}/${const Uuid().v4()}.jpg';
  await photo.saveTo(path);
  return path;
}

Future<Uint8List> readLocalExpenseReceipt(String source) {
  final uri = Uri.tryParse(source);
  if (uri?.scheme == 'data') return Future.value(uri!.data!.contentAsBytes());
  if (uri?.scheme == 'file') return File.fromUri(uri!).readAsBytes();
  if (!kIsWeb && (uri?.scheme.isEmpty != false || File(source).isAbsolute)) {
    return File(source).readAsBytes();
  }
  throw StateError('The original receipt is unavailable on this device.');
}

Future<void> uploadExpenseReceipt(
  SupabaseClient client,
  String account,
  String key,
  String localSource,
) async {
  if (client.auth.currentUser?.id != account) {
    throw StateError('Receipt upload account changed.');
  }
  final bytes = await readLocalExpenseReceipt(localSource);
  if (client.auth.currentUser?.id != account) {
    throw StateError('Receipt upload account changed.');
  }
  final bucket = client.storage.from(_bucket);
  try {
    await bucket
        .uploadBinary(
          key,
          bytes,
          fileOptions: const FileOptions(contentType: 'image/jpeg'),
        )
        .timeout(const Duration(seconds: 20));
  } on StorageException catch (error) {
    if (error.statusCode != '409' && error.error != 'Duplicate') rethrow;
    final existing = await bucket
        .download(key)
        .timeout(const Duration(seconds: 20));
    if (!listEquals(existing, bytes)) {
      throw StateError('Receipt contents differ from the existing upload.');
    }
  }
  if (!kIsWeb) await _cacheReceipt(account, key, bytes);
}

Future<Uint8List> readCloudExpenseReceipt(
  SupabaseClient? client,
  String account,
  String key,
) async {
  if (!kIsWeb) {
    final file = await _cacheFile(account, key);
    if (await file.exists()) return file.readAsBytes();
  }
  if (client?.auth.currentUser?.id != account) {
    throw StateError('Sign in to view this receipt.');
  }
  final bytes = await client!.storage
      .from(_bucket)
      .download(key)
      .timeout(const Duration(seconds: 20));
  if (!kIsWeb) await _cacheReceipt(account, key, bytes);
  return bytes;
}

Future<Directory> _receiptDirectory() async {
  final root = await getApplicationDocumentsDirectory();
  return Directory('${root.path}/expense_receipts').create();
}

Future<File> _cacheFile(String account, String key) async {
  if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(account) ||
      !RegExp(r'^workspaces/[0-9a-f-]{36}/[0-9a-f-]{36}$').hasMatch(key)) {
    throw ArgumentError('Invalid private receipt path.');
  }
  final folder = await _receiptDirectory();
  return File('${folder.path}/${account}_${key.replaceAll('/', '_')}.jpg');
}

Future<void> _cacheReceipt(String account, String key, Uint8List bytes) async {
  final file = await _cacheFile(account, key);
  if (await file.exists()) return;
  final temporary = File('${file.path}.${const Uuid().v4()}.tmp');
  await temporary.writeAsBytes(bytes, flush: true);
  await temporary.rename(file.path);
}

/// Removes all private receipt objects under `workspaces/<workspaceId>/` for
/// workspaces owned by [account] before account erasure.
Future<void> purgeOwnedWorkspaceReceipts(
  SupabaseClient client,
  String account,
  Iterable<String> workspaceIds,
) async {
  if (client.auth.currentUser?.id != account) {
    throw StateError('The account changed.');
  }
  final bucket = client.storage.from(_bucket);
  for (final workspaceId in workspaceIds) {
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(workspaceId)) continue;
    final prefix = 'workspaces/$workspaceId';
    while (true) {
      if (client.auth.currentUser?.id != account) {
        throw StateError('The account changed.');
      }
      final objects = await bucket
          .list(path: prefix, searchOptions: const SearchOptions(limit: 100))
          .timeout(const Duration(seconds: 20));
      if (objects.isEmpty) break;
      final paths = objects
          .where((item) => item.name.isNotEmpty)
          .map((item) => '$prefix/${item.name}')
          .toList();
      if (paths.isEmpty) break;
      await bucket.remove(paths).timeout(const Duration(seconds: 20));
      if (objects.length < 100) break;
    }
  }
}
