import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/local/audit_service.dart';
import '../../data/local/database.dart';
import '../../data/local/ledger_entry_balance.dart';
import '../../data/local/outbox_helper.dart';
import '../../data/models/account_model.dart';
import '../../data/models/audit_log_model.dart';
import '../../data/models/party_model.dart';
import '../../data/models/transaction_model.dart';
import '../services/expense_receipt_store.dart';
import 'ledger_sync_serializer.dart';
import 'workspace_sync_engine.dart';

const ledgerFinancialTables = {
  'ledger_parties',
  'ledger_accounts',
  'ledger_inventory_items',
  'ledger_vouchers',
  'ledger_voucher_lines',
  'ledger_journals',
  'ledger_journal_lines',
  'ledger_stock_movements',
  'ledger_audit_events',
};

const _mutableTables = {
  'ledger_parties',
  'ledger_accounts',
  'ledger_inventory_items',
  'ledger_vouchers',
  'ledger_voucher_lines',
};

const ledgerReplicaFactsTable = 'workspace_ledger_facts';

/// Retains wire identities and relationships that the legacy Drift models
/// cannot represent, including voucher line IDs and journal reversal links.
final class DriftLedgerProjection {
  final AppDatabase db;
  final String workspace;
  final String company;

  DriftLedgerProjection(this.db, this.workspace, this.company);

  final _facts = <String, Map<String, SyncJson>>{
    for (final table in ledgerFinancialTables) table: {},
  };
  final _aliases = <String, Map<String, String>>{};
  final _localIds = <String, Set<String>>{};
  final _pending = <String, Set<String>>{};
  final _pendingReversals = <String>{};
  final _removedLines = <String, SyncJson>{};
  final _pendingStock = <String, double>{};
  final _legacyEntries = <String>{};
  final _accountBindings = <String, String>{};

  Map<String, SyncJson> _rows(String table) => _facts['ledger_$table']!;
  bool _protected(String table, String id) =>
      (_pending[table]?.contains(id) ?? false) &&
      (_localIds[table]?.contains(_local(table, id)) ?? false);

