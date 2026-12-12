import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';
import 'package:paypr/core/network/drift_workspace_replica.dart';
import 'package:paypr/core/network/drift_ledger_projection.dart';
import 'package:paypr/core/network/ledger_sync_serializer.dart';
import 'package:paypr/core/network/sync_engine.dart';
import 'package:paypr/core/network/workspace_sync_engine.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_ledger_repository.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/local/guest_workspace_transfer.dart';
import 'package:paypr/data/local/ledger_command_writer.dart';
import 'package:paypr/data/local/ledger_entry_balance.dart';
import 'package:paypr/data/local/outbox_helper.dart';
import 'package:paypr/data/models/journal_model.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/transaction_model.dart';
import 'package:paypr/data/models/voucher_model.dart';

const actor = '10000000-0000-4000-8000-000000000001';
const ledger = '20000000-0000-4000-8000-000000000001';
const expense = '20000000-0000-4000-8000-000000000002';
const company = 'legacy-company';
const partyId = 'party_before_uuid';
final day = DateTime(2026, 11, 21, 23, 40);

void main() {
  test(
    'one legacy entity posts and settles both trade controls independently',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await repo.addParty(party());
      final vouchers = DriftVoucherRepository(
        db: db,
        currentCompanyId: company,
        currentUserId: actor,
      );

      Future<void> post(VoucherType type, {String? settles}) async {
        final id = type.name;
        final date = settles == null ? day : day.add(const Duration(days: 1));
        await vouchers.createVoucher(
          VoucherModel(
            id: id,
            companyId: company,
            voucherNumber: id,
            type: type,
            partyId: partyId,
            date: date,
            status: VoucherStatus.posted,
            paymentMode: settles == null
                ? PaymentMode.credit
                : PaymentMode.cash,
            subtotalInCents: 100,
            totalAmountInCents: 100,
            createdAt: date,
            updatedAt: date,
            allocations: [
              if (settles != null)
                VoucherAllocationModel(
                  id: 'allocation-$id',
                  companyId: company,
                  partyId: partyId,
                  paymentVoucherId: id,
                  targetVoucherId: settles,
                  amountInCents: 100,
                  createdAt: date,
                  updatedAt: date,
                ),
            ],
          ),
        );
      }

      Future<(int, int)> position({DateTime? before}) async {
        final trade = (await readLedgerTradePositions(
          db,
          company,
          before: before,
        ))[partyId]!;
        return (trade.receivables, trade.payables);
      }

      await post(VoucherType.sales);
      expect(await position(), (100, 0));
      await post(VoucherType.purchase);
      expect(await position(), (100, 100));
      expect(await repo.getBusinessSummary(), (100, 100));
      expect((await repo.getPartyById(partyId)).netBalanceInCents, 0);
      await expectLater(repo.deleteParty(partyId), throwsException);
      await post(VoucherType.receipt, settles: 'sales');
      expect(await position(), (0, 100));
      await post(VoucherType.payment, settles: 'purchase');
      expect(await position(), (0, 0));
      expect(await position(before: day.add(const Duration(hours: 1))), (
        100,
        100,
      ));
      expect(
        (await vouchers.getVoucherSettlementSummaries()).values.where(
          (summary) => summary.outstandingInCents != 0,
        ),
        isEmpty,
      );
      expect((await repo.getParties()).single.id, partyId);
      expect(await db.select(db.syncOutbox).get(), isNotEmpty);
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final writes = remote.commands.where(
        (c) => c.data['table'] == 'ledger_parties',
      );
      expect(writes.single.data['fields']['party_type'], 'customer');
      final hostedId = writes.single.data['id'];
      final posts = remote.commands.where((c) => c.kind == 'post_journal');
      expect(posts, hasLength(4));
      final controlLines = posts
          .expand((post) => post.data['lines'] as List)
          .where((line) => line['party_id'] != null);
      expect(controlLines.map((line) => line['party_id']).toSet(), {hostedId});
      expect(
        controlLines.map((line) => line['account_id']).toSet(),
        hasLength(2),
      );
      expect((await db.select(db.parties).get()).single.id, partyId);
    },
  );

  test("unreadable outbox rows do not prevent Ledger edit upload", () async {
    final db = AppDatabase(NativeDatabase.memory(), actor);
    addTearDown(db.close);
    await setup(db);
    final remote = RecordingGateway();
    final sync = engine(db, remote);
    await db
        .into(db.syncOutbox)
        .insert(
          SyncOutboxCompanion.insert(
            id: "corrupt-payload",
            targetTable: "exp_recurring_rules",
            recordId: "invalid-record",
            mutationType: "UPSERT",
            payload: "[",
            createdAt: Value(day),
          ),
        );
    await repository(db, sync).addParty(party());
    final result = await sync.pushQueue(companyId: company);
    expect(result.success, isTrue);
    expect(
      remote.commands.any((command) => command.kind == "write_entity"),
      isTrue,
    );
  });
  test(
    'chart edits, opening imports and adjustments converge with canonical journals',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await repo.addParty(party());
      final standard = await repo.getAccounts();
      final cash = standard.singleWhere(
        (account) => account.id == '${company}_acc_cash',
      );
      final ar = standard.singleWhere(
        (account) => account.id == '${company}_acc_ar',
      );
      final capital = standard.singleWhere(
        (account) => account.id == '${company}_acc_capital',
      );
      final bank = AccountModel(
        id: const Uuid().v4(),
        companyId: company,
        code: '1199',
        name: 'Deposit account',
        type: AccountType.asset,
        parentAccountId: cash.id,
        description: 'Deposits',
        createdAt: day,
        updatedAt: day,
      );
      await repo.addAccount(bank);
      final foreignId = const Uuid().v4();
      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              id: foreignId,
              companyId: const Value(expense),
              code: '1201',
              name: 'Other workspace',
              type: 'asset',
            ),
          );
      await expectLater(
        repo.addAccount(bank.copyWith(id: foreignId, code: '1201')),
        throwsException,
      );
      expect(
        (await db.select(db.accounts).get())
            .singleWhere((row) => row.id == foreignId)
            .companyId,
        expense,
      );
      await expectLater(
        repo.addAccount(bank.copyWith(id: const Uuid().v4())),
        throwsArgumentError,
      );
      await repo.updateAccount(bank.copyWith(isActive: false));
      expect((await repo.getAccountById(bank.id)).isActive, isFalse);

      final original = await repo.previewOpeningImport(
        'Account Code,Debit,Credit,Party ID\n${ar.code},5.25,,$partyId\n${capital.code},,5.25,',
        day,
      );
      await repo.postOpeningImport(original);
      await repo.postOpeningImport(original);
      await db
          .update(db.ledgerEntries)
          .write(const LedgerEntriesCompanion(amountInCents: Value(99999)));
      expect((await repo.getPartyById(partyId)).netBalanceInCents, 525);
      expect(
        (await repo.getEntriesForParty(partyId)).single.amountInCents,
        525,
      );
      expect((await sync.syncAll(companyId: company)).success, isTrue);

      await enqueueMutation(
        db: db,
        table: 'journals',
        recordId: original.id,
        type: 'UPDATE',
        fullRowMap: {
          'id': original.id,
          'company_id': company,
          'date': original.date.toIso8601String(),
          'narration': original.narration,
          'status': 'posted',
          'total_amount_in_cents': 525,
        },
      );
      final queued = (await db.select(db.syncOutbox).get()).single;
      final writer = (await LedgerCommandWriter.forCompany(db, company))!;
      expect(
        await writer.confirmsLegacyJournalMutation(
          queued,
          mapToSnakeCase(jsonDecode(queued.payload) as SyncJson),
        ),
        isTrue,
      );
      expect((await sync.syncAll(companyId: company)).success, isTrue);
      expect(await db.select(db.syncOutbox).get(), isEmpty);

      final next = await repo.previewOpeningImport(
        'Account Code,Debit,Credit,Party ID\n${ar.code},7,,$partyId\n${capital.code},,7,',
        day.add(const Duration(days: 1)),
        replaces: original.id,
      );
      await repo.postOpeningImport(next, replaces: original.id);
      expect((await repo.getPartyById(partyId)).netBalanceInCents, 700);
      expect((await sync.syncAll(companyId: company)).success, isTrue);
      expect(
        (await repo.getOpeningHistory()).where((row) => row.status == 'voided'),
        hasLength(1),
      );
      expect(
        remote.commands.where((cmd) => cmd.kind == 'post_journal'),
        hasLength(1),
      );
      expect(
        remote.commands.where((cmd) => cmd.kind == 'replace_journal'),
        hasLength(1),
      );

      final restored = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(restored.close);
      final replica = WorkspaceSyncEngine(
        db: restored,
        gateway: remote,
        replica: DriftWorkspaceReplica(restored),
      )..selectWorkspace(ledger);
      expect(await replica.synchronize(), WorkspaceSyncOutcome.current);
      expect(
        (await restored.select(restored.parties).get())
            .single
            .netBalanceInCents,
        700,
      );
      expect(
        (await restored.select(restored.accounts).get())
            .singleWhere((row) => row.id == bank.id)
            .isActive,
        isFalse,
      );
    },
  );

  test(
    'a pending Ledger receipt retries before posting without losing its local source',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final keys = <String>[];
      const source = 'data:image/png;base64,AQID';
      final commands = WorkspaceSyncEngine(
        db: db,
        gateway: remote,
        replica: DriftWorkspaceReplica(db),
        prepareWrite: (scope, command) async {
          final key = (command['fields'] as Map)['receipt_object_key'];
          if (key is! String) return;
          keys.add(key);
          expect(await guestReceiptSourceFor(db, scope, key), source);
          if (keys.length == 1) throw StateError('Storage is offline');
        },
      );
      final sync = SyncEngine(
        db: db,
        activeUserId: actor,
        workspaceSync: commands,
      );
      addTearDown(sync.dispose);
      final repo = repository(db, sync);
      await repo.addParty(party());
      await repo.addEntry(entry().copyWith(receiptPhotoUrl: source));
      final staged = (await db.select(db.syncOutbox).get()).singleWhere(
        (row) =>
            (jsonDecode(row.payload) as SyncJson)['kind'] == 'post_journal',
      );
      await db
          .into(db.syncOutbox)
          .insertOnConflictUpdate(
            staged.copyWith(
              payload: jsonEncode({
                'profile_id': ledger,
                'kind': 'unsupported',
                'data': {
                  'id': entry().id,
                  'reason':
                      'Ledger receipt needs a private workspace object key.',
                },
              }),
            ),
          );
      expect(
        (await sync.syncAll(companyId: company)).status,
        SyncEngineStatus.partial,
      );
      expect(
        remote.commands.where((cmd) => cmd.kind == 'post_journal'),
        isEmpty,
      );
      expect((await sync.syncAll(companyId: company)).success, isTrue);
      expect(keys, hasLength(2));
      expect(keys.first, keys.last);
      expect(
        remote.commands
            .singleWhere((cmd) => cmd.kind == 'post_journal')
            .data['receipt_object_key'],
        keys.last,
      );
      expect(
        (await db.select(db.ledgerEntries).get()).single.receiptPhotoUrl,
        source,
      );
    },
  );
  test(
    'posts balanced party activity, replaces atomically and reverses',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await repo.addParty(party());
      final original = entry();
      await repo.addEntry(original);
      final count = await sync.getPendingCount(companyId: company);
      await repo.addEntry(original);
      expect(await sync.getPendingCount(companyId: company), count);
      expect((await sync.syncAll(companyId: company)).success, isTrue);

      final first = remote.commands.singleWhere(
        (cmd) => cmd.kind == 'post_journal',
      );
      expect(first.workspace, ledger);
      expect(first.data['source_kind'], 'party_activity');
      expect(first.data['effective_on'], '2026-11-21');
      expect(first.data['payment_method'], 'upi');
      expect(first.data['party_activity_kind'], 'payment');
      final lines = (first.data['lines'] as List).cast<SyncJson>();
      final control = lines.singleWhere((line) => line['party_id'] != null);
      expect(
        control['party_id'],
        LedgerSyncSerializer.entityId(ledger, 'party', partyId),
      );
      expect(control['debit_minor'], 0);
      expect(control['credit_minor'], 900);
      expect(lines.singleWhere((line) => line != control)['debit_minor'], 900);
      expect(
        remote.commands
            .where((cmd) => cmd.data['table'] == 'ledger_accounts')
            .map((cmd) => cmd.data['fields']['system_key']),
        contains('accounts_receivable'),
      );
      expect(
        LedgerSyncSerializer.accountId(ledger, company, '${company}_acc_ar'),
        LedgerSyncSerializer.accountId(ledger, ledger, '${ledger}_acc_ar'),
      );
      expect(
        remote.commands.every((cmd) => LedgerSyncSerializer.isUuid(cmd.id)),
        isTrue,
      );
      expect(
        remote.commands.every(
          (cmd) => !(cmd.data['table'] as String? ?? '').startsWith('expense_'),
        ),
        isTrue,
      );
      expect(await db.select(db.syncOutbox).get(), isEmpty);

      await repo.updateEntry(original.copyWith(note: 'Corrected note'));
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final replace = remote.commands.singleWhere(
        (cmd) => cmd.kind == 'replace_journal',
      );
      expect(replace.data['reversal']['journal_id'], first.data['id']);
      expect(replace.data['replacement']['narration'], 'Corrected note');
      expect(replace.data['replacement']['id'], isNot(first.data['id']));

      await repo.deleteEntry('corrected_${original.id}');
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final reversal = remote.commands.singleWhere(
        (cmd) => cmd.kind == 'reverse_journal',
      );
      expect(reversal.data['journal_id'], replace.data['replacement']['id']);
      expect((await repo.getPartyById(partyId)).netBalanceInCents, 0);
      await repo.deleteParty(partyId);
      await repo.restoreParty(partyId);
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final partyWrites = remote.commands
          .where((command) => command.data['table'] == 'ledger_parties')
          .toList();
      expect(partyWrites.map((command) => command.data['expected_revision']), [
        0,
        1,
        2,
      ]);
      expect(partyWrites[1].data['fields']['archived_at'], isA<String>());
      expect(partyWrites[2].data['fields'], {'archived_at': null});
    },
  );

  test(
    'posts party and full opening balances through opening journals',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await repo.addParty(party(balance: 125));
      const firstUseJournal = '3d249b97-3943-461b-9c28-d6bfa1a3f652';
      await repo.postOpeningBalances(
        customId: firstUseJournal,
        date: day,
        cashInCents: 500,
      );
      await repo.postOpeningBalances(
        customId: firstUseJournal,
        date: day,
        cashInCents: 500,
      );
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final posts = remote.commands
          .where((cmd) => cmd.kind == 'post_journal')
          .toList();
      expect(posts, hasLength(2));
      expect(posts.last.data['id'], firstUseJournal);
      for (final post in posts) {
        expect(post.data['source_kind'], 'opening');
        expect(post.data, isNot(contains('party_activity_kind')));
        expect(post.data, isNot(contains('payment_method')));
      }
      expect(
        (posts.first.data['lines'] as List).where(
          (line) => line['party_id'] != null,
        ),
        hasLength(1),
      );
    },
  );

  test(
    'storage restart and lost submit response keep the same operation',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'paypr_ledger_outbox',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = File('${directory.path}/ledger.sqlite');
      final first = AppDatabase(NativeDatabase(path), actor);
      await setup(first);
      final offline = DriftLedgerRepository(
        db: first,
        currentUserId: actor,
        currentCompanyId: company,
        autoSync: false,
      );
      await offline.addParty(party());
      await offline.addEntry(entry());
      offline.dispose();
      await first.close();

      final second = AppDatabase(NativeDatabase(path), actor);
      addTearDown(second.close);
      final remote = RecordingGateway()..loseResponse = true;
      final sync = engine(second, remote);
      await expectLater(sync.syncAll(companyId: company), throwsStateError);
      final firstAttempt = remote.attempts.last;
      expect(firstAttempt.kind, 'post_journal');
      expect((await sync.syncAll(companyId: company)).success, isTrue);
      expect(remote.attempts.last.id, firstAttempt.id);
      expect(remote.attempts.last.data, firstAttempt.data);
      expect(
        remote.commands.where((cmd) => cmd.kind == 'post_journal'),
        hasLength(1),
      );
      expect(await sync.getPendingCount(companyId: company), 0);
    },
  );

  test(
    'preserves legacy records and rejects a foreign party reference',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await db
          .into(db.parties)
          .insert(
            PartiesCompanion.insert(
              id: 'foreign',
              companyId: const Value(expense),
              name: 'Foreign',
              phoneNumber: '',
              type: PartyType.customer,
              lastUpdated: day,
            ),
          );
      await expectLater(
        repo.addEntry(entry().copyWith(partyId: 'foreign')),
        throwsException,
      );
      expect(await db.select(db.ledgerEntries).get(), isEmpty);
      await enqueueMutation(
        db: db,
        table: 'ledger_entries',
        recordId: 'old',
        type: 'DELETE',
        fullRowMap: {'id': 'old', 'company_id': company},
      );
      expect((await sync.syncAll(companyId: expense)).success, isTrue);
      expect(
        (await sync.syncAll(companyId: ledger)).status,
        SyncEngineStatus.partial,
      );
      expect((await db.select(db.syncOutbox).get()).single.recordId, 'old');
      expect(
        (await db.select(db.syncOutbox).get()).single.lastError,
        contains('retained for reconciliation'),
      );
      expect(remote.commands, isEmpty);
      expect(
        LedgerSyncSerializer.entityId(ledger, 'party', partyId),
        isNot(LedgerSyncSerializer.entityId(expense, 'party', partyId)),
      );
    },
  );

  test(
    'stages inventory, voucher lines and post in dependency order',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final remote = RecordingGateway();
      final sync = engine(db, remote);
      final repo = repository(db, sync);
      await repo.addParty(party());
      const item = 'legacy-stock';
      await db.transaction(() async {
        final writer = (await LedgerCommandWriter.forCompany(db, company))!;
        await db
            .into(db.inventoryItems)
            .insert(
              InventoryItemsCompanion.insert(
                id: item,
                companyId: const Value(company),
                sku: 'SKU',
                name: 'Stock',
                currentStockQuantity: const Value(6),
                createdAt: Value(day),
                updatedAt: Value(day),
              ),
            );
        await writer.inventory(item);
        await writer.stock(
          movement: 'old-opening',
          item: item,
          kind: 'opening',
          quantity: 8,
          date: day,
        );
        await writer.inventory(item);
        await writer.stock(
          movement: 'old-adjustment',
          item: item,
          kind: 'adjustment',
          quantity: -2,
          date: day,
        );
      });
      final vouchers = DriftVoucherRepository(
        db: db,
        currentCompanyId: company,
        currentUserId: actor,
      );
      final draft = VoucherModel(
        id: 'voucher_before_uuid',
        companyId: company,
        voucherNumber: 'INV-1',
        type: VoucherType.sales,
        partyId: partyId,
        date: day,
        status: VoucherStatus.draft,
        paymentMode: PaymentMode.credit,
        subtotalInCents: 115,
        discountInCents: 15,
        totalAmountInCents: 100,
        items: const [
          VoucherItemModel(
            itemId: item,
            itemName: 'Stock',
            sku: 'SKU',
            quantity: 1,
            unitPriceInCents: 115,
            discountInCents: 15,
            totalInCents: 100,
          ),
        ],
        createdAt: day,
        updatedAt: day,
      );
      await vouchers.createVoucher(draft);
      await vouchers.updateVoucher(
        draft.copyWith(status: VoucherStatus.posted),
      );
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      final itemWrites = remote.commands.where(
        (cmd) => cmd.data['table'] == 'ledger_inventory_items',
      );
      expect(itemWrites.map((cmd) => cmd.data['expected_revision']), [0, 1]);
      expect(
        remote.commands
            .where((cmd) => cmd.kind == 'stock_movement')
            .map((cmd) => cmd.data['quantity_delta']),
        ['8.0', '-2.0'],
      );
      final voucherWrites = remote.commands.where(
        (cmd) => cmd.data['table'] == 'ledger_vouchers',
      );
      expect(voucherWrites.map((cmd) => cmd.data['expected_revision']), [0, 2]);
      final removal = remote.commands.singleWhere(
        (cmd) => cmd.kind == 'remove_draft_line',
      );
      expect(removal.data['expected_revision'], 3);
      final post = remote.commands.last;
      expect(post.kind, 'post_journal');
      expect(post.data['source_kind'], 'voucher');
      expect(post.data['expected_revision'], 5);
      expect(post.data['voucher_id'], voucherWrites.first.data['id']);
      expect((await db.select(db.vouchers).get()).single.revision, 6);
      expect((await vouchers.getVoucherById(draft.id)).items, hasLength(1));
      expect(await db.select(db.stockLedger).get(), hasLength(3));
      expect(
        (await db.select(db.inventoryItems).get()).single.currentStockQuantity,
        5,
      );
      await vouchers.voidVoucher(draft.id);
      expect((await sync.syncAll(companyId: ledger)).success, isTrue);
      expect(remote.commands.last.kind, 'reverse_journal');
      expect(remote.commands.last.data['journal_id'], post.data['id']);
      expect(
        (await db.select(db.inventoryItems).get()).single.currentStockQuantity,
        6,
      );
      expect(await db.select(db.stockLedger).get(), hasLength(4));
    },
  );

  test('serializer rejects an unbalanced journal before transport', () {
    final journal = JournalModel(
      id: 'journal',
      companyId: company,
      journalNumber: 'J1',
      date: day,
      createdAt: day,
      updatedAt: day,
      lines: [
        JournalLineModel(
          id: 'line',
          companyId: company,
          journalId: 'journal',
          accountId: 'cash',
          debitInCents: 100,
          createdAt: day,
          updatedAt: day,
        ),
      ],
    );
    expect(
      () => LedgerSyncSerializer.journal(ledger, journal, source: 'manual'),
      throwsArgumentError,
    );
  });

  test(
    'a failing journal rolls back both its local rows and staged dependencies',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      await setup(db);
      final sync = engine(db, RecordingGateway());
      final repo = repository(db, sync);
      final journal = JournalModel(
        id: 'manual',
        companyId: company,
        journalNumber: 'MANUAL',
        date: day,
        createdAt: day,
        updatedAt: day,
        lines: [
          JournalLineModel(
            id: 'first',
            companyId: company,
            journalId: 'manual',
            accountId: '${company}_acc_cash',
            debitInCents: 100,
            createdAt: day,
            updatedAt: day,
          ),
          JournalLineModel(
            id: 'second',
            companyId: company,
            journalId: 'manual',
            accountId: '${expense}_acc_cash',
            creditInCents: 100,
            createdAt: day,
            updatedAt: day,
          ),
        ],
      );
      await expectLater(repo.postJournalEntry(journal), throwsStateError);
      expect(await db.select(db.journals).get(), isEmpty);
      expect(await db.select(db.journalLines).get(), isEmpty);
      expect(await db.select(db.syncOutbox).get(), isEmpty);
      expect(await db.select(db.accounts).get(), isEmpty);
    },
  );
}

