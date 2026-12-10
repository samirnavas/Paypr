import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/network/drift_workspace_replica.dart';
import 'package:paypr/core/network/workspace_sync_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_ledger_repository.dart';
import 'package:paypr/data/local/outbox_helper.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:uuid/uuid.dart';

import 'ledger_outbound_commands_test.dart' as fixture;

const workspace = fixture.ledger;
const expense = fixture.expense;
const actor = fixture.actor;
const stamp = '2026-11-21T10:00:00Z';
const effective = '2026-11-21';
const uuid = Uuid();
final party = uuid.v4();
final cash = uuid.v4();
final ar = uuid.v4();
final opening = uuid.v4();

void main() {
  test(
    'restores canonical Ledger journals and applies replacements and reversals incrementally',
    () async {
      final remote = await _ledgerWithOpening();
      final db = _memory();
      final sync = _engine(db, remote);
      expect(await sync.synchronize(), WorkspaceSyncOutcome.current);
      expect(await sync.checkpoint(workspace), BigInt.from(4));
      expect(await _partyBalance(db), 500);
      expect(
        (await db.select(db.journals).get()).single.totalAmountInCents,
        500,
      );
      expect(
        (await db.select(db.ledgerEntries).get()).single.id,
        startsWith('open_ar_'),
      );

      final credit = uuid.v4();
      await remote.post(_posting(credit, 250));
      await sync.synchronize();
      final original = (await db.select(db.ledgerEntries).get()).singleWhere(
        (row) => row.id == credit,
      );
      expect(original.amountInCents, 250);
      expect(await _partyBalance(db), 750);

      final replacement = uuid.v4();
      await remote.submit(workspace, uuid.v4(), 'replace_journal', {
        'reversal': _reversal(credit),
        'replacement': _posting(replacement, 175),
      });
      await sync.synchronize();
      expect(await _partyBalance(db), 675);
      expect(
        (await db.select(db.ledgerEntries).get())
            .singleWhere((row) => row.id == credit)
            .isVoided,
        isTrue,
      );
      expect(
        (await db.select(db.journals).get())
            .map((row) => row.totalAmountInCents)
            .toList()
          ..sort(),
        [175, 250, 250, 500],
      );

      await remote.submit(
        workspace,
        uuid.v4(),
        'reverse_journal',
        _reversal(replacement),
      );
      await sync.synchronize();
      expect(await _partyBalance(db), 500);
      final accounts = await db.select(db.accounts).get();
      expect(
        accounts
            .singleWhere((row) => row.id == '${workspace}_acc_ar')
            .currentBalanceInCents,
        500,
      );

      final restored = _memory();
      await _engine(restored, remote).synchronize();
      expect(await _partyBalance(restored), await _partyBalance(db));
      final firstLines = await db.select(db.journalLines).get();
      final restoredLines = await restored.select(restored.journalLines).get();
      expect(
        restoredLines
            .map((line) => (line.id, line.debitInCents, line.creditInCents))
            .toSet(),
        firstLines
            .map((line) => (line.id, line.debitInCents, line.creditInCents))
            .toSet(),
      );
      expect(await _transactions(restored), await _transactions(db));

      final draft = await remote.snapshot(workspace);
      final rows = (draft['tables'] as Map)['ledger_journal_lines'] as List;
      final replica = DriftWorkspaceReplica(db);
      await replica.applyBatch(workspace, [
        for (final row in rows.cast<SyncJson>())
          WorkspaceChange('ledger_journal_lines', {'id': row['id']}, row),
      ]);
      expect(await _transactions(restored), await _transactions(db));

      final repo = DriftLedgerRepository(
        db: restored,
        currentCompanyId: workspace,
        currentUserId: actor,
        autoSync: false,
      );
      addTearDown(repo.dispose);
      final futureEntry = uuid.v4();
      await remote.post(_posting(futureEntry, 55));
      await _engine(restored, remote).synchronize();
      await repo.deleteEntry(futureEntry);
      final staged = (await restored.select(restored.syncOutbox).get())
          .map((row) => jsonDecode(row.payload) as SyncJson)
          .singleWhere((row) => row['kind'] == 'reverse_journal');
      expect(staged['data']['journal_id'], futureEntry);
    },
  );

  test(
    'a failed or unsupported financial batch holds the last applied checkpoint',
    () async {
      final remote = await _ledgerWithOpening();
      final db = _memory();
      final sync = _engine(db, remote);
      await sync.synchronize();
      final journal = uuid.v4();
      await remote.post(_posting(journal, 70));
      remote.omitLastLine = true;
      await expectLater(sync.synchronize(), throwsFormatException);
      expect(await sync.checkpoint(workspace), BigInt.from(4));
      expect(await _partyBalance(db), 500);
      expect(await db.select(db.journals).get(), hasLength(1));
      remote.omitLastLine = false;
      remote.unknownTable = true;
      await expectLater(sync.synchronize(), throwsFormatException);
      expect(await sync.checkpoint(workspace), BigInt.from(4));
      remote.unknownTable = false;
      await sync.synchronize();
      expect(await _partyBalance(db), 570);
      expect(await sync.checkpoint(workspace), BigInt.from(5));
    },
  );

  test(
    'skipped-checkpoint recovery retries after restart and preserves offline records and Expense',
    () async {
      final remote = await _ledgerWithOpening();
      final directory = await Directory.systemTemp.createTemp('ledger-phase1b');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/replica.sqlite');
      final old = AppDatabase(NativeDatabase(file), actor);
      await fixture.setup(old);
      final prior = _engine(old, remote);
      await prior.prepareStorage();
      await old.customStatement(
        'INSERT INTO workspace_command_checkpoint VALUES (?, ?)',
        [workspace, '4'],
      );
      await old.customStatement(
        'INSERT INTO workspace_command_checkpoint VALUES (?, ?)',
        [expense, '27'],
      );
      await old
          .into(old.expenseWallets)
          .insert(
            ExpenseWalletsCompanion.insert(
              id: 'expense-wallet',
              profileId: expense,
              name: 'Expense wallet',
            ),
          );
      final repo = fixture.repository(old, fixture.engine(old, remote));
      await repo.addParty(fixture.party());
      await repo.addEntry(
        fixture.entry().copyWith(receiptPhotoUrl: 'local-receipt.png'),
      );
      // Independent durable command queue: the first unaccepted mutation is
      // rejected and must survive the recovery, along with staged Ledger work.
      final blocked = uuid.v4();
      await prior.enqueue(
        workspace: workspace,
        operationId: blocked,
        kind: 'write_entity',
        data: {
          'table': 'ledger_parties',
          'id': party,
          'expected_revision': 0,
          'fields': {'name': 'Offline'},
        },
        applyLocal: () async {},
      );
      await enqueueMutation(
        db: old,
        table: 'ledger_entries',
        recordId: 'unresolved',
        type: 'UPDATE',
        fullRowMap: {'company_id': fixture.company, 'id': 'unresolved'},
      );
      final queued = await old.select(old.syncOutbox).get();
      remote.rejectOperation = blocked;
      remote.breakSnapshot = true;
      await expectLater(prior.synchronize(), throwsFormatException);
      expect(await prior.checkpoint(workspace), BigInt.from(4));
      expect(
        await DriftWorkspaceReplica(old).needsLedgerRecovery(workspace),
        isTrue,
      );
      expect(
        (await old.select(old.journals).get()).single.id,
        startsWith('jnl_entry_'),
      );
      await old.close();

      remote.breakSnapshot = false;
      final db = AppDatabase(NativeDatabase(file), actor);
      addTearDown(db.close);
      final sync = _engine(db, remote);
      expect(await sync.synchronize(), WorkspaceSyncOutcome.conflicted);
      expect(await sync.rejectionFor(workspace, blocked), '40001');
      expect(
        await DriftWorkspaceReplica(db).needsLedgerRecovery(workspace),
        isFalse,
      );
      expect(await sync.checkpoint(expense), BigInt.from(27));
      expect(
        (await db.select(db.expenseWallets).get()).single.name,
        'Expense wallet',
      );
      expect(await db.select(db.syncOutbox).get(), unorderedEquals(queued));
      expect(await _partyBalance(db), 500);
      expect(
        (await db.select(db.ledgerEntries).get()).any(
          (row) => row.receiptPhotoUrl == 'local-receipt.png',
        ),
        isTrue,
      );
      expect(await db.select(db.journals).get(), hasLength(2));
      final snapshots = remote.snapshots;
      await sync.synchronize();
      expect(remote.snapshots, snapshots);
    },
  );

  test(
    'an acknowledged posting is reconciled only after its canonical facts are present',
    () async {
      final remote = await _ledgerWithOpening();
      final db = _memory();
      final sync = _engine(db, remote);
      await sync.synchronize();
      final journal = uuid.v4();
      final operation = uuid.v4();
      await sync.enqueue(
        workspace: workspace,
        operationId: operation,
        kind: 'post_journal',
        data: _posting(journal, 19),
        applyLocal: () async {},
      );
      remote.omitBatch = true;
      await expectLater(sync.synchronize(), throwsStateError);
      expect(await sync.checkpoint(workspace), BigInt.from(4));
      expect(await sync.pendingCount(workspace), 1);
      remote.omitBatch = false;
      await sync.synchronize();
      expect(await sync.pendingCount(workspace), 0);
      expect(await _partyBalance(db), 519);
    },
  );

  test(
    'audit retries are idempotent, foreign identities and Expense rows fail closed',
    () async {
      final remote = await _ledgerWithOpening();
      final db = _memory();
      final sync = _engine(db, remote);
      await sync.synchronize();
      final id = uuid.v4();
      final audit = WorkspaceChange(
        'ledger_audit_events',
        {'id': id},
        {
          'id': id,
          'workspace_id': workspace,
          'actor_user_id': actor,
          'actor_kind': 'user',
          'operation_id': uuid.v4(),
          'action': 'post',
          'subject_type': 'ledger_journals',
          'subject_id': opening,
          'occurred_at': stamp,
          'detail_version': 1,
        },
      );
      final replica = DriftWorkspaceReplica(db);
      await replica.applyBatch(workspace, [audit, audit]);
      await replica.applyBatch(workspace, [audit]);
      expect(await db.select(db.auditLogs).get(), hasLength(1));
      expect(await AuditService(db).verifyChainIntegrity(workspace), isTrue);

      await expectLater(
        replica.applyBatch(workspace, [
          WorkspaceChange(
            'ledger_audit_events',
            {'id': id},
            {...audit.row!, 'detail_version': 2, 'workspace_id': expense},
          ),
        ]),
        throwsFormatException,
      );
      await expectLater(
        replica.applyBatch(workspace, [
          const WorkspaceChange('expense_wallets', {}, {}),
        ]),
        throwsFormatException,
      );
      expect(await _partyBalance(db), 500);
      expect(await db.select(db.expenseWallets).get(), isEmpty);
    },
  );

  test(
    'applies tombstones and rejects conflicting copies of a revision',
    () async {
      final remote = await _ledgerWithOpening();
      final db = _memory();
      final sync = _engine(db, remote);
      await sync.synchronize();
      final original = remote.rows['ledger_parties']![party]!;
      await remote.submit(workspace, uuid.v4(), 'write_entity', {
        'table': 'ledger_parties',
        'id': party,
        'expected_revision': 1,
        'fields': {'archived_at': stamp},
      });
      await sync.synchronize();
      expect((await db.select(db.parties).get()).single.isDeleted, isTrue);
      expect(await _partyBalance(db), 500);
      final replica = DriftWorkspaceReplica(db);
      await replica.applyBatch(workspace, [
        WorkspaceChange('ledger_parties', {'id': party}, original),
      ]);
      final archived = remote.rows['ledger_parties']![party]!;
      await expectLater(
        replica.applyBatch(workspace, [
          WorkspaceChange(
            'ledger_parties',
            {'id': party},
            {...archived, 'name': 'Different'},
          ),
        ]),
        throwsFormatException,
      );
      expect((await db.select(db.parties).get()).single.isDeleted, isTrue);
      expect(await sync.checkpoint(workspace), BigInt.from(5));
      final snapshot = await remote.snapshot(workspace);
      await replica.applyBatch(workspace, [
        WorkspaceChange('workspaces', {'id': workspace}, {
          ...snapshot['workspace'] as SyncJson,
          'lifecycle_state': 'archived',
          'revision': '2',
        }),
      ]);
      expect((await db.select(db.companies).get()).single.isActive, isFalse);
      expect(await _partyBalance(db), 500);
    },
  );
}