  Future<void> apply(
    List<WorkspaceChange> changes,
    BigInt sequence, {
    required bool snapshot,
  }) async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS $ledgerReplicaFactsTable (
        workspace_id TEXT NOT NULL,
        relation TEXT NOT NULL,
        id TEXT NOT NULL,
        payload TEXT,
        PRIMARY KEY (workspace_id, relation, id)
      )
    ''');
    final stored = await db
        .customSelect(
          'SELECT relation, id, payload FROM $ledgerReplicaFactsTable WHERE workspace_id = ?',
          variables: [Variable(workspace)],
        )
        .get();
    for (final record in stored) {
      final table = record.read<String>('relation');
      final id = record.read<String>('id');
      final payload = record.readNullable<String>('payload');
      if (payload != null) {
        _facts[table]![id] = jsonDecode(payload) as SyncJson;
      } else if (table == 'ledger_voucher_lines') {
        _removedLines[id] = {};
      }
    }

    final changed = <String, Set<String>>{};
    void mark(String table, String id) => (changed[table] ??= {}).add(id);
    final received = <String, Set<String>>{};
    for (final change in changes) {
      final table = change.table;
      final id = change.key['id'] as String;
      final row = change.row;
      if (row == null) {
        if (snapshot || table != 'ledger_voucher_lines') {
          throw const FormatException('Unexpected Ledger hard deletion');
        }
        _removedLines[id] = _facts[table]!.remove(id) ?? {};
        mark(table, id);
        continue;
      }
      if (row['workspace_id'] != workspace ||
          row['id'] != id ||
          !LedgerSyncSerializer.isUuid(id)) {
        throw const FormatException('Invalid Ledger row identity');
      }
      (received[table] ??= {}).add(id);
      if (table == 'ledger_voucher_lines' && _removedLines.containsKey(id)) {
        throw const FormatException(
          'Deleted Ledger voucher line ID was reused',
        );
      }
      final previous = _facts[table]![id];
      if (_mutableTables.contains(table)) {
        final revision = _integer(row['revision']);
        if (revision < 1) {
          throw const FormatException('Invalid Ledger revision');
        }
        if (previous != null) {
          final oldRevision = _integer(previous['revision']);
          if (revision < oldRevision) {
            if (snapshot) {
              throw const FormatException('Stale Ledger snapshot revision');
            }
            continue;
          }
          if (revision == oldRevision) _requireSame(previous, row);
        }
      } else if (previous != null) {
        _requireSame(previous, row);
      }
      if (previous == null || !_same(previous, row)) {
        _facts[table]![id] = row;
        mark(table, id);
      }
    }
    if (snapshot) {
      for (final table in ledgerFinancialTables) {
        final missing = _facts[table]!.keys
            .where((id) => !(received[table]?.contains(id) ?? false))
            .toList();
        if (missing.isEmpty) continue;
        if (table != 'ledger_voucher_lines') {
          throw FormatException(
            'Ledger snapshot is missing retained $table records',
          );
        }
        for (final id in missing) {
          _removedLines[id] = _facts[table]!.remove(id)!;
          mark(table, id);
        }
      }
    }

    _accountBindings.addAll(
      _systemAccountBindings(company, _rows('accounts').values),
    );
    await _collectOptimisticCommands(sequence);
    await _loadAliases();
    await _projectEntities();
    await _projectJournals();
    await _projectInventory();
    await _projectAudit(changed['ledger_audit_events'] ?? const {});
    await _recalculateBalances();

    await db.batch((batch) {
      for (final entry in changed.entries) {
        for (final id in entry.value) {
          final row = _facts[entry.key]![id];
          batch.customStatement(
            'INSERT INTO $ledgerReplicaFactsTable VALUES (?, ?, ?, ?) '
            'ON CONFLICT (workspace_id, relation, id) DO UPDATE SET payload = excluded.payload',
            [workspace, entry.key, id, row == null ? null : jsonEncode(row)],
          );
        }
      }
    });
  }

  static void _requireSame(SyncJson previous, SyncJson row) {
    if (!_same(previous, row)) {
      throw const FormatException(
        'Conflicting Ledger facts at the same revision',
      );
    }
  }

  static bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.entries.every(
            (entry) =>
                b.containsKey(entry.key) && _same(entry.value, b[entry.key]),
          );
    }
    if (a is List && b is List) {
      return a.length == b.length &&
          Iterable<int>.generate(
            a.length,
          ).every((index) => _same(a[index], b[index]));
    }
    return a == b;
  }

  Future<void> _collectOptimisticCommands(BigInt sequence) async {
    void protect(String table, Object? id) {
      if (id is String) (_pending[table] ??= {}).add(id);
    }

    void add(String kind, SyncJson data) {
      switch (kind) {
        case 'write_entity':
          final table = data['table'] as String;
          if (table == 'ledger_voucher_lines') {
            protect('vouchers', (data['fields'] as Map)['voucher_id']);
          } else if (table.startsWith('ledger_')) {
            protect(table.substring(7), data['id']);
          }
        case 'remove_draft_line':
          final line = data['line_id'];
          protect(
            'vouchers',
            _rows('voucher_lines')[line]?['voucher_id'] ??
                _removedLines[line]?['voucher_id'],
          );
        case 'issue_document':
          protect('vouchers', data['id']);
        case 'post_journal':
          protect('vouchers', data['voucher_id']);
        case 'reverse_journal':
        case 'replace_journal':
          final reversal = kind == 'reverse_journal'
              ? data
              : data['reversal'] as SyncJson;
          final original = reversal['journal_id'] as String;
          if (!_rows('journals').containsKey(reversal['id'])) {
            _pendingReversals.add(original);
            protect('vouchers', _rows('journals')[original]?['voucher_id']);
          }
        case 'stock_movement':
          _pendingStock[data['id'] as String] = _number(data['quantity_delta']);
        case 'unsupported':
          final id = data['id'];
          if (id is String) {
            final voucher = _wireId('vouchers', id);
            protect('vouchers', voucher);
            _legacyEntries.add(id);
            for (final journal in _rows('journals').values) {
              if (journal['voucher_id'] == voucher) {
                protect('journals', journal['id']);
              }
            }
          }
      }
    }

    final outbox = await db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'workspace_command_outbox'",
        )
        .getSingleOrNull();
    if (outbox != null) {
      final commands = await db
          .customSelect(
            'SELECT kind, payload, accepted_sequence FROM workspace_command_outbox '
            'WHERE workspace_id = ? AND reconciled = 0 AND discarded = 0',
            variables: [Variable(workspace)],
          )
          .get();
      for (final command in commands) {
        final accepted = command.readNullable<String>('accepted_sequence');
        if (accepted == null || BigInt.parse(accepted) > sequence) {
          add(
            command.read<String>('kind'),
            jsonDecode(command.read<String>('payload')) as SyncJson,
          );
        }
      }
    }
    final staged = await db
        .customSelect(
          r"SELECT table_name, record_id, payload FROM sync_outbox WHERE "
          r"CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '$.profile_id'), json_extract(payload, '$.company_id'), "
          r"json_extract(payload, '$.companyId')) END IN (?, ?)",
          variables: [Variable(workspace), Variable(company)],
        )
        .get();
    for (final row in staged) {
      final table = row.read<String>('table_name');
      final data = jsonDecode(row.read<String>('payload')) as SyncJson;
      if (table == ledgerCommandOutboxTable) {
        add(data['kind'] as String, data['data'] as SyncJson);
      } else if (const {
        'parties',
        'accounts',
        'inventory_items',
        'vouchers',
      }.contains(table)) {
        protect(table, _wireId(table, row.read<String>('record_id')));
      } else if (table == 'journals') {
        protect(table, _wireId(table, row.read<String>('record_id')));
      } else if (table == 'ledger_entries') {
        _legacyEntries.add(row.read<String>('record_id'));
      }
    }
  }

  String _wireId(String table, String id) => switch (table) {
    'accounts' =>
      _accountBindings[id] ??
          LedgerSyncSerializer.accountId(workspace, company, id),
    'parties' => LedgerSyncSerializer.entityId(workspace, 'party', id),
    'inventory_items' => LedgerSyncSerializer.entityId(
      workspace,
      'inventory_item',
      id,
    ),
    'vouchers' => LedgerSyncSerializer.entityId(workspace, 'voucher', id),
    'journals' => LedgerSyncSerializer.entityId(workspace, 'journal', id),
    'journal_lines' => LedgerSyncSerializer.entityId(
      workspace,
      'journal_line',
      id,
    ),
    'stock_ledger' => LedgerSyncSerializer.entityId(workspace, 'stock', id),
    _ => throw ArgumentError.value(table),
  };

  Future<void> _loadAliases() async {
    for (final table in [
      'parties',
      'accounts',
      'inventory_items',
      'vouchers',
      'journals',
      'journal_lines',
      'stock_ledger',
    ]) {
      final aliases = _aliases[table] = {};
      final localIds = _localIds[table] = {};
      final locals = await db
          .customSelect(
            'SELECT id FROM $table WHERE company_id = ?',
            variables: [Variable(company)],
          )
          .get();
      for (final row in locals) {
        final id = row.read<String>('id');
        localIds.add(id);
        final wire = _wireId(table, id);
        if (aliases.containsKey(wire)) {
          throw StateError('Ambiguous local Ledger identity in $table');
        }
        aliases[wire] = id;
      }
    }
    for (final MapEntry(key: local, value: hosted)
        in _accountBindings.entries) {
      _aliases['accounts']!.putIfAbsent(hosted, () => local);
    }
    for (final row in _rows('journals').values) {
      final id = row['id'] as String;
      if (_aliases['journals']!.containsKey(id)) continue;
      final voucher = row['voucher_id'];
      if (voucher != null) {
        final local = 'jnl_${_reference('vouchers', voucher)}';
        if (_wireId('journals', local) == id) _aliases['journals']![id] = local;
      }
    }
  }

  String _local(String table, String id) => _aliases[table]?[id] ?? id;

  String? _reference(String table, Object? id) {
    if (id == null) return null;
    if (id is! String || !_rows(table).containsKey(id)) {
      throw FormatException('Missing Ledger $table dependency');
    }
    return _local(table, id);
  }

  Future<void> _guard(String table, String id) async {
    if (_localIds[table]?.contains(id) ?? false) return;
    final row = await db
        .customSelect(
          'SELECT company_id FROM $table WHERE id = ?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    if (row != null && row.read<String>('company_id') != company) {
      throw StateError('Ledger $table identity belongs to another workspace');
    }
  }

  static Future<void> verifyReceipts(
    AppDatabase db,
    String workspace,
    List<String> operationIds,
  ) async {
    for (final operation in operationIds) {
      final row = await db
          .customSelect(
            'SELECT kind, payload FROM workspace_command_outbox '
            'WHERE workspace_id = ? AND operation_id = ?',
            variables: [Variable(workspace), Variable(operation)],
          )
          .getSingle();
      final kind = row.read<String>('kind');
      if (!const {
        'post_journal',
        'reverse_journal',
        'replace_journal',
        'stock_movement',
      }.contains(kind)) {
        continue;
      }
      final data = jsonDecode(row.read<String>('payload')) as SyncJson;
      Future<SyncJson> fact(String relation, Object? id) async {
        final local = await db
            .customSelect(
              'SELECT payload FROM $ledgerReplicaFactsTable '
              'WHERE workspace_id = ? AND relation = ? AND id = ? AND payload IS NOT NULL',
              variables: [
                Variable(workspace),
                Variable(relation),
                Variable(id as String),
              ],
            )
            .getSingleOrNull();
        if (local == null) {
          throw StateError('Ledger receipt is missing canonical $relation');
        }
        return jsonDecode(local.read<String>('payload')) as SyncJson;
      }

      Future<void> verifyPosting(SyncJson posting) async {
        final journal = await fact('ledger_journals', posting['id']);
        if (journal['source_kind'] != posting['source_kind'] ||
            journal['voucher_id'] != posting['voucher_id'] ||
            journal['party_activity_kind'] != posting['party_activity_kind'] ||
            journal['payment_method'] != posting['payment_method'] ||
            journal['receipt_object_key'] != posting['receipt_object_key']) {
          throw StateError(
            'Ledger receipt journal does not match the posted command',
          );
        }
        for (final line in (posting['lines'] as List).cast<SyncJson>()) {
          final hosted = await fact('ledger_journal_lines', line['id']);
          if (hosted['journal_id'] != posting['id'] ||
              hosted['account_id'] != line['account_id'] ||
              hosted['party_id'] != line['party_id'] ||
              _integer(hosted['debit_minor']) !=
                  _integer(line['debit_minor']) ||
              _integer(hosted['credit_minor']) !=
                  _integer(line['credit_minor'])) {
            throw StateError(
              'Ledger receipt line does not match the posted command',
            );
          }
        }
      }

      Future<void> verifyReversal(SyncJson reversal) async {
        final journal = await fact('ledger_journals', reversal['id']);
        if (journal['reverses_journal_id'] != reversal['journal_id']) {
          throw StateError(
            'Ledger receipt does not reverse the expected posting',
          );
        }
      }

      switch (kind) {
        case 'post_journal':
          await verifyPosting(data);
        case 'reverse_journal':
          await verifyReversal(data);
        case 'replace_journal':
          await verifyReversal(data['reversal'] as SyncJson);
          await verifyPosting(data['replacement'] as SyncJson);
        case 'stock_movement':
          final stock = await fact('ledger_stock_movements', data['id']);
          if (stock['inventory_item_id'] != data['inventory_item_id'] ||
              stock['movement_kind'] != data['movement_kind'] ||
              _number(stock['quantity_delta']) !=
                  _number(data['quantity_delta'])) {
            throw StateError(
              'Ledger receipt stock movement does not match the command',
            );
          }
      }
    }
  }
}

Map<String, String> _systemAccountBindings(
  String company,
  Iterable<SyncJson> rows,
) => {
  for (final row in rows)
    if (LedgerSyncSerializer.localSystemAccountId(
          company,
          row['system_key'] as String?,
        )
        case final String local)
      local: row['id'] as String,
};

Future<Map<String, String>> readLedgerAccountBindings(
  AppDatabase db,
  String workspace,
  String company,
) async {
  final table = await db
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [const Variable(ledgerReplicaFactsTable)],
      )
      .getSingleOrNull();
  if (table == null) return const {};
  final rows = await db
      .customSelect(
        'SELECT payload FROM $ledgerReplicaFactsTable WHERE workspace_id = ? AND relation = ?',
        variables: [Variable(workspace), const Variable('ledger_accounts')],
      )
      .get();
  return _systemAccountBindings(
    company,
    rows.map((row) => jsonDecode(row.read<String>('payload')) as SyncJson),
  );
}

Future<bool> hasReplicatedLedgerJournal(
  AppDatabase db,
  String workspace,
  String journal,
) async {
  final table = await db
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [const Variable(ledgerReplicaFactsTable)],
      )
      .getSingleOrNull();
  if (table == null) return false;
  return await db
          .customSelect(
            'SELECT 1 FROM $ledgerReplicaFactsTable '
            'WHERE workspace_id = ? AND relation = ? AND id = ?',
            variables: [
              Variable(workspace),
              const Variable('ledger_journals'),
              Variable(journal),
            ],
          )
          .getSingleOrNull() !=
      null;
}

Future<bool> hasLedgerJournalReversal(AppDatabase db, String workspace, String journal) async {
  final table = await db.customSelect(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    variables: [const Variable(ledgerReplicaFactsTable)],
  ).getSingleOrNull();
  if (table == null) return false;
  return await db.customSelect(
    "SELECT 1 FROM $ledgerReplicaFactsTable WHERE workspace_id = ? AND relation = 'ledger_journals' "
    r"AND json_extract(payload, '$.reverses_journal_id') = ? LIMIT 1",
    variables: [Variable(workspace), Variable(journal)],
  ).getSingleOrNull() != null;
}

Future<List<SyncJson>> readReplicatedJournalFacts(AppDatabase db, String workspace, String journal) async {
  if (!await hasReplicatedLedgerJournal(db, workspace, journal)) return const [];
  final rows = await db.customSelect(
    'SELECT payload FROM $ledgerReplicaFactsTable WHERE workspace_id = ? AND '
    r"((relation = 'ledger_journals' AND id = ?) OR "
    r"(relation = 'ledger_journal_lines' AND json_extract(payload, '$.journal_id') = ?)) "
    "ORDER BY relation DESC",
    variables: [Variable(workspace), Variable(journal), Variable(journal)],
  ).get();
  return rows.map((row) => jsonDecode(row.read<String>('payload')) as SyncJson).toList();
}

Future<Map<String, SyncJson>> readLedgerVoucherDetails(
  AppDatabase db,
  String company,
) async {
  final scope =
      await (db.select(db.companies)..where(
            (row) =>
                row.id.equals(company) &
                row.ownerId.equals(db.userId) &
                row.mode.equals('ledger'),
          ))
          .getSingleOrNull();
  if (scope == null) return const {};
  final workspace = scope.profileId ?? company;
  final table = await db
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [const Variable(ledgerReplicaFactsTable)],
      )
      .getSingleOrNull();
  if (table == null) return const {};
  final rows = await db
      .customSelect(
        'SELECT id, payload FROM $ledgerReplicaFactsTable WHERE workspace_id = ? AND relation = ?',
        variables: [Variable(workspace), const Variable('ledger_vouchers')],
      )
      .get();
  return {
    for (final row in rows)
      row.read<String>('id'):
          jsonDecode(row.read<String>('payload')) as SyncJson,
  };
}

int _integer(Object? value) => switch (value) {
  int value => value,
  String value => int.parse(value),
  _ => throw const FormatException('Expected Ledger integer'),
};

double _number(Object? value) {
  final number = double.tryParse(value.toString());
  if (number == null || !number.isFinite) {
    throw const FormatException('Expected finite Ledger quantity');
  }
  return number;
}

DateTime _date(Object? value) => DateTime.parse(value as String);
DateTime? _optionalDate(Object? value) => value == null ? null : _date(value);

String? ledgerAttachment(String workspace, Object? key, String? local) {
  if (key == null) {
    return local?.startsWith(cloudExpenseReceiptPrefix) == true ? null : local;
  }
  final checked = LedgerSyncSerializer.receiptKey(workspace, key as String);
  if (local != null && !local.startsWith(cloudExpenseReceiptPrefix)) {
    return local;
  }
  return '$cloudExpenseReceiptPrefix$checked';
}

extension _LedgerEntities on DriftLedgerProjection {
  Future<void> _projectEntities() async {
    for (final MapEntry(key: id, value: row) in _rows('parties').entries) {
      final local = _local('parties', id);
      await _guard('parties', local);
      final updated = _date(row['updated_at']);
      final fields = PartiesCompanion.insert(
        id: local,
        companyId: Value(company),
        name: row['name'] as String,
        phoneNumber: row['phone'] as String? ?? '',
        type: PartyType.values.byName(row['party_type'] as String),
        lastUpdated: updated,
        updatedAt: Value(updated),
        isDeleted: Value(
          row['deleted_at'] != null || row['archived_at'] != null,
        ),
        revision: Value(_integer(row['revision'])),
        remoteUpdatedAt: Value(updated),
        syncStatus: const Value(SyncRecordStatus.synced),
      );
      if (!_protected('parties', id)) {
        await db.into(db.parties).insertOnConflictUpdate(fields);
      }
    }

    for (final MapEntry(key: id, value: row) in _rows('accounts').entries) {
      final local = _local('accounts', id);
      await _guard('accounts', local);
      final updated = _date(row['updated_at']);
      final fields = AccountsCompanion.insert(
        id: local,
        companyId: Value(company),
        code: row['code'] as String,
        name: row['name'] as String,
        type: AccountType.values.byName(row['account_type'] as String).name,
        parentAccountId: Value(
          _reference('accounts', row['parent_account_id']),
        ),
        description: Value(row['description'] as String?),
        isSystem: Value(row['system_key'] != null),
        isActive: Value(
          row['archived_at'] == null && row['deleted_at'] == null,
        ),
        isDeleted: Value(row['deleted_at'] != null),
        createdAt: Value(_date(row['created_at'])),
        updatedAt: Value(updated),
        revision: Value(_integer(row['revision'])),
        remoteUpdatedAt: Value(updated),
        syncStatus: const Value(SyncRecordStatus.synced),
      );
      if (!_protected('accounts', id)) {
        await db.into(db.accounts).insertOnConflictUpdate(fields);
      }
    }

    for (final MapEntry(key: id, value: row) in _rows(
      'inventory_items',
    ).entries) {
      final local = _local('inventory_items', id);
      await _guard('inventory_items', local);
      final updated = _date(row['updated_at']);
      final fields = InventoryItemsCompanion.insert(
        id: local,
        companyId: Value(company),
        sku: row['sku'] as String,
        name: row['name'] as String,
        description: Value(row['description'] as String?),
        unit: Value(row['unit'] as String),
        purchasePriceInCents: Value(_integer(row['purchase_price_minor'])),
        sellingPriceInCents: Value(_integer(row['sale_price_minor'])),
        minimumStockAlert: Value(_number(row['minimum_stock_qty'])),
        hsnCode: Value(row['tax_item_code'] as String?),
        taxRatePercent: Value(_number(row['tax_rate_pct'])),
        isActive: Value(
          row['archived_at'] == null && row['deleted_at'] == null,
        ),
        isDeleted: Value(row['deleted_at'] != null),
        createdAt: Value(_date(row['created_at'])),
        updatedAt: Value(updated),
        revision: Value(_integer(row['revision'])),
        remoteUpdatedAt: Value(updated),
        syncStatus: const Value(SyncRecordStatus.synced),
      );
      if (!_protected('inventory_items', id)) {
        await db.into(db.inventoryItems).insertOnConflictUpdate(fields);
      }
    }

    final items = <String, Map<int, SyncJson>>{};
    for (final MapEntry(key: id, value: row) in _rows(
      'voucher_lines',
    ).entries) {
      final voucher = _reference('vouchers', row['voucher_id'])!;
      final number = _integer(row['line_no']);
      final lines = items[voucher] ??= {};
      if (number < 1 || lines.containsKey(number)) {
        throw const FormatException('Invalid Ledger voucher line number');
      }
      lines[number] = {
        'ledgerLineId': id,
        'itemId': _reference('inventory_items', row['inventory_item_id']) ?? '',
        'itemName': row['description_snapshot'] as String,
        'sku': row['sku_snapshot'] as String? ?? '',
        'hsnCode': row['tax_item_code_snapshot'] as String? ?? '',
        'quantity': _number(row['quantity']),
        'unit': row['unit_snapshot'] as String,
        'unitPriceInCents': _integer(row['unit_price_minor']),
        'discountInCents': _integer(row['discount_minor']),
        'taxRatePercent': _number(row['tax_rate_pct']),
        'cgstInCents': _integer(row['central_tax_minor']),
        'sgstInCents': _integer(row['state_tax_minor']),
        'igstInCents': _integer(row['integrated_tax_minor']),
        'totalInCents': _integer(row['line_total_minor']),
      };
    }
    for (final MapEntry(key: id, value: row) in _rows('vouchers').entries) {
      final local = _local('vouchers', id);
      await _guard('vouchers', local);
      final existing =
          await (db.select(
                db.vouchers,
              )..where((r) => r.companyId.equals(company) & r.id.equals(local)))
              .getSingleOrNull();
      final lines = items[local] ?? {};
      final positions = lines.keys.toList()..sort();
      final updated = _date(row['updated_at']);
      final type = switch (row['document_type']) {
        'sales_order' => 'salesOrder',
        'purchase_order' => 'purchaseOrder',
        final String type
            when const {
              'sales',
              'purchase',
              'payment',
              'receipt',
              'contra',
              'journal',
              'estimate',
            }.contains(type) =>
          type,
        _ => throw const FormatException('Unsupported Ledger voucher type'),
      };
      final status = switch (row['status']) {
        'issued' => 'confirmed',
        final String status
            when const {
              'draft',
              'posted',
              'converted',
              'voided',
            }.contains(status) =>
          status,
        _ => throw const FormatException('Unsupported Ledger voucher status'),
      };
      final fields = VouchersCompanion.insert(
        id: local,
        companyId: Value(company),
        voucherNumber:
            row['document_number'] as String? ?? existing?.voucherNumber ?? '',
        type: type,
        status: Value(status),
        date: _date(row['document_on']),
        dueDate: Value(_optionalDate(row['due_on'])),
        partyId: Value(_reference('parties', row['party_id'])),
        partyName: Value(
          row['party_name_snapshot'] as String? ??
              _rows('parties')[row['party_id']]?['name'] as String?,
        ),
        paymentMode: Value(switch (row['payment_method']) {
          'cheque' => 'bank',
          null => 'cash',
          final String method
              when const {'bank', 'cash', 'credit', 'upi'}.contains(method) =>
            method,
          _ => throw const FormatException(
            'Unsupported Ledger voucher payment method',
          ),
        }),
        subtotalInCents: Value(_integer(row['subtotal_minor'])),
        taxInCents: Value(_integer(row['tax_minor'])),
        discountInCents: Value(_integer(row['discount_minor'])),
        totalAmountInCents: Value(_integer(row['total_minor'])),
        narration: Value(row['note'] as String?),
        referenceNumber: Value(row['reference_number'] as String?),
        sourceVoucherId: Value(
          _reference('vouchers', row['source_voucher_id']),
        ),
        receiptPhotoUrl: Value(
          ledgerAttachment(
            workspace,
            row['receipt_object_key'],
            existing?.receiptPhotoUrl,
          ),
        ),
        itemsJson: Value(
          jsonEncode([for (final position in positions) lines[position]]),
        ),
        walletAccountId: Value(
          _reference('accounts', row['settlement_account_id']),
        ),
        toWalletAccountId: Value(
          _reference('accounts', row['destination_account_id']),
        ),
        categoryAccountId: Value(
          _reference('accounts', row['classification_account_id']),
        ),
        createdAt: Value(_date(row['created_at'])),
        updatedAt: Value(updated),
        isDeleted: Value(row['deleted_at'] != null),
        revision: Value(_integer(row['revision'])),
        remoteUpdatedAt: Value(updated),
        syncStatus: const Value(SyncRecordStatus.synced),
      );
      if (!_protected('vouchers', id)) {
        await db.into(db.vouchers).insertOnConflictUpdate(fields);
      }
    }
  }
}

extension _LedgerJournals on DriftLedgerProjection {
  Future<void> _projectJournals() async {
    final lines = <String, Map<int, SyncJson>>{};
    for (final row in _rows('journal_lines').values) {
      _reference('journals', row['journal_id']);
      final list = lines[row['journal_id'] as String] ??= {};
      final index = _integer(row['line_no']);
      if (index < 1 || list.containsKey(index)) {
        throw const FormatException('Invalid Ledger journal line number');
      }
      list[index] = row;
    }
    final localLines = <String, Set<String>>{};
    final existingLines =
        await (db.select(db.journalLines)..where(
              (r) => r.companyId.equals(company) & r.isDeleted.equals(false),
            ))
            .get();
    for (final line in existingLines) {
      (localLines[line.journalId] ??= {}).add(line.id);
    }
    final reversals = <String, String>{};
    final voucherJournals = <String, String>{};
    for (final MapEntry(key: id, value: row) in _rows('journals').entries) {
      final voucher = row['voucher_id'] as String?;
      if (voucher != null &&
          voucherJournals.putIfAbsent(voucher, () => id) != id) {
        throw const FormatException('Ledger voucher has multiple postings');
      }
      final original = row['reverses_journal_id'] as String?;
      if ((row['source_kind'] == 'reversal') != (original != null)) {
        throw const FormatException('Invalid Ledger reversal reference');
      }
      if (original == null) continue;
      _reference('journals', original);
      final posting = lines[original] ?? {};
      final reversal = lines[id] ?? {};
      if (reversals.containsKey(original) ||
          _rows('journals')[original]!['source_kind'] == 'reversal' ||
          posting.length != reversal.length ||
          posting.entries.any((entry) {
            final after = reversal[entry.key];
            final before = entry.value;
            return after == null ||
                before['account_id'] != after['account_id'] ||
                before['party_id'] != after['party_id'] ||
                _integer(before['debit_minor']) !=
                    _integer(after['credit_minor']) ||
                _integer(before['credit_minor']) !=
                    _integer(after['debit_minor']);
          })) {
        throw const FormatException(
          'Ledger reversal does not match original posting',
        );
      }
      reversals[original] = id;
    }
    for (final MapEntry(key: id, value: row) in _rows('vouchers').entries) {
      final journal = voucherJournals[id];
      final status = row['status'];
      if (journal == null
          ? status == 'posted' || status == 'voided'
          : (reversals.containsKey(journal)
                ? status != 'voided'
                : status != 'posted')) {
        throw const FormatException(
          'Ledger voucher status does not match its journals',
        );
      }
    }

    for (final MapEntry(key: id, value: row) in _rows('journals').entries) {
      final local = _local('journals', id);
      await _guard('journals', local);
      final source = row['source_kind'] as String;
      if (!const {
        'party_activity',
        'opening',
        'manual',
        'voucher',
        'reversal',
      }.contains(source)) {
        throw const FormatException('Unsupported Ledger journal source');
      }
      final activityKind = row['party_activity_kind'] as String?;
      if (source == 'party_activity' &&
          !const {'credit', 'payment'}.contains(activityKind)) {
        throw const FormatException('Unsupported Ledger party activity');
      }
      final payment = row['payment_method'] as String?;
      if (payment != null) LedgerPaymentMethod.values.byName(payment);
      final voucher = _reference('vouchers', row['voucher_id']);
      if ((source == 'voucher') != (voucher != null)) {
        throw const FormatException('Invalid Ledger journal voucher reference');
      }
      final postingLines = lines[id]?.values ?? const <SyncJson>[];
      final posted = _date(row['posted_at']);
      final date = _date(row['effective_on']);
      final created = _date(row['created_at']);
      final existing =
          await (db.select(
                db.journals,
              )..where((r) => r.companyId.equals(company) & r.id.equals(local)))
              .getSingleOrNull();
      final optimisticVoid =
          _pendingReversals.contains(id) &&
          !reversals.containsKey(id) &&
          existing?.status == 'voided';
      var totalDebit = 0;
      var totalCredit = 0;
      var controlCount = 0;
      final deltas = <String, int>{};
      final projectedLines = <JournalLinesCompanion>[];
      for (final line in postingLines) {
        final wireLine = line['id'] as String;
        final lineId = _local('journal_lines', wireLine);
        await _guard('journal_lines', lineId);
        final account = _reference('accounts', line['account_id'])!;
        final party = _reference('parties', line['party_id']);
        final accountKey = _rows('accounts')[line['account_id']]!['system_key'];
        final control =
            accountKey == 'accounts_receivable' ||
            accountKey == 'accounts_payable';
        final debit = _integer(line['debit_minor']);
        final credit = _integer(line['credit_minor']);
        if (control != (party != null) ||
            !((debit > 0 && credit == 0) || (credit > 0 && debit == 0))) {
          throw const FormatException('Invalid Ledger journal line');
        }
        totalDebit += debit;
        totalCredit += credit;
        if (party != null) {
          controlCount++;
          deltas[party] = (deltas[party] ?? 0) + debit - credit;
        }
        projectedLines.add(
          JournalLinesCompanion.insert(
            id: lineId,
            companyId: Value(company),
            journalId: local,
            accountId: account,
            partyId: Value(party),
            debitInCents: Value(debit),
            creditInCents: Value(credit),
            narration: Value(line['narration'] as String?),
            isDeleted: const Value(false),
            createdAt: Value(_date(line['created_at'])),
            updatedAt: Value(posted),
            remoteUpdatedAt: Value(posted),
            syncStatus: const Value(SyncRecordStatus.synced),
          ),
        );
      }
      if (postingLines.length < 2 ||
          totalDebit != totalCredit ||
          (source == 'party_activity' && controlCount != 1) ||
          (voucher != null &&
              totalDebit !=
                  _integer(
                    _rows('vouchers')[row['voucher_id']]!['total_minor'],
                  ))) {
        throw const FormatException('Incomplete or unbalanced Ledger journal');
      }
      if (_protected('journals', id) || optimisticVoid) continue;
      final canonicalIds = projectedLines.map((line) => line.id.value).toSet();
      if ((localLines[local] ?? const <String>{}).any(
        (id) => !canonicalIds.contains(id),
      )) {
        throw StateError('Local Ledger journal contains unresolved lines');
      }
      await db
          .into(db.journals)
          .insertOnConflictUpdate(
            JournalsCompanion.insert(
              id: local,
              companyId: Value(company),
              journalNumber: existing?.journalNumber ??
                  (source == 'opening' && const {'Opening Balances Posting', 'Opening balance import'}.contains(row['narration'])
                      ? 'JNL-OPENING-${date.year}' : 'JNL-$id'),
              voucherId: Value(voucher),
              date: date,
              narration: Value(row['narration'] as String?),
              totalAmountInCents: Value(totalDebit),
              status: const Value('posted'),
              isDeleted: const Value(false),
              createdAt: Value(created),
              updatedAt: Value(posted),
              remoteUpdatedAt: Value(posted),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
      await db.batch(
        (batch) =>
            batch.insertAllOnConflictUpdate(db.journalLines, projectedLines),
      );

      // Reversal lines remain in the double-entry books. The transaction UI
      // displays the original activity as voided and excludes it from balances.
      if (source == 'reversal') continue;
      for (final MapEntry(key: party, value: delta) in deltas.entries) {
        if (delta == 0) continue;
        final base = local.startsWith('jnl_entry_')
            ? local.substring(10)
            : null;
        final voucherRow = _rows('vouchers')[row['voucher_id']];
        final entryId = switch (source) {
          'voucher' => 'vch_entry_$voucher',
          'party_activity' => base ?? local,
          'opening' =>
            base ?? 'open_${delta > 0 ? 'ar' : 'ap'}_${party}_$local',
          _ => 'journal_entry_${local}_$party',
        };
        if (_legacyEntries.contains(entryId)) continue;
        if (voucherRow != null &&
            voucherRow['party_id'] != null &&
            party != _reference('parties', voucherRow['party_id'])) {
          throw const FormatException(
            'Ledger journal has an unrelated voucher party',
          );
        }
        await _guard('ledger_entries', entryId);
        final prior =
            await (db.select(db.ledgerEntries)..where(
                  (r) => r.companyId.equals(company) & r.id.equals(entryId),
                ))
                .getSingleOrNull();
        await db
            .into(db.ledgerEntries)
            .insertOnConflictUpdate(
              LedgerEntriesCompanion.insert(
                id: entryId,
                companyId: Value(company),
                partyId: party,
                date: date,
                amountInCents: delta.abs(),
                type: delta > 0 ? EntryType.gave : EntryType.got,
                note: Value(row['narration'] as String? ?? prior?.note),
                entryKind: Value(
                  source == 'opening'
                      ? LedgerEntryKind.credit
                      : activityKind == null
                      ? null
                      : LedgerEntryKind.values.byName(activityKind),
                ),
                paymentMethod: Value(payment),
                receiptPhotoUrl: Value(
                  ledgerAttachment(
                    workspace,
                    row['receipt_object_key'] ??
                        voucherRow?['receipt_object_key'],
                    prior?.receiptPhotoUrl,
                  ),
                ),
                isVoided: Value(reversals.containsKey(id)),
                isDeleted: const Value(false),
                createdAt: Value(created),
                updatedAt: Value(posted),
                remoteUpdatedAt: Value(posted),
                syncStatus: const Value(SyncRecordStatus.synced),
              ),
            );
      }
    }
  }
}

extension _LedgerInventory on DriftLedgerProjection {
  Future<void> _projectInventory() async {
    final quantities = <String, double>{};
    final localIds = <String, String>{};
    final movementRows = _rows('stock_movements');
    final reversedMovements = <String, SyncJson>{};
    final issuedLines = <String, SyncJson>{};
    final journalReversals = {
      for (final row in _rows('journals').values)
        if (row['reverses_journal_id'] case final String original)
          original: row['id'],
    };
    for (final row in movementRows.values) {
      if (row['reverses_movement_id'] case final String original) {
        if (reversedMovements.putIfAbsent(original, () => row) != row) {
          throw const FormatException(
            'Ledger stock movement has multiple reversals',
          );
        }
      }
      if (row['voucher_line_id'] case final String line) {
        if (issuedLines.putIfAbsent(line, () => row) != row) {
          throw const FormatException(
            'Ledger voucher line has multiple stock movements',
          );
        }
      }
    }
    for (final row in _rows('voucher_lines').values) {
      final voucher = _rows('vouchers')[row['voucher_id']]!;
      if (row['inventory_item_id'] != null &&
          const {'posted', 'voided'}.contains(voucher['status']) &&
          !issuedLines.containsKey(row['id'])) {
        throw const FormatException(
          'Ledger voucher posting is missing a stock movement',
        );
      }
    }
    for (final MapEntry(key: id, value: row) in movementRows.entries) {
      final line = _rows('voucher_lines')[row['voucher_line_id']];
      final voucher = _reference('vouchers', line?['voucher_id']);
      final generated = voucher == null
          ? null
          : 'stk_${voucher}_${_integer(line!['line_no']) - 1}';
      final local =
          generated != null && _localIds['stock_ledger']!.contains(generated)
          ? generated
          : _local('stock_ledger', id);
      localIds[id] = local;
    }
    for (final MapEntry(key: id, value: row) in movementRows.entries) {
      final local = localIds[id]!;
      final item = _reference('inventory_items', row['inventory_item_id'])!;
      final journal = _rows('journals')[row['journal_id']];
      _reference('journals', row['journal_id']);
      final line = _rows('voucher_lines')[row['voucher_line_id']];
      _reference('voucher_lines', row['voucher_line_id']);
      final reversed = _rows('stock_movements')[row['reverses_movement_id']];
      _reference('stock_movements', row['reverses_movement_id']);
      final voucher = _reference(
        'vouchers',
        journal?['voucher_id'] ??
            _rows('journals')[reversed?['journal_id']]?['voucher_id'],
      );
      final delta = _number(row['quantity_delta']);
      if (line != null &&
          (line['voucher_id'] != journal?['voucher_id'] ||
              line['inventory_item_id'] != row['inventory_item_id'] ||
              _number(line['quantity']) != delta.abs())) {
        throw const FormatException(
          'Ledger stock movement does not match its voucher line',
        );
      }
      final journalReversal = journalReversals[row['journal_id']];
      if (journalReversal != null &&
          reversedMovements[id]?['journal_id'] != journalReversal) {
        throw const FormatException(
          'Ledger journal reversal is missing a stock reversal',
        );
      }
      final kind = row['movement_kind'];
      final type = switch (kind) {
        'opening' || 'receipt' when delta > 0 => 'inward',
        'issue' when delta < 0 => 'outward',
        'wastage' when delta < 0 => 'wastage',
        'adjustment' when delta != 0 => 'adjustment',
        'reversal'
            when reversed != null &&
                reversed['inventory_item_id'] == row['inventory_item_id'] &&
                delta == -_number(reversed['quantity_delta']) =>
          delta > 0 ? 'inward' : 'outward',
        _ => throw const FormatException('Invalid Ledger stock movement'),
      };
      await _guard('stock_ledger', local);
      final existing =
          await (db.select(
                db.stockLedger,
              )..where((r) => r.companyId.equals(company) & r.id.equals(local)))
              .getSingleOrNull();
      final hasHostedReversal = reversedMovements.containsKey(id);
      if (!hasHostedReversal &&
          _pendingReversals.contains(row['journal_id']) &&
          existing?.isDeleted == true) {
        continue;
      }
      quantities[local] = delta;
      final created = _date(row['created_at']);
      await db
          .into(db.stockLedger)
          .insertOnConflictUpdate(
            StockLedgerCompanion.insert(
              id: local,
              companyId: Value(company),
              itemId: item,
              voucherId: Value(voucher),
              transactionType: type,
              quantity: type == 'adjustment' ? delta : delta.abs(),
              unitCostInCents: Value(
                _integer(
                  row['unit_cost_minor'] ?? line?['unit_price_minor'] ?? 0,
                ),
              ),
              totalCostInCents: Value(
                _integer(
                  row['extended_cost_minor'] ?? line?['line_total_minor'] ?? 0,
                ),
              ),
              note: Value(row['note'] as String?),
              date: _date(row['effective_on']),
              isDeleted: const Value(false),
              createdAt: Value(created),
              updatedAt: Value(created),
              remoteUpdatedAt: Value(created),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
    }

    final localRows =
        await (db.select(db.stockLedger)
              ..where(
                (r) => r.companyId.equals(company) & r.isDeleted.equals(false),
              )
              ..orderBy([
                (r) => OrderingTerm.asc(r.date),
                (r) => OrderingTerm.asc(r.createdAt),
                (r) => OrderingTerm.asc(r.id),
              ]))
            .get();
    final running = <String, double>{};
    final localRunning = <String, double>{};
    for (final row in localRows) {
      final inferred =
          row.runningStockQuantity - (localRunning[row.itemId] ?? 0);
      localRunning[row.itemId] = row.runningStockQuantity;
      final delta =
          quantities[row.id] ??
          _pendingStock[_wireId('stock_ledger', row.id)] ??
          switch (row.transactionType) {
            'outward' || 'wastage' => -row.quantity.abs(),
            'adjustment' when row.quantity > 0 && inferred < 0 => -row.quantity,
            _ => row.quantity,
          };
      final balance = (running[row.itemId] ?? 0) + delta;
      running[row.itemId] = balance;
      if (row.runningStockQuantity != balance) {
        await (db.update(db.stockLedger)
              ..where((r) => r.companyId.equals(company) & r.id.equals(row.id)))
            .write(StockLedgerCompanion(runningStockQuantity: Value(balance)));
      }
    }
    final items = {
      ...running.keys,
      for (final row in movementRows.values)
        _local('inventory_items', row['inventory_item_id'] as String),
    };
    for (final id in items) {
      await (db.update(
        db.inventoryItems,
      )..where((r) => r.companyId.equals(company) & r.id.equals(id))).write(
        InventoryItemsCompanion(currentStockQuantity: Value(running[id] ?? 0)),
      );
    }
  }
}

extension _LedgerAudit on DriftLedgerProjection {
  Future<void> _projectAudit(Set<String> changed) async {
    final audit = AuditService(db);
    for (final id in changed) {
      final row = _rows('audit_events')[id]!;
      if (_integer(row['detail_version']) != 1 ||
          !const {'user', 'system'}.contains(row['actor_kind']) ||
          (row['details'] != null && row['details'] is! Map)) {
        throw const FormatException('Unsupported Ledger audit event');
      }
      _date(row['occurred_at']);
      final action = switch (row['action']) {
        'post' || 'stock_movement' => AuditAction.insert,
        'reverse' => AuditAction.voided,
        'draft' ||
        'issue' ||
        'workspace' ||
        'master' ||
        'document' => AuditAction.update,
        _ => throw const FormatException('Unsupported Ledger audit action'),
      };
      // Append to the existing device chain. Keep hosted identity, operation,
      // action and occurrence time in the audit payload.
      await audit.recordLog(
        companyId: company,
        userId: row['actor_user_id'] as String? ?? 'system',
        entityType: row['subject_type'] as String,
        entityId: row['subject_id'] as String,
        action: action,
        newState: row,
      );
    }
  }

  Future<void> _recalculateBalances() async {
    final totals = await readLedgerPartyBalances(db, company);
    for (final MapEntry(key: party, value: total) in totals.entries) {
      await (db.update(db.parties)..where(
            (r) =>
                r.companyId.equals(company) &
                r.id.equals(party) &
                r.netBalanceInCents.isNotValue(total),
          ))
          .write(PartiesCompanion(netBalanceInCents: Value(total)));
    }
    await refreshLedgerAccountBalances(db, company, preserveUnlinked: true);
  }
}
