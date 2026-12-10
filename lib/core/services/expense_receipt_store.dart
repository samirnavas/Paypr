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
final _erasedReceiptScopes = <String>{};

Future<String> persistExpenseReceipt(XFile photo) async {
  if (kIsWeb) {
    const permittedTypes = {'image/jpeg', 'image/png', 'image/webp'};
    final mimeType =
        photo.mimeType ??
        switch (photo.name.split('.').last.toLowerCase()) {
          'png' => 'image/png',
          'webp' => 'image/webp',
          _ => 'image/jpeg',
        };
    if (!permittedTypes.contains(mimeType)) {
      throw const FormatException('Choose a JPEG, PNG or WebP image.');
    }
    if (await photo.length() > 5 * 1024 * 1024) {
      throw const FormatException('Choose an image under 5 MB.');
    }
    return Uri.dataFromBytes(
      await photo.readAsBytes(),
      mimeType: mimeType,
    ).toString();
  }
  final folder = await _receiptDirectory();
  final path = '${folder.path}/${const Uuid().v4()}.jpg';
  await photo.saveTo(path);
  return path;
}

Future<Uint8List> readLocalExpenseReceipt(String source) {
  final uri = Uri.tryParse(source);
  if (uri?.scheme == 'data') {
    final data = uri?.data;
    if (data == null) throw const FormatException('Invalid inline receipt.');
    return Future.value(data.contentAsBytes());
  }
  if (!kIsWeb) {
    if (uri?.scheme == 'file') return File.fromUri(uri!).readAsBytes();
    if (uri?.scheme.isEmpty != false || File(source).isAbsolute) {
      return File(source).readAsBytes();
    }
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
  final source = Uri.tryParse(localSource);
  final mimeType = source?.scheme == 'data'
      ? source?.data?.mimeType ?? 'image/jpeg'
      : 'image/jpeg';
  if (client.auth.currentUser?.id != account) {
    throw StateError('Receipt upload account changed.');
  }
  final bucket = client.storage.from(_bucket);
  try {
    await bucket
        .uploadBinary(
          key,
          bytes,
          fileOptions: FileOptions(contentType: mimeType),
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
  if (_receiptScopeErased(account, key)) {
    throw StateError('This workspace was permanently deleted.');
  }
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
      !RegExp(r'^(workspaces|users)/[0-9a-f-]{36}/[0-9a-f-]{36}$')
          .hasMatch(key)) {
    throw ArgumentError('Invalid private receipt path.');
  }
  final folder = await _receiptDirectory();
  return File('${folder.path}/${account}_${key.replaceAll('/', '_')}.jpg');
}

Future<void> _cacheReceipt(String account, String key, Uint8List bytes) async {
  if (_receiptScopeErased(account, key)) return;
  final file = await _cacheFile(account, key);
  if (await file.exists()) return;
  final temporary = File('${file.path}.${const Uuid().v4()}.tmp');
  await temporary.writeAsBytes(bytes, flush: true);
  if (_receiptScopeErased(account, key)) {
    if (await temporary.exists()) await temporary.delete();
    return;
  }
  final cached = await temporary.rename(file.path);
  if (_receiptScopeErased(account, key)) {
    try {
      await cached.delete();
    } on PathNotFoundException {
      // A concurrent purge removed the completed cache file.
    }
  }
}

bool _receiptScopeErased(String account, String key) {
  final parts = key.split('/');
  return _erasedReceiptScopes.contains(account) ||
      (parts.length > 1 &&
          _erasedReceiptScopes.contains('$account/${parts[1]}'));
}

/// Freezes the reviewed scope, removes physical objects through Storage, then
/// asks Postgres to verify cleanup and erase the database records.
Future<void> eraseCloudData(
  SupabaseClient client,
  String account,
  String confirmation, {
  String? workspaceId,
  List<String>? reviewedWorkspaceIds,
  Future<void> Function()? beforeFinalizing,
}) async {
  final bucket = client.storage.from(_bucket);
  final allowedPrefixes = [
    if (workspaceId != null) 'workspaces/$workspaceId/',
    for (final id in reviewedWorkspaceIds ?? <String>[]) 'workspaces/$id/',
    if (workspaceId == null) 'users/$account/',
  ];
  var finish = false;
  Set<String> previous = {};
  while (true) {
    if (client.auth.currentUser?.id != account) {
      throw const AuthException('The account changed.');
    }
    final response =
        await client
                .rpc(
                  'ledgerpulse_erase',
                  params: {
                    'p_account': account,
                    'p_workspace': workspaceId,
                    'p_confirmation': confirmation,
                    'p_expected_workspaces': reviewedWorkspaceIds,
                    'p_finish': finish,
                  },
                )
                .timeout(const Duration(seconds: 30))
            as Map;
    if (response['completed'] == true) {
      await beforeFinalizing?.call();
      return;
    }
    final paths = (response['objects'] as List).cast<String>();
    if (paths.any((path) => !allowedPrefixes.any(path.startsWith)) ||
        (paths.isNotEmpty &&
            paths.length == previous.length &&
            paths.every(previous.contains))) {
      throw StateError('Could not verify attachment cleanup.');
    }
    if (paths.isEmpty) {
      if (finish) throw StateError('Could not confirm deletion.');
      finish = true;
    } else {
      if (client.auth.currentUser?.id != account) {
        throw const AuthException('The account changed.');
      }
      await bucket.remove(paths).timeout(const Duration(seconds: 20));
      finish = false;
    }
    previous = paths.toSet();
  }
}

Future<void> purgeDeviceReceipts(
  String account, {
  String? workspaceId,
  Set<String> sources = const {},
}) async {
  _erasedReceiptScopes.add(
    workspaceId == null ? account : '$account/$workspaceId',
  );
  if (kIsWeb) return;
  final directory = await _receiptDirectory();
  final prefix = workspaceId == null
      ? '${account}_workspaces_'
      : '${account}_workspaces_${workspaceId}_';
  final managedNames = {
    for (final source in sources)
      if (source.startsWith('${directory.path}/'))
        source.substring(directory.path.length + 1),
  };
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! File) continue;
    final name = entry.uri.pathSegments.last;
    if (name.startsWith(prefix) || managedNames.contains(name)) {
      try {
        await entry.delete();
      } on PathNotFoundException {
        // Another cleanup already removed this file.
      }
    }
  }
}

Future<({Map<String, String> files, Set<String> unavailable})>
exportCloudWorkspaceFiles(
  SupabaseClient client,
  String account,
  String workspaceId,
) async {
  final bucket = client.storage.from(_bucket);
  final prefix = 'workspaces/$workspaceId';
  final result = <String, String>{};
  final unavailable = <String>{};
  const pageSize = 100;
  for (var offset = 0; ; offset += pageSize) {
    if (client.auth.currentUser?.id != account) {
      throw const AuthException('The account changed.');
    }
    final page = await bucket
        .list(
          path: prefix,
          searchOptions: SearchOptions(limit: pageSize, offset: offset),
        )
        .timeout(const Duration(seconds: 20));
    for (final file in page) {
      if (client.auth.currentUser?.id != account) {
        throw const AuthException('The account changed.');
      }
      final key = '$prefix/${file.name}';
      try {
        final bytes = await bucket
            .download(key)
            .timeout(const Duration(seconds: 20));
        result[key] = base64Encode(bytes);
      } on StorageException catch (error) {
        if (error.statusCode != '404' && error.error != 'not_found') rethrow;
        unavailable.add(key);
      }
    }
    if (page.length < pageSize) {
      return (files: result, unavailable: unavailable);
    }
  }
}