AppDatabase _memory() {
  final db = AppDatabase(NativeDatabase.memory(), actor);
  addTearDown(db.close);
  return db;
}

WorkspaceSyncEngine _engine(AppDatabase db, WorkspaceCommandGateway remote) =>
    WorkspaceSyncEngine(
      db: db,
      gateway: remote,
      replica: DriftWorkspaceReplica(db),
    )..selectWorkspace(workspace);

Future<int> _partyBalance(AppDatabase db) async => (await (db.select(
  db.parties,
)..where((row) => row.id.equals(party))).getSingle()).netBalanceInCents;

Future<Set<(String, int, bool)>> _transactions(AppDatabase db) async =>
    (await db.select(db.ledgerEntries).get())
        .map((row) => (row.id, row.amountInCents, row.isVoided))
        .toSet();

SyncJson _posting(String id, int amount, {bool isOpening = false}) => {
  'id': id,
  'source_kind': isOpening ? 'opening' : 'party_activity',
  'effective_on': effective,
  if (!isOpening) 'party_activity_kind': 'credit',
  'lines': [
    {
      'id': uuid.v4(),
      'account_id': ar,
      'party_id': party,
      'debit_minor': amount,
      'credit_minor': 0,
    },
    {
      'id': uuid.v4(),
      'account_id': cash,
      'debit_minor': 0,
      'credit_minor': amount,
    },
  ],
};

