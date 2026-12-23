import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/database.dart';
import '../../data/local/workspace_erasure.dart';
import '../services/browser_lock.dart';

typedef WorkspaceSyncSession = ({String userId, String generation});
typedef SyncJson = Map<String, dynamic>;

const pendingGuestWorkspaceTransferKey = 'guest_workspace_transfer_pending';
const defaultExpenseWalletKey = 'default_expense_wallet';
const defaultExpenseWalletSyncKey = 'default_expense_wallet_sync';

Future<Map<String, String>> readDefaultWalletPreferences(
  AppDatabase db,
  String workspace,
) async {
  final rows =
      await (db.select(db.userPreferences)..where(
            (row) =>
                row.profileId.equals(workspace) &
                row.key.isIn([
                  defaultExpenseWalletKey,
                  defaultExpenseWalletSyncKey,
                ]),
          ))
          .get();
  return {for (final row in rows) row.key: row.value};
}

Future<void> writeDefaultWalletPreference(
  AppDatabase db,
  String workspace,
  String? walletId, {
  required bool pending,
}) async {
  final preferences = db.userPreferences;
  if (walletId == null) {
    await (db.delete(preferences)..where(
          (row) =>
              row.profileId.equals(workspace) &
              row.key.equals(defaultExpenseWalletKey),
        ))
        .go();
  } else {
    await db
        .into(preferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion.insert(
            key: defaultExpenseWalletKey,
            profileId: Value(workspace),
            value: walletId,
            updatedAt: Value(DateTime.now()),
          ),
        );
  }
  await db
      .into(preferences)
      .insertOnConflictUpdate(
        UserPreferencesCompanion.insert(
          key: defaultExpenseWalletSyncKey,
          profileId: Value(workspace),
          value: pending ? 'pending' : 'synced',
          updatedAt: Value(DateTime.now()),
        ),
      );
}

/// Projection methods run inside the supplied Drift database transaction.
/// Implementations must scope every key lookup and write to workspaceId.
abstract interface class WorkspaceReplica {
  Future<void> applyBatch(String workspaceId, List<WorkspaceChange> changes);
  Future<void> replaceSnapshot(String workspaceId, List<WorkspaceChange> rows);
  Future<void> confirmOperations(String workspaceId, List<String> operationIds);
  Future<void> clear(String workspaceId);
}

/// A sequence-aware replica can distinguish confirmed facts from optimistic
/// commands that are still ahead of the snapshot or feed batch.
abstract interface class SequencedWorkspaceReplica implements WorkspaceReplica {
  Future<bool> needsLedgerRecovery(String workspace);
  Future<void> applyAt(
    String workspace,
    List<WorkspaceChange> changes,
    BigInt sequence, {
    bool snapshot = false,
    bool ledgerRecovery = false,
    bool reconcile = false,
  });
}

final class WorkspaceChange {
  final String table;
  final SyncJson key;
  final SyncJson? row;

  const WorkspaceChange(this.table, this.key, this.row);
}

abstract interface class WorkspaceCommandGateway {
  WorkspaceSyncSession? get session;

  Future<SyncJson> submit(
    String workspace,
    String id,
    String kind,
    SyncJson data,
  );
  Future<SyncJson> pull(String workspace, String after);
  Future<SyncJson> snapshot(String workspace);
}

final class SupabaseWorkspaceCommandGateway implements WorkspaceCommandGateway {
  final SupabaseClient client;
  final Duration timeout;

  const SupabaseWorkspaceCommandGateway(
    this.client, {
    this.timeout = const Duration(seconds: 20),
  });

  @override
  WorkspaceSyncSession? get session {
    final current = client.auth.currentSession;
    if (current == null || current.isExpired) return null;
    // The token is compared in memory only. Never persist or log it here.
    return (userId: current.user.id, generation: current.accessToken);
  }

  Future<SyncJson> _rpc(String name, SyncJson arguments) async {
    final result = await client.rpc(name, params: arguments).timeout(timeout);
    return _object(result);
  }

  @override
  Future<SyncJson> submit(
    String workspace,
    String id,
    String kind,
    SyncJson data,
  ) {
    if (kind == 'create_workspace') {
      return _rpc('ledgerpulse_create_workspace', {
        'p_workspace': workspace,
        'p_operation': id,
        'p_type': data['workspace_type'],
        'p_name': data['name'],
        'p_currency': data['currency_code'],
        'p_time_zone': data['time_zone'],
        'p_legal_name': data['legal_name'],
      });
    }
    return _rpc('ledgerpulse_command', {
      'p_workspace': workspace,
      'p_operation': id,
      'p_command': kind,
      'p_data': data,
      'p_protocol': 1,
    });
  }

  @override
  Future<SyncJson> pull(String workspace, String after) =>
      _rpc('ledgerpulse_pull', {
        'p_workspace': workspace,
        'p_after': after,
        'p_limit': 50,
        'p_protocol': 1,
      });

