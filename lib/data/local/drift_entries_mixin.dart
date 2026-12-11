import 'package:drift/drift.dart';
import '../../core/network/sync_codec.dart';
import '../../data/models/account_model.dart';
import '../../data/models/party_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/transaction_model.dart';
import '../models/audit_log_model.dart';
import '../security/access_control_service.dart';
import 'database.dart';
import 'drift_ledger_base.dart';
import 'ledger_command_writer.dart';
import 'ledger_entry_balance.dart';
export 'ledger_entry_balance.dart' show calculatePartyBalanceFromRows;

/// Mixin handling Ledger Entries and running balance recalculation for DriftLedgerRepository.
mixin DriftEntriesMixin on DriftLedgerRepositoryBase {
  Future<List<LedgerEntry>> getEntriesForParty(String partyId) async {
    await ensureInitialized();

    final query = db.select(db.ledgerEntries)
      ..where(
        (t) => t.partyId.equals(partyId) & t.companyId.equals(currentCompanyId),
      )
      ..orderBy([
        (t) => OrderingTerm.asc(t.date),
        (t) => OrderingTerm.asc(t.createdAt),
        (t) => OrderingTerm.asc(t.id),
      ]);

    final rows = await query.get();

    final canonical = await hasLedgerWorkspace(db, currentCompanyId);
    final postings = canonical
        ? await readLedgerPartyPostings(db, currentCompanyId, partyId: partyId)
        : const <LedgerPartyPosting>[];
    final running = ledgerRunningBalances(postings);
    final projected = ledgerEntryPostings(postings);
    int currentBalance = 0;
    final List<LedgerEntry> entriesWithRunningBalance = [];

    final balance = LedgerEntryBalance(rows);
    for (final row in rows) {
      if (row.isDeleted || balance.isLegacyOffset(row)) continue;
      currentBalance += balance.delta(row);
      final posting = projected[(partyId, row.id)];
      entriesWithRunningBalance.add(
        LedgerEntry(
          id: row.id,
          partyId: row.partyId,
          amountInCents: posting?.delta.abs() ?? row.amountInCents,
          type: posting == null ? row.type : posting.delta > 0 ? EntryType.gave : EntryType.got,
          date: row.date,
          note: row.note,
          paymentMethod: LedgerPaymentMethod.fromName(row.paymentMethod),
          kind: row.entryKind,
          receiptPhotoUrl: row.receiptPhotoUrl,
          runningBalanceInCents: canonical ? running[(partyId, posting?.journal)] : currentBalance,
          isVoided: row.isVoided,
        ),
      );
    }

    return List.unmodifiable(entriesWithRunningBalance);
  }

  @override
  Future<void> addEntry(LedgerEntry entry, {bool notify = true}) async {
    await ensureInitialized();

    if (entry.amountInCents <= 0) {
      throw ArgumentError.value(entry.amountInCents);
    }
    if (entry.id.startsWith('vch_entry_') || entry.id.startsWith('open_') ||
        entry.id.startsWith('journal_entry_')) {
      throw ArgumentError.value(
        entry.id,
        'id',
        'Reserved ledger projection ID',
      );
    }

    final entryId = entry.id.trim().isEmpty ? uuid.v4() : entry.id;
    final effectiveEntry = entry.id == entryId
        ? entry
        : entry.copyWith(id: entryId);

    await db.transaction(() async {
      await requireLedgerProfile();
      final party = await getPartyById(entry.partyId);
      AccessControlService.verifyPermission(
        currentRole,
        party.type == PartyType.customer
            ? UserAction.createCustomerEntry
            : UserAction.createSupplierEntry,
      );
      final previous = await (db.select(
        db.ledgerEntries,
      )..where((t) => t.id.equals(entryId))).getSingleOrNull();
      if (previous != null) {
        if (!_matchesRequest(previous, effectiveEntry)) {
          throw StateError(
            'Ledger entry ID already exists with different data',
          );
        }
        return;
      }
      final now = DateTime.now();
      await _insertEntryPosting(effectiveEntry, party, now);

      await recordAuditLog(
        entityType: 'ledger_entry',
        entityId: effectiveEntry.id,
        action: AuditAction.insert,
        newState: effectiveEntry.toMap(),
      );
    });

    if (notify) {
      updateStreamController.add(null);
      triggerBackgroundSync();
    }
  }

  bool _matchesRequest(LedgerEntryTableData row, LedgerEntry entry) =>
      row.companyId == currentCompanyId &&
      row.partyId == entry.partyId &&
      row.amountInCents == entry.amountInCents &&
      row.type == entry.type &&
      row.date.millisecondsSinceEpoch ~/ 1000 ==
          entry.date.millisecondsSinceEpoch ~/ 1000 &&
      row.note == entry.note &&
      row.paymentMethod == entry.paymentMethod?.name &&
      row.entryKind == entry.kind &&
      row.receiptPhotoUrl == entry.receiptPhotoUrl;

  Future<void> _insertEntryPosting(
    LedgerEntry effectiveEntry,
    Party party,
    DateTime now, {
    LedgerCommandWriter? commands,
    bool stagePosting = true,
  }) async {
    commands ??= await LedgerCommandWriter.forCompany(db, currentCompanyId);
    await db
        .into(db.ledgerEntries)
        .insert(
          LedgerEntriesCompanion.insert(
            id: effectiveEntry.id,
            companyId: Value(currentCompanyId),
            partyId: effectiveEntry.partyId,
            amountInCents: effectiveEntry.amountInCents,
            type: effectiveEntry.type,
            date: effectiveEntry.date,
            note: Value(effectiveEntry.note),
            paymentMethod: Value(effectiveEntry.paymentMethod?.name),
            entryKind: Value(effectiveEntry.kind),
            receiptPhotoUrl: Value(effectiveEntry.receiptPhotoUrl),
            isVoided: const Value(false),
            createdAt: Value(now),
            updatedAt: Value(now),
            isDeleted: const Value(false),
            syncStatus: const Value(SyncRecordStatus.pending),
          ),
        );

    if (commands == null) await _queueEntry((await _findEntry(effectiveEntry.id))!);
    final journalId = await _postEntryJournal(
      effectiveEntry, party, now, useLegacyOutbox: commands == null,
    );
    if (commands != null && stagePosting) {
      await _stageEntryPosting(commands, journalId, effectiveEntry, party);
    }
    await _recalculatePartyBalanceInTx(
      effectiveEntry.partyId, useLegacyOutbox: commands == null,
    );
  }

  Future<void> _stageEntryPosting(
    LedgerCommandWriter commands,
    String journalId,
    LedgerEntry entry,
    Party party, {
    Map<String, dynamic>? reversal,
  }) async {
    final opening = entry.id.startsWith('entry_init_');
    final payment = entry.isPaymentFor(party.type);
    try {
      final posting = await commands.posting(
        await commands.localJournal(journalId),
        source: opening ? 'opening' : 'party_activity',
        activityKind: payment ? 'payment' : 'credit',
        paymentMethod: entry.effectivePaymentMethod?.name,
        receipt: entry.receiptPhotoUrl,
      );
      if (reversal == null) {
        await commands.stage('post_journal', posting);
      } else {
        await commands.stage('replace_journal', {
          'reversal': reversal, 'replacement': posting,
        });
      }
    } on UnsupportedError catch (error) {
      await commands.blocked(error.message ?? 'Unsupported Ledger posting.', entry.id);
    }
  }

  Future<String> _postEntryJournal(
    LedgerEntry effectiveEntry,
    Party party,
    DateTime now, {
    required bool useLegacyOutbox,
  }) async {
    await postingEngine.ensureCompanyAccounts(
      currentCompanyId, fillLedgerDefaults: !useLegacyOutbox,
    );
    final isCustomer = party.type == PartyType.customer;
    final arAccountId = '${currentCompanyId}_${DefaultAccounts.arId}';
    final apAccountId = '${currentCompanyId}_${DefaultAccounts.apId}';
    final method = effectiveEntry.effectivePaymentMethod;
    final settlementAccount =
        method == null || method == LedgerPaymentMethod.cash
        ? DefaultAccounts.cashId
        : DefaultAccounts.bankId;
    final cashAccountId = '${currentCompanyId}_$settlementAccount';
    final salesAccountId = '${currentCompanyId}_${DefaultAccounts.salesId}';
    final purchasesAccountId =
        '${currentCompanyId}_${DefaultAccounts.purchasesCogsId}';

    final partyAccount = isCustomer ? arAccountId : apAccountId;
    final debitParty = effectiveEntry.type == EntryType.gave;
    final String otherAccount;
    final String description;
    if (effectiveEntry.id.startsWith('entry_init_')) {
      otherAccount =
          '${currentCompanyId}_${DefaultAccounts.openingBalanceEquityId}';
      description = 'Opening Balance';
    } else if (effectiveEntry.isPaymentFor(party.type)) {
      otherAccount = cashAccountId;
      description = effectiveEntry.type == EntryType.got
          ? 'Payment received'
          : 'Payment paid';
    } else {
      otherAccount = isCustomer ? salesAccountId : purchasesAccountId;
      description = 'Credit entry';
    }
    final drAcc = debitParty ? partyAccount : otherAccount;
    final crAcc = debitParty ? otherAccount : partyAccount;
    final note = LedgerPaymentMethod.strip(effectiveEntry.note) ?? description;

    final jnlId = 'jnl_entry_${effectiveEntry.id}';
    final jnlNumber =
        'JNL-ENT-${effectiveEntry.id.length > 8 ? effectiveEntry.id.substring(0, 8) : effectiveEntry.id}';

    await db
        .into(db.journals)
        .insert(
          JournalsCompanion.insert(
            id: jnlId,
            companyId: Value(currentCompanyId),
            journalNumber: jnlNumber,
            date: effectiveEntry.date,
            narration: Value(note),
            totalAmountInCents: Value(effectiveEntry.amountInCents),
            status: const Value('posted'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

    await db
        .into(db.journalLines)
        .insert(
          JournalLinesCompanion.insert(
            id: '${jnlId}_dr',
            companyId: Value(currentCompanyId),
            journalId: jnlId,
            accountId: drAcc,
            partyId: Value(useLegacyOutbox || drAcc == partyAccount
                ? effectiveEntry.partyId : null),
            debitInCents: Value(effectiveEntry.amountInCents),
            creditInCents: const Value(0),
            narration: Value(note),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

    await db
        .into(db.journalLines)
        .insert(
          JournalLinesCompanion.insert(
            id: '${jnlId}_cr',
            companyId: Value(currentCompanyId),
            journalId: jnlId,
            accountId: crAcc,
            partyId: Value(useLegacyOutbox || crAcc == partyAccount
                ? effectiveEntry.partyId : null),
            debitInCents: const Value(0),
            creditInCents: Value(effectiveEntry.amountInCents),
            narration: Value(note),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

    if (useLegacyOutbox) await _queueJournal(jnlId);
    await _recalculateAccountBalanceInTx(drAcc);
    await _recalculateAccountBalanceInTx(crAcc);
    return jnlId;
  }

  Future<LedgerEntryTableData?> _findEntry(String id) =>
      (db.select(db.ledgerEntries)..where(
            (t) => t.id.equals(id) & t.companyId.equals(currentCompanyId),
          ))
          .getSingleOrNull();

  Future<void> _queueEntry(LedgerEntryTableData row) => recordOutboxEntry(
    targetTable: 'ledger_entries',
    recordId: row.id,
    mutationType: 'UPSERT',
    payload: {
      ...(row.toJson()..removeWhere(
        (key, value) =>
            (key == 'paymentMethod' || key == 'entryKind') && value == null,
      )),
      'date': encodeTime(row.date),
      'createdAt': encodeTime(row.createdAt),
      'updatedAt': encodeTime(row.updatedAt),
    },
  );

  Future<void> _queueJournal(String id) async {
    final journal =
        await (db.select(db.journals)..where(
              (t) => t.id.equals(id) & t.companyId.equals(currentCompanyId),
            ))
            .getSingle();
    await recordOutboxEntry(
      targetTable: 'journals',
      recordId: id,
      mutationType: 'UPSERT',
      payload: {
        ...journal.toJson(),
        'date': encodeTime(journal.date),
        'createdAt': encodeTime(journal.createdAt),
        'updatedAt': encodeTime(journal.updatedAt),
      },
    );
    final lines =
        await (db.select(db.journalLines)..where(
              (t) =>
                  t.journalId.equals(id) & t.companyId.equals(currentCompanyId),
            ))
            .get();
    for (final line in lines) {
      await recordOutboxEntry(
        targetTable: 'journal_lines',
        recordId: line.id,
        mutationType: 'UPSERT',
        payload: {
          ...line.toJson(),
          'createdAt': encodeTime(line.createdAt),
          'updatedAt': encodeTime(line.updatedAt),
        },
      );
    }
  }

  Future<void> _voidEntryInTransaction(
    LedgerEntryTableData entry,
    DateTime now, {
    required bool useLegacyOutbox,
  }) async {
    if (entry.id.startsWith('open_')) {
      throw StateError('Correct opening balances through their source journal');
    }
    await (db.update(
      db.ledgerEntries,
    )..where((t) => t.id.equals(entry.id))).write(
      LedgerEntriesCompanion(
        isVoided: const Value(true),
        revision: Value(entry.revision + 1),
        updatedAt: Value(now),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );
    if (useLegacyOutbox) await _queueEntry((await _findEntry(entry.id))!);

    final journalId = await _journalIdFor(entry);
    final journal =
        await (db.select(db.journals)..where(
              (row) =>
                  row.id.equals(journalId) &
                  row.companyId.equals(currentCompanyId),
            ))
            .getSingleOrNull();
    if (journal == null) return;
    await (db.update(db.journals)..where(
          (t) => t.id.equals(journalId) & t.companyId.equals(currentCompanyId),
        ))
        .write(
          JournalsCompanion(
            status: const Value('voided'),
            revision: Value(journal.revision + 1),
            updatedAt: Value(now),
            syncStatus: const Value(SyncRecordStatus.pending),
          ),
        );
    if (useLegacyOutbox) await _queueJournal(journalId);
    final lines =
        await (db.select(db.journalLines)..where(
              (t) =>
                  t.journalId.equals(journalId) &
                  t.companyId.equals(currentCompanyId),
            ))
            .get();
    for (final accountId in lines.map((line) => line.accountId).toSet()) {
      await _recalculateAccountBalanceInTx(accountId);
    }
  }

  Future<String> _journalIdFor(LedgerEntryTableData entry) async {
    final restored = await (db.select(db.journals)..where((row) =>
        row.id.equals(entry.id) & row.companyId.equals(currentCompanyId) &
        row.remoteUpdatedAt.isNotNull())).getSingleOrNull();
    return restored?.id ?? 'jnl_entry_${entry.id}';
  }

  Future<void> updateEntry(LedgerEntry entry) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(currentRole, UserAction.updateEntry);
    if (entry.amountInCents <= 0) {
      throw ArgumentError.value(entry.amountInCents);
    }

    await db.transaction(() async {
      await requireLedgerProfile();
      final original = await _findEntry(entry.id);
      if (original == null ||
          original.isDeleted ||
          original.partyId != entry.partyId) {
        throw StateError('Ledger entry unavailable for correction');
      }
      if (entry.id.startsWith('vch_entry_') || entry.id.startsWith('open_') ||
          entry.id.startsWith('journal_entry_')) {
        throw StateError('Correct this entry through its source document');
      }

      final replacement = entry.copyWith(
        id: entry.id.startsWith('entry_init_')
            ? 'entry_init_corrected_${entry.id}'
            : 'corrected_${entry.id}',
        isVoided: false,
      );
      if (original.isVoided) {
        final savedCorrection = await _findEntry(replacement.id);
        if (savedCorrection != null &&
            _matchesRequest(savedCorrection, replacement)) {
          return;
        }
        throw StateError('This transaction was already voided or corrected');
      }
      if (_matchesRequest(original, entry)) return;

      final party = await getPartyById(original.partyId);
      final commands = await LedgerCommandWriter.forCompany(db, currentCompanyId);
      final now = DateTime.now();
      final financialChange =
          original.entryKind != entry.kind ||
          (LedgerPaymentMethod.fromName(original.paymentMethod) ??
                  LedgerPaymentMethod.read(original.note)) !=
              entry.effectivePaymentMethod ||
          original.amountInCents != entry.amountInCents ||
          original.type != entry.type ||
          original.date.millisecondsSinceEpoch ~/ 1000 !=
              entry.date.millisecondsSinceEpoch ~/ 1000;
      if (financialChange || commands != null) {
        final originalJournalId = await _journalIdFor(original);
        final hasOriginal = await commands?.hasLocalPosting(originalJournalId) ?? false;
        await _voidEntryInTransaction(original, now, useLegacyOutbox: commands == null);
        await _insertEntryPosting(
          replacement, party, now, commands: commands, stagePosting: false,
        );
        if (commands != null) {
          if (hasOriginal) {
            await _stageEntryPosting(
              commands, 'jnl_entry_${replacement.id}', replacement, party,
              reversal: commands.reversal(originalJournalId, original.date),
            );
          } else {
            await commands.blocked('Original entry has no normalized posting.', original.id);
          }
        }
        await recordAuditLog(
          entityType: 'ledger_entry',
          entityId: entry.id,
          action: AuditAction.update,
          oldState: original.toJson(),
          newState: (await _findEntry(replacement.id))!.toJson(),
        );
      } else {
        await (db.update(
          db.ledgerEntries,
        )..where((t) => t.id.equals(entry.id))).write(
          LedgerEntriesCompanion(
            note: Value(entry.note),
            paymentMethod: Value(entry.paymentMethod?.name),
            receiptPhotoUrl: Value(entry.receiptPhotoUrl),
            revision: Value(original.revision + 1),
            updatedAt: Value(now),
            syncStatus: const Value(SyncRecordStatus.pending),
          ),
        );
        final updated = (await _findEntry(entry.id))!;
        await _queueEntry(updated);
        await recordAuditLog(
          entityType: 'ledger_entry',
          entityId: entry.id,
          action: AuditAction.update,
          oldState: original.toJson(),
          newState: updated.toJson(),
        );
      }
    });
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  Future<void> deleteEntry(String entryId) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(currentRole, UserAction.voidEntry);
    await db.transaction(() async {
      await requireLedgerProfile();
      final original = await _findEntry(entryId);
      if (original == null || original.isDeleted || original.isVoided) return;
      if (entryId.startsWith('open_') || entryId.startsWith('journal_entry_')) {
        throw StateError('Correct this entry through its source document');
      }
      await getPartyById(original.partyId);
      if (entryId.startsWith('vch_entry_')) {
        await postingEngine.voidVoucher(
          voucherId: entryId.substring('vch_entry_'.length),
          companyId: currentCompanyId,
          userId: currentUserId,
        );
        return;
      }
      final commands = await LedgerCommandWriter.forCompany(db, currentCompanyId);
      final now = DateTime.now();
      final journalId = await _journalIdFor(original);
      if (commands != null) {
        final journal = await (db.select(db.journals)..where((row) =>
          row.id.equals(journalId) & row.companyId.equals(currentCompanyId)))
            .getSingleOrNull();
        if (journal == null || !await commands.hasLocalPosting(journalId)) {
          await commands.blocked('Original entry has no normalized posting.', original.id);
        } else {
          await commands.stage('reverse_journal', commands.reversal(
            journalId, now.isBefore(journal.date) ? journal.date : now,
          ));
        }
      }
      await _voidEntryInTransaction(original, now, useLegacyOutbox: commands == null);
      await _recalculatePartyBalanceInTx(
        original.partyId, useLegacyOutbox: commands == null,
      );
      await recordAuditLog(
        entityType: 'ledger_entry',
        entityId: entryId,
        action: AuditAction.voided,
        oldState: original.toJson(),
        newState: (await _findEntry(entryId))!.toJson(),
      );
    });
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  Future<(int totalReceivable, int totalPayable)> getBusinessSummary() async {
    await ensureInitialized();

    final parties =
        await (db.select(db.parties)..where(
              (t) =>
                  t.companyId.equals(currentCompanyId) &
                  t.isDeleted.equals(false),
            ))
            .get();
    int totalReceivable = 0;
    int totalPayable = 0;

    if (await hasLedgerWorkspace(db, currentCompanyId)) {
      final positions = await readLedgerTradePositions(db, currentCompanyId);
      for (final party in parties) {
        final position = positions[party.id];
        totalReceivable += position?.receivables ?? 0;
        totalPayable += position?.payables ?? 0;
      }
      return (totalReceivable, totalPayable);
    }

    final balances = await readLedgerPartyBalances(db, currentCompanyId);
    for (final p in parties) {
      final balance = balances[p.id] ?? p.netBalanceInCents;
      if (balance > 0) {
        totalReceivable += balance;
      } else if (balance < 0) {
        totalPayable -= balance;
      }
    }

    return (totalReceivable, totalPayable);
  }

  Future<void> _recalculatePartyBalanceInTx(
    String partyId, {required bool useLegacyOutbox}
  ) async {
    final partyQuery = db.select(db.parties)
      ..where(
        (t) => t.id.equals(partyId) & t.companyId.equals(currentCompanyId),
      );
    final party = await partyQuery.getSingleOrNull();
    if (party == null) return;

    final entriesQuery = db.select(db.ledgerEntries)
      ..where(
        (t) => t.partyId.equals(partyId) & t.companyId.equals(currentCompanyId),
      );
    final entries = await entriesQuery.get();

    final newBalance = useLegacyOutbox ? calculatePartyBalanceFromRows(entries) :
        (await readLedgerPartyBalances(db, currentCompanyId))[partyId] ?? 0;
    DateTime latestDate = party.lastUpdated;

    for (final entry in entries) {
      if (!entry.isDeleted && entry.date.isAfter(latestDate)) {
        latestDate = entry.date;
      }
    }

    await (db.update(db.parties)..where(
          (t) => t.id.equals(partyId) & t.companyId.equals(currentCompanyId),
        ))
        .write(
          PartiesCompanion(
            netBalanceInCents: Value(newBalance),
            lastUpdated: Value(latestDate),
            updatedAt: Value(DateTime.now()),
            syncStatus: const Value(SyncRecordStatus.pending),
          ),
        );

    if (!useLegacyOutbox) return;
    final updatedPartyRow =
        await (db.select(db.parties)..where(
              (t) =>
                  t.id.equals(partyId) & t.companyId.equals(currentCompanyId),
            ))
            .getSingle();

    await recordOutboxEntry(
      targetTable: 'parties',
      recordId: partyId,
      mutationType: 'UPDATE',
      payload: {
        'id': updatedPartyRow.id,
        'companyId': currentCompanyId,
        'name': updatedPartyRow.name,
        'phoneNumber': updatedPartyRow.phoneNumber,
        'type': updatedPartyRow.type.name,
        'netBalanceInCents': updatedPartyRow.netBalanceInCents,
        'lastUpdated': encodeTime(updatedPartyRow.lastUpdated),
        'isDeleted': updatedPartyRow.isDeleted,
        'updatedAt': encodeTime(updatedPartyRow.updatedAt),
      },
    );
  }

  Future<void> _recalculateAccountBalanceInTx(String accountId) =>
      refreshLedgerAccountBalances(db, currentCompanyId, accountId: accountId);
}