SyncJson _reversal(String original) => {
  'id': uuid.v4(),
  'journal_id': original,
  'effective_on': effective,
};

Future<_Gateway> _ledgerWithOpening() async {
  final remote = _Gateway();
  await remote.submit(workspace, uuid.v4(), 'write_entity', {
    'table': 'ledger_parties',
    'id': party,
    'expected_revision': 0,
    'fields': {'name': 'Hosted customer', 'party_type': 'customer'},
  });
  for (final (id, code, key) in [
    (cash, '1000', 'cash'),
    (ar, '1100', 'accounts_receivable'),
  ]) {
    await remote.submit(workspace, uuid.v4(), 'write_entity', {
      'table': 'ledger_accounts',
      'id': id,
      'expected_revision': 0,
      'fields': {
        'code': code,
        'name': key,
        'system_key': key,
        'account_type': 'asset',
      },
    });
  }
  await remote.post(_posting(opening, 500, isOpening: true));
  return remote;
}

class _Gateway extends fixture.RecordingGateway {
  bool omitLastLine = false;
  bool omitBatch = false;
  bool unknownTable = false;
  bool breakSnapshot = false;
  String? rejectOperation;
  int snapshots = 0;

  Future<SyncJson> post(SyncJson data) =>
      submit(workspace, uuid.v4(), 'post_journal', data);