  @override
  Future<SyncJson> snapshot(String workspace) =>
      _rpc('ledgerpulse_snapshot', {'p_workspace': workspace});
}

enum WorkspaceSyncOutcome {
  current,
  suspended,
  conflicted,
  unavailable,
  deleted,
}

/// Durable command and checkpoint driver for the normalized Supabase baseline.
/// Select a workspace before running it. Legacy row-upsert queues are separate.
final class WorkspaceSyncEngine {
  final AppDatabase db;
  final WorkspaceCommandGateway gateway;
  final WorkspaceReplica replica;
  final Future<void> Function(String workspace, SyncJson command)? prepareWrite;

  String? _workspace;
  int _generation = 0;
  Future<void>? _ready;
  Future<WorkspaceSyncOutcome>? _running;

  WorkspaceSyncEngine({
    required this.db,
    required this.gateway,
    required this.replica,
    this.prepareWrite,
  });

  void selectWorkspace(String? workspace) {
    if (workspace != null) _requireUuid(workspace);
    if (workspace == _workspace) return;
    _workspace = workspace;
    _generation++;
  }

  /// Invalidates in-flight work when signing out, switching accounts, or closing.
  void suspend() {
    _workspace = null;
    _generation++;
  }

  Future<void> _initialize() => _ready ??= _createStorage();

  Future<void> prepareStorage() => _initialize();

  Future<int> pendingCount(String workspace) async {
    await _initialize();
    final row = await db
        .customSelect(
          '''SELECT COUNT(*) AS total FROM workspace_command_outbox
         WHERE workspace_id = ? AND reconciled = 0 AND discarded = 0''',
          variables: [Variable(workspace)],
        )
        .getSingle();
    final preferences = await readDefaultWalletPreferences(db, workspace);
    return row.read<int>('total') +
        (_hasPendingDefaultWallet(preferences) ? 1 : 0);
  }

  Future<void> queueDefaultWallet(String workspace) => db.transaction(() async {
    final preferences = await readDefaultWalletPreferences(db, workspace);
    if (!_hasPendingDefaultWallet(preferences)) return;
    final walletId = preferences[defaultExpenseWalletKey];
    if (walletId != null) {
      final unconverted =
          await (db.select(db.syncOutbox)..where(
                (row) =>
                    row.targetTable.equals('exp_wallets') &
                    row.recordId.equals(walletId),
              ))
              .getSingleOrNull();
      if (unconverted != null) return;
    }
    await enqueue(
      workspace: workspace,
      operationId: const Uuid().v4(),
      kind: 'set_default_wallet',
      data: {'wallet_id': walletId},
      applyLocal: () =>
          writeDefaultWalletPreference(db, workspace, walletId, pending: false),
    );
  });

  Future<bool> isReconciled(String workspace) async {
    if (await checkpoint(workspace) == null) return false;
    final pending = await db
        .customSelect(
          'SELECT 1 FROM workspace_command_outbox '
          'WHERE workspace_id = ? AND reconciled = 0 LIMIT 1',
          variables: [Variable(workspace)],
        )
        .getSingleOrNull();
    return pending == null;
  }

  Future<void> finishGuestTransfer(String workspace, String guest) =>
      db.transaction(() async {
        if (!await isReconciled(workspace)) {
          throw StateError(
            'Guest workspace commands have not been reconciled.',
          );
        }
        await (db.delete(db.userPreferences)..where(
              (row) =>
                  row.key.equals(pendingGuestWorkspaceTransferKey) &
                  row.profileId.equals(workspace) &
                  row.value.equals(guest),
            ))
            .go();
      });

