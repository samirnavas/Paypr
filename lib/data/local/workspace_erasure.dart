import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/services/expense_receipt_store.dart';
import '../../core/services/notification_service.dart';
import 'database.dart';

const erasedWorkspaceKey = 'permanently_erased_workspace';

Future<bool> isWorkspaceErased(AppDatabase db, String id) async =>
    await (db.select(db.userPreferences)..where(
          (row) =>
              row.key.equals(erasedWorkspaceKey) & row.profileId.equals(id),
        ))
        .getSingleOrNull() !=
    null;

/// These tables also supply the device portion of the deletion export.
Map<TableInfo, (String, List<String>)> _workspaceScope(
  AppDatabase db,
  String id,
  List<String> companyIds,
) => {
  for (final table in <TableInfo>[
    db.expenseAttachments,
    db.expenseTransactions,
    db.expenseRecurringRules,
    db.expenseBudgets,
    db.expenseCategories,
    db.expenseWallets,
    db.userPreferences,
    db.sharedMemberships,
  ])
    table: ('profile_id', [id]),
  for (final table in <TableInfo>[
    db.ledgerEntries,
    db.journalLines,
    db.journals,
    db.stockLedger,
    db.voucherAllocations,
    db.vouchers,
    db.accounts,
    db.inventoryItems,
    db.parties,
    db.budgets,
    db.recurringRules,
    db.auditLogs,
    db.syncState,
  ])
    table: ('company_id', companyIds),
  db.companies: ('id', companyIds),
  db.profiles: ('id', [id]),
};

Future<List<String>> _companyIds(AppDatabase db, String id) async => {
  id,
  ...await (db.select(
    db.companies,
  )..where((row) => row.profileId.equals(id))).map((row) => row.id).get(),
}.toList();

String _whereIn(String column, List<String> ids) =>
    '$column IN (${List.filled(ids.length, '?').join(', ')})';

Future<Map<String, List<Map<String, Object?>>>> readWorkspaceExport(
  AppDatabase db,
  String id,
) => db.transaction(() async {
  final scope = _workspaceScope(db, id, await _companyIds(db, id))
    ..remove(db.syncState)
    ..remove(db.sharedMemberships);
  return {
    for (final MapEntry(key: table, value: (column, ids)) in scope.entries)
      table.actualTableName: await db
          .customSelect(
            'SELECT * FROM ${table.actualTableName} WHERE ${_whereIn(column, ids)}',
            variables: ids.map(Variable.new).toList(),
            readsFrom: {table},
          )
          .map((row) => row.data)
          .get(),
  };
});

Set<String> workspaceReceiptSources(
  Map<String, List<Map<String, Object?>>> records,
) => {
  for (final rows in records.values)
    for (final row in rows)
      for (final column in [
        'receipt_photo_url',
        'file_path',
        'logo_url',
        'signature_url',
      ])
        if (row[column] case final String source when source.isNotEmpty) source,
};

const _commandTables = [
  'workspace_command_outbox',
  'workspace_command_checkpoint',
  'workspace_ledger_facts',
];

Future<void> _deleteCommands(AppDatabase db, [String? id]) async {
  for (final table in _commandTables) {
    final exists = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
          variables: [Variable(table)],
        )
        .getSingleOrNull();
    if (exists == null) continue;
    await db.customStatement(
      'DELETE FROM $table${id == null ? '' : ' WHERE workspace_id = ?'}',
      [?id],
    );
  }
}

Future<void> eraseLocalWorkspace(
  AppDatabase db,
  String id,
) async {
  try {
    await NotificationService.instance.cancelWorkspace(db, id);
  } catch (_) {}
  await db.transaction(() async {
  if (await isWorkspaceErased(db, id)) return;
  final companyIds = await _companyIds(db, id);
  final sources = await _receiptPaths(db, id: id, companyIds: companyIds);
  sources.removeAll(
    await _receiptPaths(db, id: id, companyIds: companyIds, otherScopes: true),
  );
  await purgeDeviceReceipts(db.userId, workspaceId: id, sources: sources);
  await db.customStatement('PRAGMA secure_delete = ON');
  await db.customStatement('PRAGMA defer_foreign_keys = ON');
  final scope = _workspaceScope(db, id, companyIds);
  for (final MapEntry(key: table, value: (column, ids)) in scope.entries) {
    await db.customUpdate(
      'DELETE FROM ${table.actualTableName} WHERE ${_whereIn(column, ids)}',
      variables: ids.map(Variable.new).toList(),
      updates: {table},
      updateKind: UpdateKind.delete,
    );
  }
  final outbox = await db.select(db.syncOutbox).get();
  for (final row in outbox) {
    if (_belongsToWorkspace(row, companyIds)) {
      await (db.delete(db.syncOutbox)..where((t) => t.id.equals(row.id))).go();
    }
  }
  await _deleteCommands(db, id);
  await db
      .into(db.userPreferences)
      .insert(
        UserPreferencesCompanion.insert(
          key: erasedWorkspaceKey,
          profileId: Value(id),
          value: '1',
        ),
      );
  });
}

bool _belongsToWorkspace(SyncOutboxTableData row, List<String> companyIds) {
  if (const {'companies', 'profiles'}.contains(row.targetTable) &&
      companyIds.contains(row.recordId)) {
    return true;
  }
  try {
    final data = jsonDecode(row.payload);
    return data is Map &&
        [
          data['companyId'],
          data['company_id'],
          data['profile_id'],
          data['profileId'],
        ].any(companyIds.contains);
  } on FormatException {
    return false;
  }
}

Future<Set<String>> _receiptPaths(
  AppDatabase db, {
  String? id,
  List<String> companyIds = const [],
  bool otherScopes = false,
}) async {
  final paths = <String>{};
  for (final (table, column, scope, ids)
      in <(TableInfo, String, String, List<String>)>[
        (db.expenseAttachments, 'file_path', 'profile_id', [?id]),
        (db.expenseTransactions, 'receipt_photo_url', 'profile_id', [?id]),
        (db.ledgerEntries, 'receipt_photo_url', 'company_id', companyIds),
        (db.vouchers, 'receipt_photo_url', 'company_id', companyIds),
        (db.companies, 'logo_url', 'id', companyIds),
        (db.companies, 'signature_url', 'id', companyIds),
      ]) {
    final where = id == null
        ? ''
        : ' AND ${otherScopes ? 'NOT ' : ''}(${_whereIn(scope, ids)})';
    final rows = await db
        .customSelect(
          'SELECT DISTINCT $column FROM ${table.actualTableName} '
          'WHERE $column IS NOT NULL$where',
          variables: id == null ? [] : ids.map(Variable.new).toList(),
        )
        .map((row) => row.read<String>(column))
        .get();
    paths.addAll(rows);
  }
  return paths;
}

Future<void> eraseLocalAccount(AppDatabase db) => db.transaction(() async {
  await purgeDeviceReceipts(db.userId, sources: await _receiptPaths(db));
  await db.customStatement('PRAGMA secure_delete = ON');
  await db.customStatement('PRAGMA defer_foreign_keys = ON');
  await _deleteCommands(db);
  for (final table in db.allTables) {
    await db.customUpdate(
      'DELETE FROM ${table.actualTableName}',
      updates: {table},
      updateKind: UpdateKind.delete,
    );
  }
});