  @override
  Future<SyncJson> submit(
    String workspace,
    String id,
    String kind,
    SyncJson data,
  ) {
    if (id == rejectOperation) {
      throw const PostgrestException(
        message: 'entity revision conflict',
        code: '40001',
      );
    }
    return super.submit(workspace, id, kind, data);
  }

  @override
  Future<SyncJson> snapshot(String workspace) async {
    snapshots++;
    final snapshot = await super.snapshot(workspace);
    final tables = snapshot['tables'] as Map;
    if (breakSnapshot) (tables['ledger_journal_lines'] as List).removeLast();
    return snapshot;
  }

  @override
  Future<SyncJson> pull(String workspace, String after) async {
    final page = await super.pull(workspace, after);
    final batches = page['batches'] as List;
    if (batches.isEmpty) return page;
    final last = batches.last as SyncJson;
    final changes = last['changes'] as List;
    if (omitLastLine) {
      last['changes'] = changes
          .where(
            (row) =>
                row['table'] != 'ledger_journal_lines' ||
                row['row']['line_no'] != 2,
          )
          .toList();
    }
    if (omitBatch) last['changes'] = [];
    if (unknownTable) {
      changes.add({
        'table': 'ledger_future',
        'key': {'id': uuid.v4()},
        'row': null,
      });
    }
    return page;
  }
}
