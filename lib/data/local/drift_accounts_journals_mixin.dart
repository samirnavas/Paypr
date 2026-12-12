import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import '../../core/network/ledger_sync_serializer.dart';
import '../../core/network/drift_ledger_projection.dart'
    show hasLedgerJournalReversal;
import '../../data/models/account_model.dart';
import '../../data/models/journal_model.dart';
import '../../domain/exceptions/ledger_exceptions.dart';
import 'database.dart';
import '../models/rbac_model.dart';
import '../security/access_control_service.dart';
import '../services/data_import_service.dart';
import 'ledger_entry_balance.dart';
import 'drift_ledger_base.dart';
import 'ledger_command_writer.dart';

/// Mixin handling Accounts and Journals for DriftLedgerRepository.
mixin DriftAccountsJournalsMixin on DriftLedgerRepositoryBase {
  Future<List<AccountModel>> getAccounts({AccountType? type}) async {
    await ensureInitialized();
    await postingEngine.ensureCompanyAccounts(
      currentCompanyId,
      fillLedgerDefaults: await hasLedgerWorkspace(db, currentCompanyId),
    );
    final balances = await readLedgerAccountBalances(db, currentCompanyId);

    final query = db.select(db.accounts)
      ..where(
        (t) => t.companyId.equals(currentCompanyId) & t.isDeleted.equals(false),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.code)]);

    if (type != null) {
      query.where((t) => t.type.equals(type.name));
    }

    final rows = await query.get();
    return rows
        .map(
          (r) => AccountModel(
            id: r.id,
            companyId: r.companyId,
            code: r.code,
            name: r.name,
            type: AccountType.values.firstWhere(
              (e) => e.name.toLowerCase() == r.type.toLowerCase(),
              orElse: () => AccountType.asset,
            ),
            parentAccountId: r.parentAccountId,
            kind: r.kind,
            isSystem: r.isSystem,
            isActive: r.isActive,
            description: r.description,
            currentBalanceInCents: balances[r.id] ?? 0,
            createdAt: r.createdAt,
            updatedAt: r.updatedAt,
          ),
        )
        .toList();
  }

  Future<void> recomputeAllBalances(String companyId) async {
    await ensureInitialized();
    if (companyId != currentCompanyId) {
      throw StateError('Account scope changed');
    }
    await db.transaction(() async {
      await refreshLedgerAccountBalances(db, companyId, preserveUnlinked: true);
      final totals = await readLedgerPartyBalances(db, companyId);
      final parties = await (db.select(
        db.parties,
      )..where((row) => row.companyId.equals(companyId))).get();
      for (final party in parties) {
        final amount = totals[party.id];
        if (amount == null) continue;
        await (db.update(db.parties)..where(
              (row) =>
                  row.id.equals(party.id) & row.companyId.equals(companyId),
            ))
            .write(PartiesCompanion(netBalanceInCents: Value(amount)));
      }
    });
    updateStreamController.add(null);
  }

  Future<AccountModel> getAccountById(String id) async {
    await ensureInitialized();
    final balances = await readLedgerAccountBalances(
      db,
      currentCompanyId,
      accountId: id,
    );
    final r =
        await (db.select(db.accounts)..where(
              (t) =>
                  t.id.equals(id) &
                  t.companyId.equals(currentCompanyId) &
                  t.isDeleted.equals(false),
            ))
            .getSingleOrNull();

    if (r == null) {
      throw AccountNotFoundException(id);
    }

    return AccountModel(
      id: r.id,
      companyId: r.companyId,
      code: r.code,
      name: r.name,
      type: AccountType.values.firstWhere(
        (e) => e.name.toLowerCase() == r.type.toLowerCase(),
        orElse: () => AccountType.asset,
      ),
      parentAccountId: r.parentAccountId,
      isSystem: r.isSystem,
      isActive: r.isActive,
      description: r.description,
      currentBalanceInCents: balances[id] ?? 0,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
    );
  }

  Future<void> addAccount(AccountModel account) =>
      _saveAccount(account, create: true);

  Future<void> updateAccount(AccountModel account) =>
      _saveAccount(account, create: false);

  Future<void> _saveAccount(
    AccountModel account, {
    required bool create,
  }) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(
      currentRole,
      UserAction.editCompanySettings,
    );
    await db.transaction(() async {
      await requireLedgerProfile();
      if (account.companyId != currentCompanyId) {
        throw StateError('Account belongs to another workspace');
      }
      final commands = await LedgerCommandWriter.forCompany(
        db,
        currentCompanyId,
      );
      final code = account.code.trim();
      final name = account.name.trim();
      if (code.isEmpty || name.isEmpty) {
        throw ArgumentError('Account code and name are required.');
      }
      final rows = await (db.select(
        db.accounts,
      )..where((row) => row.companyId.equals(currentCompanyId))).get();
      final byId = {for (final row in rows) row.id: row};
      final existing = byId[account.id];
      if (create ? existing != null : existing == null || existing.isDeleted) {
        throw StateError('Account is unavailable for this edit.');
      }
      if (!account.isSystem &&
          existing?.isSystem != true &&
          !DefaultAccounts.isValidCodeForType(code, account.type)) {
        final range = DefaultAccounts.codeRangeFor(account.type);
        throw ArgumentError(
          'Account code must be between ${range.min} and ${range.max} for ${account.type.displayName}.',
        );
      }
      if (create && account.isSystem) {
        throw ArgumentError('System accounts are managed by Ledger.');
      }
      if (existing != null && existing.type != account.type.name) {
        final posted =
            await (db.select(db.journalLines)
                  ..where(
                    (line) =>
                        line.companyId.equals(currentCompanyId) &
                        line.accountId.equals(account.id),
                  )
                  ..limit(1))
                .getSingleOrNull();
        final referencedByVoucher =
            await (db.select(db.vouchers)
                  ..where(
                    (v) =>
                        v.companyId.equals(currentCompanyId) &
                        v.isDeleted.equals(false) &
                        (v.categoryAccountId.equals(account.id) |
                            v.walletAccountId.equals(account.id) |
                            v.toWalletAccountId.equals(account.id)),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (existing.isSystem || posted != null || referencedByVoucher != null) {
          throw StateError(
            'The type of an account with journal or voucher history cannot change.',
          );
        }
        if (rows.any(
          (row) => row.parentAccountId == account.id && !row.isDeleted,
        )) {
          throw StateError(
            'Move sub-accounts before changing this account type.',
          );
        }
      }
      if (existing?.isSystem == true &&
          (!account.isActive ||
              account.parentAccountId != existing?.parentAccountId)) {
        throw StateError(
          'System accounts must remain active in their existing group.',
        );
      }
      if (rows.any(
        (row) =>
            row.id != account.id &&
            row.code.toLowerCase() == code.toLowerCase(),
      )) {
        throw ArgumentError('Account code is already in use.');
      }
      var parentId = account.parentAccountId;
      final visited = {account.id};
      while (parentId != null) {
        final parent = byId[parentId];
        if (parent == null ||
            parent.isDeleted ||
            !parent.isActive ||
            parent.type != account.type.name ||
            !visited.add(parentId)) {
          throw ArgumentError(
            'Choose an active parent of the same type without a cycle.',
          );
        }
        parentId = parent.parentAccountId;
      }
      final now = DateTime.now();
      final id = account.id.isEmpty ? uuid.v4() : account.id;
      final fields = AccountsCompanion.insert(
        id: id,
        companyId: Value(currentCompanyId),
        code: code,
        name: name,
        type: account.type.name,
        kind: Value(existing?.kind ?? account.kind),
        parentAccountId: Value(account.parentAccountId),
        isSystem: Value(existing?.isSystem ?? false),
        isActive: Value(account.isActive),
        description: Value(account.description?.trim()),
        createdAt: Value(existing?.createdAt ?? now),
        updatedAt: Value(now),
        syncStatus: const Value(SyncRecordStatus.pending),
      );
      if (create) {
        await db.into(db.accounts).insert(fields);
      } else {
        await (db.update(db.accounts)..where(
              (row) =>
                  row.id.equals(id) & row.companyId.equals(currentCompanyId),
            ))
            .write(fields);
      }
      await commands?.account(id, ensure: false);
      await refreshLedgerAccountBalances(db, currentCompanyId, accountId: id);
    });
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  Future<void> deleteAccount(String accountId) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(
      currentRole,
      UserAction.editCompanySettings,
    );
    await db.transaction(() async {
      await requireLedgerProfile();
      final existing =
          await (db.select(db.accounts)..where(
                (row) =>
                    row.id.equals(accountId) &
                    row.companyId.equals(currentCompanyId) &
                    row.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (existing == null) {
        throw AccountNotFoundException(accountId);
      }
      if (existing.isSystem) {
        throw StateError('System-managed accounts cannot be deleted.');
      }
      final posted =
          await (db.select(db.journalLines)
                ..where(
                  (line) =>
                      line.companyId.equals(currentCompanyId) &
                      line.accountId.equals(accountId),
                )
                ..limit(1))
              .getSingleOrNull();
      if (posted != null) {
        throw StateError(
          'Accounts with transaction history cannot be deleted. Archive the account instead.',
        );
      }
      final voucherRef =
          await (db.select(db.vouchers)
                ..where(
                  (v) =>
                      v.companyId.equals(currentCompanyId) &
                      v.isDeleted.equals(false) &
                      (v.categoryAccountId.equals(accountId) |
                          v.walletAccountId.equals(accountId) |
                          v.toWalletAccountId.equals(accountId)),
                )
                ..limit(1))
              .getSingleOrNull();
      if (voucherRef != null) {
        throw StateError(
          'Accounts referenced by vouchers cannot be deleted. Archive the account instead.',
        );
      }
      final child =
          await (db.select(db.accounts)
                ..where(
                  (row) =>
                      row.companyId.equals(currentCompanyId) &
                      row.parentAccountId.equals(accountId) &
                      row.isDeleted.equals(false),
                )
                ..limit(1))
              .getSingleOrNull();
      if (child != null) {
        throw StateError(
          'Remove or move sub-accounts before deleting this account.',
        );
      }

      final commands = await LedgerCommandWriter.forCompany(
        db,
        currentCompanyId,
      );
      final now = DateTime.now();
      if (existing.revision > 0 && commands != null) {
        await commands.writeEntity(
          'accounts',
          accountId,
          existing.revision,
          {'deleted_at': true},
        );
      }
      await (db.update(db.accounts)..where(
            (row) =>
                row.id.equals(accountId) &
                row.companyId.equals(currentCompanyId),
          ))
          .write(
            AccountsCompanion(
              isActive: const Value(false),
              isDeleted: const Value(true),
              revision: existing.revision > 0 && commands != null
                  ? Value(existing.revision + 1)
                  : const Value.absent(),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
    });
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  Future<void> postAccountOpeningBalance({
    required String accountId,
    required int amountInCents,
    required DateTime date,
    bool? isDebit,
    String? idempotencyKey,
    String? narration,
  }) async {
    if (amountInCents <= 0) {
      throw ArgumentError('Opening balance must be greater than zero.');
    }
    await ensureInitialized();
    AccessControlService.verifyPermission(
      currentRole,
      UserAction.editCompanySettings,
    );
    await requireLedgerProfile();
    await postingEngine.ensureCompanyAccounts(
      currentCompanyId,
      fillLedgerDefaults: true,
    );
    final accountRow =
        await (db.select(db.accounts)..where(
              (row) =>
                  row.id.equals(accountId) &
                  row.companyId.equals(currentCompanyId) &
                  row.isDeleted.equals(false),
            ))
            .getSingleOrNull();
    if (accountRow == null) {
      throw AccountNotFoundException(accountId);
    }
    final equityId =
        '${currentCompanyId}_${DefaultAccounts.openingBalanceEquityId}';
    if (accountId == equityId) {
      throw ArgumentError(
        'Cannot post an opening balance directly to Opening Balance Equity.',
      );
    }
    final type = AccountType.values.firstWhere(
      (e) => e.name.toLowerCase() == accountRow.type.toLowerCase(),
      orElse: () => AccountType.asset,
    );
    final effectiveDebit = isDebit ?? type.isDebitNormal;
    final now = DateTime.now();
    final journalId = idempotencyKey != null
        ? uuid.v5(
            Namespace.url.value,
            'ledgerpulse:$currentCompanyId:opening:$accountId:$idempotencyKey',
          )
        : uuid.v4();
    if (idempotencyKey != null) {
      final existingJournal =
          await (db.select(db.journals)..where(
                (row) =>
                    row.id.equals(journalId) &
                    row.companyId.equals(currentCompanyId) &
                    row.isDeleted.equals(false) &
                    row.status.equals('posted'),
              ))
              .getSingleOrNull();
      if (existingJournal != null) {
        return;
      }
    }
    final journalNumber =
        'OB-${now.millisecondsSinceEpoch % 100000}-${journalId.substring(0, 4).toUpperCase()}';
    final memo = (narration?.trim().isNotEmpty ?? false)
        ? narration!.trim()
        : 'Opening balance · ${accountRow.name}';

    await postingEngine.postJournalEntry(
      journal: JournalModel(
        id: journalId,
        companyId: currentCompanyId,
        journalNumber: journalNumber,
        date: date,
        narration: memo,
        status: 'posted',
        createdAt: now,
        updatedAt: now,
        lines: [
          JournalLineModel(
            id: uuid.v4(),
            companyId: currentCompanyId,
            journalId: journalId,
            accountId: accountId,
            debitInCents: effectiveDebit ? amountInCents : 0,
            creditInCents: effectiveDebit ? 0 : amountInCents,
            narration: memo,
            createdAt: now,
            updatedAt: now,
          ),
          JournalLineModel(
            id: uuid.v4(),
            companyId: currentCompanyId,
            journalId: journalId,
            accountId: equityId,
            debitInCents: effectiveDebit ? 0 : amountInCents,
            creditInCents: effectiveDebit ? amountInCents : 0,
            narration: 'Opening Balance Equity offset',
            createdAt: now,
            updatedAt: now,
          ),
        ],
      ),
      userId: currentUserId,
    );
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  /// Sets the net opening amount for an asset by posting the difference against
  /// Opening Balance Equity. Existing opening entries remain in the audit trail.
  Future<void> setAssetOpeningBalance({
    required String accountId,
    required int amountInCents,
    required DateTime date,
  }) async {
    if (amountInCents < 0) {
      throw ArgumentError('Opening balance must be zero or greater.');
    }
    await ensureInitialized();
    AccessControlService.verifyPermission(currentRole, UserAction.editCompanySettings);
    await requireLedgerProfile();
    await postingEngine.ensureCompanyAccounts(currentCompanyId, fillLedgerDefaults: true);
    final account = await (db.select(db.accounts)..where((row) =>
        row.companyId.equals(currentCompanyId) & row.id.equals(accountId) &
        row.isDeleted.equals(false) & row.isActive.equals(true))).getSingleOrNull();
    if (account == null || account.type != AccountType.asset.name) {
      throw ArgumentError('Choose an active asset account.');
    }
    final existingJournals = await (db.select(db.journals)..where((row) =>
        row.companyId.equals(currentCompanyId) & row.isDeleted.equals(false) &
        row.status.equals('posted') &
        (row.journalNumber.like('JNL-OPENING%') | row.journalNumber.like('OB-%')))).get();
    final ids = existingJournals.map((journal) => journal.id).toSet();
    var existingOpening = 0;
    if (ids.isNotEmpty) {
      final lines = await (db.select(db.journalLines)..where((line) =>
          line.companyId.equals(currentCompanyId) & line.accountId.equals(accountId) &
          line.journalId.isIn(ids) & line.isDeleted.equals(false))).get();
      existingOpening = lines.fold<int>(0, (sum, line) =>
          sum + line.debitInCents - line.creditInCents);
    }
    final difference = amountInCents - existingOpening;
    if (difference == 0) return;

    final equityId = '${currentCompanyId}_${DefaultAccounts.openingBalanceEquityId}';
    final now = DateTime.now();
    final journalId = uuid.v4();
    final magnitude = difference.abs();
    final increasesAsset = difference > 0;
    final effectiveDate = DateTime(date.year, date.month, date.day);
    final narration = 'Opening balance adjustment · ${account.name}';
    await postingEngine.postJournalEntry(
      journal: JournalModel(
        id: journalId,
        companyId: currentCompanyId,
        journalNumber: 'JNL-OPENING-ACCOUNT-${account.code}-${now.millisecondsSinceEpoch}',
        date: effectiveDate,
        narration: narration,
        status: 'posted',
        createdAt: now,
        updatedAt: now,
        lines: [
          JournalLineModel(
            id: uuid.v4(), companyId: currentCompanyId, journalId: journalId,
            accountId: accountId,
            debitInCents: increasesAsset ? magnitude : 0,
            creditInCents: increasesAsset ? 0 : magnitude,
            narration: narration, createdAt: now, updatedAt: now,
          ),
          JournalLineModel(
            id: uuid.v4(), companyId: currentCompanyId, journalId: journalId,
            accountId: equityId,
            debitInCents: increasesAsset ? 0 : magnitude,
            creditInCents: increasesAsset ? magnitude : 0,
            narration: 'Opening Balance Equity offset', createdAt: now, updatedAt: now,
          ),
        ],
      ),
      userId: currentUserId,
      opening: true,
    );
    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  Future<List<JournalModel>> getJournals({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    await ensureInitialized();
    final query = db.select(db.journals)
      ..where(
        (t) => t.companyId.equals(currentCompanyId) & t.isDeleted.equals(false),
      )
      ..orderBy([
        (t) => OrderingTerm.desc(t.date),
        (t) => OrderingTerm.desc(t.createdAt),
      ]);

    if (startDate != null) {
      query.where((t) => t.date.isBiggerOrEqualValue(startDate));
    }
    if (endDate != null) {
      query.where((t) => t.date.isSmallerOrEqualValue(endDate));
    }

    final journals = await query.get();
    final List<JournalModel> result = [];

    for (final j in journals) {
      final lines =
          await (db.select(db.journalLines)..where(
                (t) =>
                    t.journalId.equals(j.id) &
                    t.companyId.equals(currentCompanyId) &
                    t.isDeleted.equals(false),
              ))
              .get();

      result.add(
        JournalModel(
          id: j.id,
          companyId: j.companyId,
          journalNumber: j.journalNumber,
          voucherId: j.voucherId,
          date: j.date,
          narration: j.narration,
          totalAmountInCents: j.totalAmountInCents,
          status: j.status,
          lines: lines
              .map(
                (l) => JournalLineModel(
                  id: l.id,
                  companyId: l.companyId,
                  journalId: l.journalId,
                  accountId: l.accountId,
                  partyId: l.partyId,
                  debitInCents: l.debitInCents,
                  creditInCents: l.creditInCents,
                  narration: l.narration,
                  createdAt: l.createdAt,
                  updatedAt: l.updatedAt,
                ),
              )
              .toList(),
          createdAt: j.createdAt,
          updatedAt: j.updatedAt,
        ),
      );
    }

    return result;
  }

  Future<JournalModel> postJournalEntry(JournalModel journal) async {
    await ensureInitialized();
    final result = await postingEngine.postJournalEntry(
      journal: journal.copyWith(companyId: currentCompanyId),
      userId: currentUserId,
    );
    updateStreamController.add(null);
    triggerBackgroundSync();
    return result;
  }

  Future<JournalModel> previewOpeningImport(
    String csv,
    DateTime date, {
    String? replaces,
  }) async {
    await ensureInitialized();
    await requireLedgerProfile();
    final rows = DataImportService.parseOpeningBalanceCsv(csv);
    final accounts = {
      for (final account in await getAccounts())
        if (account.isActive) account.code.toLowerCase(): account,
    };
    final parties = {
      for (final party
          in await (db.select(db.parties)..where(
                (row) =>
                    row.companyId.equals(currentCompanyId) &
                    row.isDeleted.equals(false),
              ))
              .get())
        party.id: party,
    };
    final commands = await LedgerCommandWriter.forCompany(db, currentCompanyId);
    final entries =
        <
          ({
            String identity,
            String account,
            String? party,
            int debit,
            int credit,
          })
        >[];
    for (final row in rows) {
      final account = accounts[row.code.toLowerCase()];
      if (account == null) {
        throw FormatException('Account ${row.code} is unavailable.');
      }
      final party = parties[row.partyId];
      final control = LedgerSyncSerializer.isControl(
        currentCompanyId,
        account.id,
      );
      if (control ? party == null : row.partyId != null) {
        throw FormatException(
          'Account ${row.code} has an invalid party reference.',
        );
      }
      entries.add((
        identity: jsonEncode([
          commands?.id('account', account.id) ?? account.id,
          if (party != null) commands?.id('party', party.id) ?? party.id,
          row.debit,
          row.credit,
        ]),
        account: account.id,
        party: party?.id,
        debit: row.debit,
        credit: row.credit,
      ));
    }
    entries.sort((a, b) => a.identity.compareTo(b.identity));
    final effective = DateTime(date.year, date.month, date.day);
    final workspace = commands?.workspace;
    final id = workspace == null
        ? uuid.v4()
        : uuid.v5(
            workspace,
            jsonEncode([
              'opening',
              LedgerSyncSerializer.date(effective),
              if (replaces != null) commands!.id('journal', replaces),
              for (final entry in entries) entry.identity,
            ]),
          );
    return JournalModel(
      id: id,
      companyId: currentCompanyId,
      journalNumber: 'JNL-OPENING-${date.year}',
      date: effective,
      narration: 'Opening balance import',
      totalAmountInCents: entries.fold(0, (sum, entry) => sum + entry.debit),
      createdAt: effective,
      updatedAt: effective,
      lines: [
        for (final (index, entry) in entries.indexed)
          JournalLineModel(
            id: uuid.v5(id, index.toString()),
            companyId: currentCompanyId,
            journalId: id,
            accountId: entry.account,
            partyId: entry.party,
            debitInCents: entry.debit,
            creditInCents: entry.credit,
            createdAt: effective,
            updatedAt: effective,
          ),
      ],
    );
  }

  Future<JournalModel> postOpeningImport(
    JournalModel journal, {
    String? replaces,
  }) async {
    await ensureInitialized();
    await requireLedgerProfile();
    AccessControlService.verifyPermission(
      currentRole,
      UserAction.editCompanySettings,
    );
    if (journal.companyId != currentCompanyId ||
        !journal.journalNumber.startsWith('JNL-OPENING')) {
      throw StateError('Opening balance workspace changed.');
    }
    final result = await postingEngine.postJournalEntry(
      journal: journal,
      userId: currentUserId,
      opening: true,
      replacesOpening: replaces,
    );
    updateStreamController.add(null);
    triggerBackgroundSync();
    return result;
  }

  Future<List<JournalModel>> getOpeningHistory() async {
    final company = await (db.select(
      db.companies,
    )..where((row) => row.id.equals(currentCompanyId))).getSingleOrNull();
    final workspace = company?.profileId ?? currentCompanyId;
    final journals = (await getJournals()).where(
      (journal) => journal.journalNumber.startsWith('JNL-OPENING'),
    );
    return [
      for (final journal in journals)
        if (LedgerSyncSerializer.isUuid(workspace) &&
            await hasLedgerJournalReversal(
              db,
              workspace,
              LedgerSyncSerializer.entityId(workspace, 'journal', journal.id),
            ))
          journal.copyWith(status: 'voided')
        else
          journal,
    ];
  }

  Future<JournalModel> postOpeningBalances({
    String? customId,
    DateTime? date,
    int cashInCents = 0,
    int bankInCents = 0,
    int inventoryInCents = 0,
    Map<String, int> receivablesByParty = const {},
    Map<String, int> payablesByParty = const {},
    int? explicitCapitalInCents,
  }) async {
    await ensureInitialized();
    final result = await postingEngine.postOpeningBalances(
      companyId: currentCompanyId,
      userId: currentUserId,
      customId: customId,
      date: date,
      cashInCents: cashInCents,
      bankInCents: bankInCents,
      inventoryInCents: inventoryInCents,
      receivablesByParty: receivablesByParty,
      payablesByParty: payablesByParty,
      explicitCapitalInCents: explicitCapitalInCents,
    );
    updateStreamController.add(null);
    triggerBackgroundSync();
    return result;
  }
}