Party party({int balance = 0}) => Party(
  id: partyId,
  name: 'Customer',
  phoneNumber: '5551234567',
  type: PartyType.customer,
  netBalanceInCents: balance,
  lastUpdated: day,
);

LedgerEntry entry() => LedgerEntry(
  id: 'offline-entry',
  partyId: partyId,
  amountInCents: 900,
  type: EntryType.got,
  date: day,
  note: 'Paid',
  paymentMethod: LedgerPaymentMethod.upi,
  kind: LedgerEntryKind.payment,
);

Future<void> setup(AppDatabase db) async {
  for (final (id, alias, type) in [
    (ledger, company, 'ledger'),
    (expense, expense, 'expense'),
  ]) {
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            id: id,
            name: type,
            ownerId: const Value(actor),
            profileType: Value(type),
            revision: const Value(1),
          ),
        );
    await db
        .into(db.companies)
        .insert(
          CompaniesCompanion.insert(
            id: alias,
            profileId: Value(id),
            name: type,
            legalName: type,
            ownerId: const Value(actor),
            mode: Value(type),
            revision: const Value(1),
          ),
        );
  }
}

SyncEngine engine(AppDatabase db, RecordingGateway remote) {
  final result = SyncEngine(
    db: db,
    activeUserId: actor,
    workspaceSync: WorkspaceSyncEngine(
      db: db,
      gateway: remote,
      replica: DriftWorkspaceReplica(db),
    ),
  );
  addTearDown(result.dispose);
  return result;
}