  Future<void> _createStorage() => db.transaction(() async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS workspace_command_outbox (
        ordinal INTEGER PRIMARY KEY AUTOINCREMENT,
        workspace_id TEXT NOT NULL,
        operation_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        accepted_sequence TEXT,
        rejection_code TEXT,
        reconciled INTEGER NOT NULL DEFAULT 0,
        discarded INTEGER NOT NULL DEFAULT 0,
        UNIQUE (workspace_id, operation_id)
      )
    ''');
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS workspace_command_checkpoint (
        workspace_id TEXT PRIMARY KEY,
        sequence TEXT NOT NULL
      )
    ''');
    await db.customStatement('''
      CREATE INDEX IF NOT EXISTS workspace_command_outbox_order
      ON workspace_command_outbox (workspace_id, ordinal)
    ''');
  });

  /// Persist the optimistic edit and immutable command together. Reusing an ID
  /// for identical pending work is a no-op. Use a fresh UUID for each new intent.
  Future<void> enqueue({
    required String workspace,
    required String operationId,
    required String kind,
    required SyncJson data,
    required Future<void> Function() applyLocal,
  }) async {
    _requireUuid(db.userId);
    _requireUuid(workspace);
    _requireUuid(operationId);
    if (!_commands.contains(kind)) throw ArgumentError.value(kind, 'kind');
    final payload = jsonEncode(_canonicalJson(data));
    if (utf8.encode(payload).length > 120000) {
      throw ArgumentError('Workspace command is too large.');
    }
    await _initialize();
    await db.transaction(() async {
      if (await isWorkspaceErased(db, workspace)) {
        throw StateError('Workspace was permanently deleted.');
      }
      final previous = await _operation(workspace, operationId);
      if (previous != null) {
        if (previous.read<String>('kind') != kind ||
            previous.read<String>('payload') != payload) {
          throw StateError('Operation ID is already in use.');
        }
        return;
      }
      await db.customStatement(
        '''
        INSERT INTO workspace_command_outbox
          (workspace_id, operation_id, kind, payload) VALUES (?, ?, ?, ?)
      ''',
        [workspace, operationId, kind, payload],
      );
      await applyLocal();
    });
  }

  /// Conflict resolution must explicitly discard the rejected optimistic edit.
  /// A replacement is a separate command with current revisions and a fresh ID.
  Future<void> discardRejected({
    required String workspace,
    required String operationId,
    required Future<void> Function() discardLocal,
  }) async {
    await _initialize();
    await db.transaction(() async {
      final row = await _operation(workspace, operationId);
      if (row == null ||
          row.readNullable<String>('rejection_code') == null ||
          row.read<int>('discarded') != 0) {
        throw StateError('No rejected command to discard.');
      }
      await discardLocal();
      await db.customStatement(
        '''
        UPDATE workspace_command_outbox SET discarded = 1
        WHERE workspace_id = ? AND operation_id = ?
      ''',
        [workspace, operationId],
      );
    });
  }

  Future<QueryRow?> _operation(String workspace, String operationId) => db
      .customSelect(
        '''
        SELECT * FROM workspace_command_outbox
        WHERE workspace_id = ? AND operation_id = ?
      ''',
        variables: [Variable(workspace), Variable(operationId)],
      )
      .getSingleOrNull();

  Future<String?> rejectionFor(String workspace, String operationId) async {
    await _initialize();
    final row = await _operation(workspace, operationId);
    return row?.read<int>('discarded') == 0
        ? row?.readNullable<String>('rejection_code')
        : null;
  }

  Future<BigInt?> checkpoint(String workspace) async {
    await _initialize();
    final row = await db
        .customSelect(
          '''
      SELECT sequence FROM workspace_command_checkpoint WHERE workspace_id = ?
    ''',
          variables: [Variable(workspace)],
        )
        .getSingleOrNull();
    return row == null ? null : _sequence(row.read<String>('sequence'));
  }

  Future<bool> hasPendingCreation(
    String workspace, {
    bool unacceptedOnly = false,
  }) async {
    await _initialize();
    final operation = await db
        .customSelect(
          '''SELECT operation_id FROM workspace_command_outbox
         WHERE workspace_id = ? AND kind = 'create_workspace'
           AND reconciled = 0 AND discarded = 0
           AND (? = 0 OR accepted_sequence IS NULL) LIMIT 1''',
          variables: [Variable(workspace), Variable(unacceptedOnly ? 1 : 0)],
        )
        .getSingleOrNull();
    return operation != null;
  }

  Future<bool> hasPendingCategoryWrite(
    String workspace,
    String category,
  ) async {
    await _initialize();
    return await _pendingCategoryWrite(db, workspace, category) != null;
  }

  /// Account for earlier commands queued before their revisions arrive locally.
  Future<int> nextEditRevision(
    String workspace,
    int localRevision, {
    String? walletId,
    String? entityTable,
    String? entityId,
  }) async {
    await _initialize();
    final table = entityTable ?? (walletId != null ? 'expense_wallets' : null);
    final id = entityId ?? walletId;
    final row = await db
        .customSelect(
          r'''
      SELECT MAX(COALESCE(json_extract(payload, '$.expected_revision'), 0) + 1)
        AS queued_revision
      FROM workspace_command_outbox
      WHERE workspace_id = ? AND reconciled = 0 AND discarded = 0
        AND ((? IS NULL AND kind IN
              ('create_workspace', 'rename_workspace', 'set_workspace_currency', 'workspace_state'))
          OR (kind = 'write_entity'
              AND json_extract(payload, '$.table') = ?
              AND json_extract(payload, '$.id') = ?))
      ''',
          variables: [
            Variable(workspace),
            Variable<String>(id),
            Variable<String>(table),
            Variable<String>(id),
          ],
        )
        .getSingle();
    final queuedRevision = row.readNullable<int>('queued_revision');
    return queuedRevision != null && queuedRevision > localRevision
        ? queuedRevision
        : localRevision;
  }

  Future<bool> retryConflictedCategoryVisibilityChange(String workspace) async {
    return db.transaction(() async {
      final pending = await db
          .customSelect(
            '''SELECT * FROM workspace_command_outbox
           WHERE workspace_id = ? AND accepted_sequence IS NULL AND discarded = 0
           ORDER BY ordinal LIMIT 1''',
            variables: [Variable(workspace)],
          )
          .getSingleOrNull();
      if (pending == null ||
          pending.readNullable<String>('rejection_code') != '40001' ||
          pending.read<String>('kind') != 'write_entity') {
        return false;
      }
      final data = _object(jsonDecode(pending.read<String>('payload')));
      if (data['table'] != 'expense_categories') return false;
      final fields = _object(data['fields']);
      if (fields['deleted_at'] != true && !fields.containsKey('archived_at')) {
        return false;
      }
      if (data['expected_revision'] != 0 &&
          fields.keys.any(
            (key) => key != 'archived_at' && key != 'deleted_at',
          )) {
        return false;
      }
      final category =
          await (db.select(db.expenseCategories)..where(
                (row) =>
                    row.profileId.equals(workspace) &
                    row.id.equals(data['id'] as String),
              ))
              .getSingleOrNull();
      if (category == null ||
          category.revision <= (data['expected_revision'] as int)) {
        return false;
      }
      final newerEdit =
          await (db.select(db.syncOutbox)..where(
                (row) =>
                    row.targetTable.equals('exp_categories') &
                    row.recordId.equals(category.id),
              ))
              .getSingleOrNull();
      if (newerEdit != null) {
        await db.customStatement(
          '''UPDATE workspace_command_outbox SET discarded = 1
             WHERE workspace_id = ? AND operation_id = ?''',
          [workspace, pending.read<String>('operation_id')],
        );
        return true;
      }
      final deleted = fields['deleted_at'] == true;
      final archivedAt = DateTime.tryParse(
        fields['archived_at']?.toString() ?? '',
      );
      if (fields['archived_at'] != null && archivedAt == null) return false;
      await (db.update(db.expenseCategories)..where(
            (row) =>
                row.profileId.equals(workspace) & row.id.equals(category.id),
          ))
          .write(
            ExpenseCategoriesCompanion(
              isDeleted: deleted ? const Value(true) : const Value.absent(),
              archivedAt: Value(archivedAt),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      await db.customStatement(
        '''UPDATE workspace_command_outbox
           SET operation_id = ?, payload = ?, rejection_code = NULL
           WHERE workspace_id = ? AND operation_id = ?''',
        [
          const Uuid().v4(),
          jsonEncode(
            _canonicalJson({
              'table': 'expense_categories',
              'id': category.id,
              'expected_revision': category.revision,
              'fields': {
                if (deleted) 'deleted_at': true,
                if (fields.containsKey('archived_at'))
                  'archived_at': fields['archived_at'],
              },
            }),
          ),
          workspace,
          pending.read<String>('operation_id'),
        ],
      );
      return true;
    });
  }

  Future<WorkspaceSyncOutcome> synchronize() async {
    // Concurrent callers may request another workspace while a previous RPC is
    // outstanding. Wait for that run, then capture the currently selected scope.
    while (_running != null) {
      final running = _running!;
      try {
        await running;
      } catch (_) {
        // The original caller receives this failure.
      }
    }
    final workspace = _workspace;
    final session = gateway.session;
    if (workspace == null || session == null || session.userId != db.userId) {
      return WorkspaceSyncOutcome.suspended;
    }
    final generation = _generation;
    void ensureScope() {
      if (generation != _generation || session != gateway.session) {
        throw const _ScopeChanged();
      }
    }

    final run = withBrowserLock(
      'workspace-sync:${session.userId}:$workspace',
      () => _synchronize(workspace, session.userId, ensureScope),
    );
    _running = run;
    try {
      return await run;
    } finally {
      if (identical(_running, run)) _running = null;
    }
  }

  Future<WorkspaceSyncOutcome> _synchronize(
    String workspace,
    String actor,
    void Function() ensureScope,
  ) async {
    try {
      await _initialize();
      ensureScope();
      if (await isWorkspaceErased(db, workspace)) {
        return WorkspaceSyncOutcome.deleted;
      }
      final blocked = await _push(workspace, ensureScope);
      final guestTransfer =
          await (db.select(db.userPreferences)..where(
                (row) =>
                    row.key.equals(pendingGuestWorkspaceTransferKey) &
                    row.profileId.equals(workspace),
              ))
              .getSingleOrNull();
      ensureScope();
      if (blocked && guestTransfer != null) {
        return WorkspaceSyncOutcome.conflicted;
      }
      // A rejected creation means the workspace does not exist on the server
      // yet. Pulling it would mistake its absence for loss of access.
      if (blocked &&
          await hasPendingCreation(workspace, unacceptedOnly: true)) {
        ensureScope();
        return WorkspaceSyncOutcome.conflicted;
      }
      final outcome = await _pull(workspace, actor, ensureScope);
      return blocked && outcome == WorkspaceSyncOutcome.current
          ? WorkspaceSyncOutcome.conflicted
          : outcome;
    } on _ScopeChanged {
      return WorkspaceSyncOutcome.suspended;
    } catch (_) {
      try {
        ensureScope();
      } on _ScopeChanged {
        return WorkspaceSyncOutcome.suspended;
      }
      rethrow;
    }
  }

  Future<bool> _canRetryCorrectedVoucherPosting(
    String workspace,
    SyncJson payload,
  ) async {
    final voucherId = payload['voucher_id'];
    if (voucherId is! String) return false;

    final voucher = await (db.select(
      db.vouchers,
    )..where((row) => row.id.equals(voucherId))).getSingleOrNull();
    if (voucher == null || voucher.isDeleted || voucher.status != 'posted') {
      return false;
    }
    final company =
        await (db.select(db.companies)..where(
              (row) =>
                  row.id.equals(voucher.companyId) &
                  (row.profileId.equals(workspace) | row.id.equals(workspace)),
            ))
            .getSingleOrNull();
    if (company == null) return false;

    final partyId = voucher.partyId;
    if (partyId == null ||
        !const {
          'sales',
          'receipt',
          'purchase',
          'payment',
        }.contains(voucher.type)) {
      return false;
    }
    final party =
        await (db.select(db.parties)..where(
              (row) =>
                  row.id.equals(partyId) &
                  row.companyId.equals(voucher.companyId) &
                  row.isDeleted.equals(false),
            ))
            .getSingleOrNull();
    if (party == null) return false;

    final sourceId = voucher.sourceVoucherId;
    if (sourceId == null) return true;
    final source =
        await (db.select(db.vouchers)..where(
              (row) =>
                  row.id.equals(sourceId) &
                  row.companyId.equals(voucher.companyId),
            ))
            .getSingleOrNull();
    if (source == null || source.isDeleted || source.partyId != partyId) {
      return false;
    }
    if (voucher.type == 'receipt' || voucher.type == 'payment') {
      final expectedSourceType = voucher.type == 'receipt'
          ? 'sales'
          : 'purchase';
      return source.status == 'posted' && source.type == expectedSourceType;
    }
    return source.status == 'issued' &&
        ((voucher.type == 'sales' &&
                const {'sales_order', 'estimate'}.contains(source.type)) ||
            (voucher.type == 'purchase' && source.type == 'purchase_order'));
  }

  Future<bool> _push(String workspace, void Function() ensureScope) async {
    final pending = await db
        .customSelect(
          '''
      SELECT * FROM workspace_command_outbox
      WHERE workspace_id = ? AND accepted_sequence IS NULL AND discarded = 0
      ORDER BY ordinal
    ''',
          variables: [Variable(workspace)],
        )
        .get();
    var hasBlockedCommand = false;
    for (final row in pending) {
      ensureScope();
      final rejection = row.readNullable<String>('rejection_code');
      final kind = row.read<String>('kind');
      final payload = _object(jsonDecode(row.read<String>('payload')));
      // These values are accepted after the currency and wallet migrations.
      final fields = payload['fields'];
      final retryCorrectedPosting =
          rejection == '23514' &&
          kind == 'post_journal' &&
          await _canRetryCorrectedVoucherPosting(workspace, payload);
      final retryAfterMigration =
          rejection == '23514' &&
          (retryCorrectedPosting ||
              (kind == 'create_workspace' &&
                  const {
                    'AED',
                    'CAD',
                    'AUD',
                    'SGD',
                  }.contains(payload['currency_code'])) ||
              (kind == 'write_entity' &&
                  payload['table'] == 'expense_wallets' &&
                  fields is Map &&
                  const {
                    'debit_card',
                    'liability_card',
                  }.contains(fields['wallet_type'])));
      if (rejection != null && !retryAfterMigration) {
        hasBlockedCommand = true;
        if (kind == 'post_journal') continue;
        return true;
      }
      final id = row.read<String>('operation_id');
      try {
        final posting = switch (kind) {
          'post_journal' => payload,
          'replace_journal' => _object(payload['replacement']),
          _ => null,
        };
        final receipt = posting?['receipt_object_key'];
        final ledgerReceipt =
            receipt is String ||
            (payload['table'] == 'ledger_vouchers' &&
                fields is Map &&
                fields['receipt_object_key'] is String);
        try {
          if (kind == 'write_entity') {
            await prepareWrite?.call(workspace, payload);
          }
          if (receipt is String) {
            await prepareWrite?.call(workspace, {
              'fields': {'receipt_object_key': receipt},
            });
          }
        } catch (_) {
          ensureScope();
          // Leave the command retryable, and still pull other devices' postings.
          if (ledgerReceipt) return true;
          rethrow;
        }
        ensureScope();
        final response = await gateway.submit(workspace, id, kind, payload);
        ensureScope();
        final sequence = _sequence(response['sequence']);
        if (sequence == BigInt.zero) {
          throw const FormatException('Invalid receipt');
        }
        await db.transaction(() async {
          ensureScope();
          await db.customStatement(
            '''
            UPDATE workspace_command_outbox
            SET accepted_sequence = ?, rejection_code = NULL
            WHERE workspace_id = ? AND operation_id = ?
          ''',
            [sequence.toString(), workspace, id],
          );
          ensureScope();
        });
      } on PostgrestException catch (error) {
        ensureScope();
        final code = error.code;
        if (_isAuthenticationError(code)) throw const _ScopeChanged();
        if (kind == 'set_default_wallet' &&
            code == '22023' &&
            error.message == 'unsupported command') {
          // During rollout an older server can still accept the other edits.
          continue;
        }
        // The command RPC also uses 40001 for expected revision conflicts.
        // A database serialization failure must leave the command retryable.
        if (code == '40001' && !_revisionConflicts.contains(error.message)) {
          rethrow;
        }
        final readOnlyWorkspace =
            code == '42501' && error.message == 'workspace is read-only';
        if (code == '42501' && !readOnlyWorkspace) return true;
        if (!readOnlyWorkspace &&
            !const {
              '40001',
              '23505',
              '23503',
              '23514',
              '22023',
              '0A000',
            }.contains(code)) {
          rethrow;
        }
        await db.transaction(() async {
          ensureScope();
          await db.customStatement(
            '''
            UPDATE workspace_command_outbox SET rejection_code = ?
            WHERE workspace_id = ? AND operation_id = ?
          ''',
            [code, workspace, id],
          );
          ensureScope();
        });
        hasBlockedCommand = true;
        if (kind == 'post_journal') continue;
        return true;
      }
    }
    return hasBlockedCommand;
  }

  Future<WorkspaceSyncOutcome> _pull(
    String workspace,
    String actor,
    void Function() ensureScope,
  ) async {
    try {
      final saved = await checkpoint(workspace);
      final projection = replica;
      final recover =
          saved != null &&
          projection is SequencedWorkspaceReplica &&
          await projection.needsLedgerRecovery(workspace);
      final confirmed = recover || saved == null
          ? await _snapshot(
              workspace,
              actor,
              ensureScope,
              recoveryFloor: recover ? saved : null,
            )
          : saved;
      if (confirmed == null) return WorkspaceSyncOutcome.deleted;
      var cursor = confirmed;
      while (true) {
        ensureScope();
        final page = await gateway.pull(workspace, cursor.toString());
        ensureScope();
        switch (page['status']) {
          case 'deleted':
            await db.transaction(() async {
              ensureScope();
              await replica.clear(workspace);
              final head = _sequence(page['head']);
              // Keep a snapshot requirement through a later workspace restore.
              await _recordCheckpoint(workspace, head, retainCursor: false);
              ensureScope();
            });
            return WorkspaceSyncOutcome.deleted;
          case 'resnapshot':
            return await _snapshot(workspace, actor, ensureScope) == null
                ? WorkspaceSyncOutcome.deleted
                : WorkspaceSyncOutcome.current;
          case 'ok':
            break;
          default:
            throw const FormatException('Unknown workspace feed status');
        }
        final head = _sequence(page['head']);
        final batches = page['batches'] as List;
        if (head < cursor || (batches.isEmpty && head != cursor)) {
          throw const FormatException('Workspace feed is incomplete');
        }
        if (batches.isEmpty) {
          await db.transaction(() async {
            ensureScope();
            await _recordCheckpoint(workspace, head, refreshProjection: true);
            ensureScope();
          });
        }
        for (final item in batches) {
          final batch = _object(item);
          final next = _sequence(batch['sequence']);
          if (next != cursor + BigInt.one || next > head) {
            throw const FormatException('Workspace feed sequence has a gap');
          }
          final changes = (batch['changes'] as List)
              .map((item) => _checkedChange(_object(item), workspace, actor))
              .toList(growable: false);
          await db.transaction(() async {
            ensureScope();
            if (projection is SequencedWorkspaceReplica) {
              await projection.applyAt(workspace, changes, next);
            } else {
              await replica.applyBatch(workspace, changes);
            }
            await _recordCheckpoint(workspace, next);
            ensureScope();
          });
          cursor = next;
        }
        if (cursor == head) return WorkspaceSyncOutcome.current;
      }
    } on PostgrestException catch (error) {
      ensureScope();
      if (_isAuthenticationError(error.code)) throw const _ScopeChanged();
      if (error.code != '42501') rethrow;
      await db.transaction(() async {
        ensureScope();
        await replica.clear(workspace);
        await db.customStatement(
          'DELETE FROM workspace_command_checkpoint WHERE workspace_id = ?',
          [workspace],
        );
        ensureScope();
      });
      return WorkspaceSyncOutcome.unavailable;
    }
  }

  Future<BigInt?> _snapshot(
    String workspace,
    String actor,
    void Function() ensureScope, {
    BigInt? recoveryFloor,
  }) async {
    ensureScope();
    final snapshot = await gateway.snapshot(workspace);
    ensureScope();
    if (snapshot['protocol'] != 1) {
      throw const FormatException('Unknown snapshot protocol');
    }
    final root = _object(snapshot['workspace']);
    final head = _sequence(snapshot['head']);
    if (recoveryFloor != null &&
        (root['workspace_type'] != 'ledger' || head < recoveryFloor)) {
      throw const FormatException(
        'Ledger recovery snapshot does not cover the saved checkpoint',
      );
    }
    final rows = [
      _checkedChange(
        {
          'table': 'workspaces',
          'key': {'id': root['id']},
          'row': root,
        },
        workspace,
        actor,
      ),
    ];
    final deleted = root['lifecycle_state'] == 'deleted';
    final tables = _object(snapshot['tables']);
    if (deleted && tables.isNotEmpty) {
      throw const FormatException('Deleted workspace contains financial data');
    }
    if (!deleted &&
        root['workspace_type'] == 'ledger' &&
        (_tables
                .where((table) => table.startsWith('ledger_'))
                .any((table) => tables[table] is! List) ||
            (tables['ledger_profiles'] as List).length != 1)) {
      throw const FormatException('Incomplete Ledger snapshot');
    }
    for (final entry in tables.entries) {
      if (!_tables.contains(entry.key) || entry.key == 'workspaces') {
        throw const FormatException('Unknown snapshot table');
      }
      for (final value in entry.value as List) {
        final row = _object(value);
        rows.add(
          _checkedChange(
            {'table': entry.key, 'key': _rowKey(entry.key, row), 'row': row},
            workspace,
            actor,
          ),
        );
      }
    }
    // JSON object order from PostgreSQL is not a foreign-key ordering contract.
    rows.sort(
      (a, b) => _tables.indexOf(a.table).compareTo(_tables.indexOf(b.table)),
    );
    await db.transaction(() async {
      ensureScope();
      if (deleted) {
        await replica.clear(workspace);
      } else if (replica case final SequencedWorkspaceReplica projection) {
        await projection.applyAt(
          workspace,
          rows,
          head,
          snapshot: true,
          ledgerRecovery: recoveryFloor != null,
        );
      } else {
        await replica.replaceSnapshot(workspace, rows);
      }
      await _recordCheckpoint(workspace, head, retainCursor: !deleted);
      ensureScope();
    });
    return deleted ? null : head;
  }

  Future<void> _recordCheckpoint(
    String workspace,
    BigInt sequence, {
    bool retainCursor = true,
    bool refreshProjection = false,
  }) async {
    if (retainCursor) {
      await db.customStatement(
        '''
        INSERT INTO workspace_command_checkpoint (workspace_id, sequence)
        VALUES (?, ?) ON CONFLICT (workspace_id) DO UPDATE SET sequence = excluded.sequence
      ''',
        [workspace, sequence.toString()],
      );
    } else {
      await db.customStatement(
        'DELETE FROM workspace_command_checkpoint WHERE workspace_id = ?',
        [workspace],
      );
    }
    // Retain the accepted operation locally so a later retry of a completed
    // intent cannot re-apply its optimistic effect. No client-side TTL yet.
    final eligible = await db
        .customSelect(
          '''
      SELECT operation_id, accepted_sequence FROM workspace_command_outbox
      WHERE workspace_id = ? AND accepted_sequence IS NOT NULL AND reconciled = 0
    ''',
          variables: [Variable(workspace)],
        )
        .get();
    final confirmed = [
      for (final row in eligible)
        if (_sequence(row.read<String>('accepted_sequence')) <= sequence)
          row.read<String>('operation_id'),
    ];
    final deletedLedger =
        !retainCursor &&
        await (db.select(db.profiles)..where(
                  (row) =>
                      row.id.equals(workspace) &
                      row.profileType.equals('ledger'),
                ))
                .getSingleOrNull() !=
            null;
    if (confirmed.isNotEmpty && !deletedLedger) {
      if (replica case final SequencedWorkspaceReplica projection
          when refreshProjection) {
        await projection.applyAt(
          workspace,
          const [],
          sequence,
          reconcile: true,
        );
      }
      await replica.confirmOperations(workspace, confirmed);
      for (final id in confirmed) {
        await db.customStatement(
          '''
          UPDATE workspace_command_outbox SET reconciled = 1
          WHERE workspace_id = ? AND operation_id = ?
        ''',
          [workspace, id],
        );
      }
    }
  }
}

class _ScopeChanged implements Exception {
  const _ScopeChanged();
}

Future<QueryRow?> _pendingCategoryWrite(
  AppDatabase db,
  String workspace,
  String category, {
  bool unacceptedOnly = false,
}) => db
    .customSelect(
      r'''SELECT operation_id FROM workspace_command_outbox
         WHERE workspace_id = ? AND kind = 'write_entity'
           AND json_extract(payload, '$.table') = 'expense_categories'
           AND json_extract(payload, '$.id') = ?
           AND reconciled = 0 AND discarded = 0
           AND (? = 0 OR accepted_sequence IS NULL)
         ORDER BY ordinal LIMIT 1''',
      variables: [
        Variable(workspace),
        Variable(category),
        Variable(unacceptedOnly ? 1 : 0),
      ],
    )
    .getSingleOrNull();

Future<bool> hasUnacceptedCategoryWrite(
  AppDatabase db,
  String workspace,
  String category,
) async {
  final storage = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'workspace_command_outbox'",
      )
      .getSingleOrNull();
  if (storage == null) return false;
  return await _pendingCategoryWrite(
        db,
        workspace,
        category,
        unacceptedOnly: true,
      ) !=
      null;
}