DriftLedgerRepository repository(AppDatabase db, SyncEngine sync) {
  final repo = DriftLedgerRepository(
    db: db,
    syncEngine: sync,
    currentCompanyId: company,
    currentUserId: actor,
    autoSync: false,
  );
  addTearDown(repo.dispose);
  return repo;
}

typedef RecordedCommand = ({
  String workspace,
  String id,
  String kind,
  SyncJson data,
});

class RecordingGateway implements WorkspaceCommandGateway {
  final attempts = <RecordedCommand>[];
  final commands = <RecordedCommand>[];
  bool loseResponse = false;
  final rows = <String, Map<String, SyncJson>>{};
  final commits = <List<SyncJson>>[];

  @override
  WorkspaceSyncSession get session => (userId: actor, generation: 'one');

  @override
  Future<SyncJson> submit(
    String workspace,
    String id,
    String kind,
    SyncJson data,
  ) async {
    final command = (workspace: workspace, id: id, kind: kind, data: data);
    attempts.add(command);
    final previous = commands.indexWhere((value) => value.id == id);
    if (previous >= 0) {
      final saved = commands[previous];
      expect(jsonEncode(data), jsonEncode(saved.data));
      expect((workspace, id, kind), (saved.workspace, saved.id, saved.kind));
      return {'sequence': '${previous + 1}', 'replayed': true};
    }
    commands.add(command);
    commits.add(_apply(command));
    if (kind == 'post_journal' && loseResponse) {
      loseResponse = false;
      throw StateError('Connection lost after commit.');
    }
    return {'sequence': '${head(workspace)}', 'replayed': false};
  }