bool _isAuthenticationError(String? code) =>
    const {'PGRST301', 'PGRST303', '28000'}.contains(code);

const _revisionConflicts = {
  'entity revision conflict',
  'occurrence revision conflict',
  'voucher revision conflict',
  'workspace revision conflict',
};

const _commands = {
  'create_workspace',
  'rename_workspace',
  'workspace_state',
  'set_workspace_currency',
  'set_default_wallet',
  'write_entity',
  'generate_occurrence',
  'issue_document',
  'remove_draft_line',
  'post_journal',
  'reverse_journal',
  'replace_journal',
  'stock_movement',
};

bool _hasPendingDefaultWallet(Map<String, String> preferences) =>
    preferences[defaultExpenseWalletSyncKey] == 'pending' ||
    (!preferences.containsKey(defaultExpenseWalletSyncKey) &&
        preferences.containsKey(defaultExpenseWalletKey));

Future<void> applyDefaultWalletPreference(
  AppDatabase db,
  String workspace,
  String? walletId,
) async {
  if (_hasPendingDefaultWallet(
    await readDefaultWalletPreferences(db, workspace),
  )) {
    return;
  }
  final unaccepted = await db
      .customSelect(
        '''SELECT 1 FROM workspace_command_outbox
       WHERE workspace_id = ? AND kind = 'set_default_wallet'
         AND accepted_sequence IS NULL AND discarded = 0 LIMIT 1''',
        variables: [Variable(workspace)],
      )
      .getSingleOrNull();
  if (unaccepted != null) return;
  await writeDefaultWalletPreference(db, workspace, walletId, pending: false);
}