  List<SyncJson> _apply(RecordedCommand command) {
    final (workspace: workspace, id: _, kind: kind, data: data) = command;
    final changes = <SyncJson>[];
    final now = day.toUtc().toIso8601String();
    SyncJson existing(String table, Object? id) => rows[table]?[id] ?? {};
    void save(String table, String id, SyncJson fields) {
      final row = {
        'created_at': now,
        'updated_at': now,
        ...existing(table, id),
        ...fields,
        'workspace_id': workspace,
        'id': id,
      };
      (rows[table] ??= {})[id] = row;
      changes.add({
        'table': table,
        'key': {'id': id},
        'row': row,
      });
    }

    void voucher(String id, SyncJson fields) {
      final previous = existing('ledger_vouchers', id)['revision'] as int? ?? 0;
      save('ledger_vouchers', id, {...fields, 'revision': previous + 1});
    }

    void posting(SyncJson payload) {
      final id = payload['id'] as String;
      final voucherId = payload['voucher_id'] as String?;
      save('ledger_journals', id, {
        for (final field in [
          'source_kind',
          'effective_on',
          'party_activity_kind',
          'payment_method',
          'receipt_object_key',
          'narration',
          'voucher_id',
        ])
          field: payload[field],
        'posted_at': now,
      });
      var index = 0;
      for (final line in (payload['lines'] as List).cast<SyncJson>()) {
        save('ledger_journal_lines', line['id'] as String, {
          ...line,
          'journal_id': id,
          'line_no': ++index,
        });
      }
      if (voucherId == null) return;
      final doc = existing('ledger_vouchers', voucherId);
      voucher(voucherId, {'status': 'posted', 'document_number': 'SALES-1'});
      for (final line in (rows['ledger_voucher_lines'] ?? {}).values.where(
        (line) =>
            line['voucher_id'] == voucherId &&
            line['inventory_item_id'] != null,
      )) {
        save('ledger_stock_movements', const Uuid().v4(), {
          'journal_id': id,
          'voucher_line_id': line['id'],
          'inventory_item_id': line['inventory_item_id'],
          'movement_kind': doc['document_type'] == 'sales'
              ? 'issue'
              : 'receipt',
          'quantity_delta':
              double.parse(line['quantity'].toString()) *
              (doc['document_type'] == 'sales' ? -1 : 1),
          'effective_on': payload['effective_on'],
        });
      }
    }

    void reverse(SyncJson payload) {
      final id = payload['id'] as String;
      final original = payload['journal_id'];
      save('ledger_journals', id, {
        'reverses_journal_id': original,
        'source_kind': 'reversal',
        'posted_at': now,
        'effective_on': payload['effective_on'],
      });
      final lines = rows['ledger_journal_lines']!.values
          .where((line) => line['journal_id'] == original)
          .toList();
      for (final line in lines) {
        save('ledger_journal_lines', const Uuid().v4(), {
          ...line,
          'journal_id': id,
          'debit_minor': line['credit_minor'],
          'credit_minor': line['debit_minor'],
        });
      }
      final voucherId =
          existing('ledger_journals', original)['voucher_id'] as String?;
      if (voucherId == null) return;
      voucher(voucherId, {'status': 'voided'});
      final movements = (rows['ledger_stock_movements'] ?? {}).values
          .where((row) => row['journal_id'] == original)
          .toList();
      for (final movement in movements) {
        save('ledger_stock_movements', const Uuid().v4(), {
          ...movement,
          'journal_id': id,
          'voucher_line_id': null,
          'movement_kind': 'reversal',
          'reverses_movement_id': movement['id'],
          'quantity_delta': -double.parse(
            movement['quantity_delta'].toString(),
          ),
          'effective_on': payload['effective_on'],
        });
      }
    }

    switch (kind) {
      case 'write_entity':
        final table = data['table'] as String;
        final id = data['id'] as String;
        final fields = data['fields'] as SyncJson;
        if (table == 'ledger_vouchers') {
          voucher(id, {'status': 'draft', ...fields});
        } else {
          save(table, id, {
            ...fields,
            'revision': (data['expected_revision'] as int) + 1,
          });
          if (table == 'ledger_voucher_lines') {
            voucher(fields['voucher_id'] as String, {});
          }
        }
      case 'remove_draft_line':
        final id = data['line_id'] as String;
        final removed = rows['ledger_voucher_lines']!.remove(id)!;
        changes.add({
          'table': 'ledger_voucher_lines',
          'key': {'id': id},
          'row': null,
        });
        voucher(removed['voucher_id'] as String, {});
      case 'post_journal':
        posting(data);
      case 'reverse_journal':
        reverse(data);
      case 'replace_journal':
        reverse(data['reversal'] as SyncJson);
        posting(data['replacement'] as SyncJson);
      case 'stock_movement':
        save('ledger_stock_movements', data['id'] as String, data);
    }
    return changes;
  }