const _tables = [
  'workspaces',
  'expense_profiles',
  'ledger_profiles',
  'workspace_memberships',
  'expense_wallets',
  'expense_categories',
  'expense_budgets',
  'expense_recurring_rules',
  'expense_transactions',
  'ledger_parties',
  'ledger_accounts',
  'ledger_inventory_items',
  'ledger_vouchers',
  'ledger_voucher_lines',
  'ledger_journals',
  'ledger_journal_lines',
  'ledger_stock_movements',
  'ledger_audit_events',
];

SyncJson _object(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Expected JSON object');
  }
  return value;
}

Object? _canonicalJson(Object? value) {
  if (value is Map<String, dynamic>) {
    return {
      for (final k in value.keys.toList()..sort()) k: _canonicalJson(value[k]),
    };
  }
  if (value is List) return value.map(_canonicalJson).toList();
  return value;
}

BigInt _sequence(Object? value) {
  if (value is! String || !RegExp(r'^(0|[1-9][0-9]*)$').hasMatch(value)) {
    throw const FormatException('Expected nonnegative decimal sequence');
  }
  return BigInt.parse(value);
}

void _requireUuid(Object? value) {
  if (value is! String ||
      !RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$').hasMatch(value)) {
    throw const FormatException('Expected UUID');
  }
}