  int head(String workspace) =>
      commands.where((command) => command.workspace == workspace).length;

  @override
  Future<SyncJson> pull(String workspace, String after) async {
    final scoped = commands
        .where((command) => command.workspace == workspace)
        .toList();
    return {
      'status': 'ok',
      'head': '${scoped.length}',
      'batches': [
        for (var i = int.parse(after); i < scoped.length; i++)
          {
            'sequence': '${i + 1}',
            'operation_id': scoped[i].id,
            'changes': commits[commands.indexOf(scoped[i])].reversed.toList(),
          },
      ],
    };
  }

  @override
  Future<SyncJson> snapshot(String workspace) async => {
    'protocol': 1,
    'head': '${head(workspace)}',
    'workspace': {
      'id': workspace,
      'owner_user_id': actor,
      'workspace_type': workspace == ledger ? 'ledger' : 'expense',
      'name': 'Workspace',
      'currency_code': 'INR',
      'lifecycle_state': 'active',
      'revision': '1',
      'created_at': day.toIso8601String(),
      'updated_at': day.toIso8601String(),
    },
    'tables': {
      if (workspace == ledger) ...{
        for (final table in ledgerFinancialTables) table: <SyncJson>[],
        'ledger_profiles': [
          {
            'workspace_id': workspace,
            'legal_name': 'Workspace',
            'revision': '1',
            'created_at': day.toIso8601String(),
            'updated_at': day.toIso8601String(),
          },
        ],
      },
      for (final entry in rows.entries)
        entry.key: entry.value.values
            .where((row) => row['workspace_id'] == workspace)
            .toList(),
    },
  };
}