SyncJson _rowKey(String table, SyncJson row) => switch (table) {
  'workspace_memberships' => {
    'workspace_id': row['workspace_id'],
    'user_id': row['user_id'],
  },
  'expense_profiles' ||
  'ledger_profiles' => {'workspace_id': row['workspace_id']},
  _ => {'id': row['id']},
};

WorkspaceChange _checkedChange(SyncJson entry, String workspace, String actor) {
  final table = entry['table'];
  if (table is! String || !_tables.contains(table)) {
    throw const FormatException('Unknown workspace table');
  }
  final key = _object(entry['key']);
  final row = entry['row'] == null ? null : _object(entry['row']);
  if (row == null && table != 'ledger_voucher_lines') {
    throw const FormatException('Unexpected hard deletion');
  }
  final expectedKey = _rowKey(table, row ?? key);
  if (key.length != expectedKey.length ||
      expectedKey.entries.any((part) => key[part.key] != part.value)) {
    throw const FormatException('Workspace row key does not match');
  }
  for (final value in expectedKey.values) {
    _requireUuid(value);
  }
  if (row != null) {
    if (table == 'workspaces') {
      if (row['id'] != workspace || row['owner_user_id'] != actor) {
        throw const FormatException(
          'Workspace owner or identity does not match',
        );
      }
    } else if (row['workspace_id'] != workspace) {
      throw const FormatException('Foreign workspace row in change batch');
    }
  }
  return WorkspaceChange(table, key, row);
}
