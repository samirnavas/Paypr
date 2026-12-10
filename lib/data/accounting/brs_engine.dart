import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/currency_formatter.dart';
import '../local/audit_service.dart';
import '../local/database.dart';
import '../models/account_model.dart';
import '../models/audit_log_model.dart';
import '../models/bank_reconciliation_model.dart';
import '../models/journal_model.dart';
import '../models/rbac_model.dart';
import '../security/access_control_service.dart';
import 'accounting_period_service.dart';
import 'voucher_posting_engine.dart';

class ParsedBankStatementRow {
  final DateTime transactionDate;
  final String description;
  final String? referenceNumber;
  final int debitInCents;
  final int creditInCents;
  final int? balanceInCents;

  const ParsedBankStatementRow({
    required this.transactionDate,
    required this.description,
    this.referenceNumber,
    required this.debitInCents,
    required this.creditInCents,
    this.balanceInCents,
  });
}

class BrsEngine {
  final AppDatabase _db;
  final AuditService _auditService;
  final VoucherPostingEngine _postingEngine;
  final AccountingPeriodService _periodService;
  final Uuid _uuid = const Uuid();

  BrsEngine(
    this._db, {
    AuditService? auditService,
    VoucherPostingEngine? postingEngine,
    AccountingPeriodService? periodService,
  })  : _auditService = auditService ?? AuditService(_db),
        _postingEngine =
            postingEngine ?? VoucherPostingEngine(_db, auditService ?? AuditService(_db)),
        _periodService =
            periodService ?? AccountingPeriodService(_db, auditService ?? AuditService(_db));

  /// Parses a CSV bank statement with flexible column headers.
  List<ParsedBankStatementRow> parseStatementCsv(String csvContent) {
    final clean = csvContent.replaceFirst('\uFEFF', '').trim();
    if (clean.isEmpty) {
      throw const FormatException('Bank statement CSV is empty.');
    }

    final lines = clean
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.length < 2) {
      throw const FormatException(
        'Bank statement CSV must include a header row and at least one transaction.',
      );
    }

    final headers = _splitCsvRow(lines.first)
        .map((h) => h.trim().toLowerCase())
        .toList();

    int findCol(List<String> candidates) {
      for (final c in candidates) {
        for (int i = 0; i < headers.length; i++) {
          if (headers[i] == c) return i;
        }
      }
      for (final c in candidates) {
        final pattern = RegExp(r'(?:^|[^a-z])' + RegExp.escape(c) + r'(?:$|[^a-z])');
        for (int i = 0; i < headers.length; i++) {
          if (pattern.hasMatch(headers[i])) return i;
        }
      }
      return -1;
    }

    final dateIdx = findCol(['date', 'txn date', 'transaction date', 'value date']);
    final descIdx = findCol(['description', 'narration', 'particulars', 'details', 'memo']);
    final refIdx = findCol(['reference', 'ref', 'cheque', 'utr', 'chq']);
    final debitIdx = findCol(['debit', 'withdrawal', 'dr', 'paid out']);
    final creditIdx = findCol(['credit', 'deposit', 'cr', 'paid in']);
    final amountIdx = findCol(['amount']);
    final balanceIdx = findCol(['balance', 'closing balance']);

    if (dateIdx == -1 || descIdx == -1) {
      throw const FormatException(
        'CSV header must contain Date and Description/Narration columns.',
      );
    }
    if (debitIdx == -1 && creditIdx == -1 && amountIdx == -1) {
      throw const FormatException(
        'CSV header must contain Debit/Credit columns or an Amount column.',
      );
    }

    final parsed = <ParsedBankStatementRow>[];
    for (int r = 1; r < lines.length; r++) {
      final cols = _splitCsvRow(lines[r]);
      if (cols.length <= dateIdx || cols.length <= descIdx) continue;

      final date = _parseFlexibleDate(cols[dateIdx].trim());
      if (date == null) continue;

      final desc = cols[descIdx].trim();
      final ref = (refIdx != -1 && refIdx < cols.length && cols[refIdx].trim().isNotEmpty)
          ? cols[refIdx].trim()
          : null;

      int debit = 0;
      int credit = 0;
      if (debitIdx != -1 || creditIdx != -1) {
        if (debitIdx != -1 && debitIdx < cols.length) {
          debit = CurrencyFormatter.parseToCents(cols[debitIdx]).abs();
        }
        if (creditIdx != -1 && creditIdx < cols.length) {
          credit = CurrencyFormatter.parseToCents(cols[creditIdx]).abs();
        }
      } else if (amountIdx != -1 && amountIdx < cols.length) {
        final raw = cols[amountIdx].trim();
        final cents = CurrencyFormatter.parseToCents(raw);
        if (raw.startsWith('-') || cents < 0) {
          debit = cents.abs();
        } else {
          credit = cents.abs();
        }
      }

      if (debit == 0 && credit == 0) continue;

      final balance = (balanceIdx != -1 &&
              balanceIdx < cols.length &&
              cols[balanceIdx].trim().isNotEmpty)
          ? CurrencyFormatter.parseToCents(cols[balanceIdx])
          : null;

      parsed.add(
        ParsedBankStatementRow(
          transactionDate: date,
          description: desc.isEmpty ? 'Bank transaction' : desc,
          referenceNumber: ref,
          debitInCents: debit,
          creditInCents: credit,
          balanceInCents: balance,
        ),
      );
    }

    if (parsed.isEmpty) {
      throw const FormatException('No valid bank statement rows could be parsed.');
    }
    return parsed;
  }

  Future<BankStatement> importStatement({
    required String companyId,
    required String bankAccountId,
    required String statementName,
    required DateTime startDate,
    required DateTime endDate,
    required int openingBalanceInCents,
    required int closingBalanceInCents,
    required List<ParsedBankStatementRow> rows,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);
    if (rows.isEmpty) {
      throw ArgumentError('Cannot import an empty bank statement.');
    }

    final statementId = _uuid.v4();
    final now = DateTime.now();

    await _db.transaction(() async {
      await _db.into(_db.bankStatements).insert(
            BankStatementsCompanion.insert(
              id: statementId,
              companyId: companyId,
              bankAccountId: bankAccountId,
              statementName: statementName.trim().isEmpty
                  ? 'Bank Statement ${startDate.toIso8601String().split('T').first}'
                  : statementName.trim(),
              startDate: startDate,
              endDate: endDate,
              openingBalanceInCents: Value(openingBalanceInCents),
              closingBalanceInCents: Value(closingBalanceInCents),
              status: const Value('inProgress'),
              createdBy: Value(actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(now),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      for (final row in rows) {
        await _db.into(_db.bankStatementLines).insert(
              BankStatementLinesCompanion.insert(
                id: _uuid.v4(),
                companyId: companyId,
                statementId: statementId,
                transactionDate: row.transactionDate,
                description: row.description,
                referenceNumber: Value(row.referenceNumber),
                debitInCents: Value(row.debitInCents),
                creditInCents: Value(row.creditInCents),
                balanceInCents: Value(row.balanceInCents),
                matchStatus: const Value('unmatched'),
                createdBy: Value(actorUserId),
                modifiedBy: Value(actorUserId),
                createdAt: Value(now),
                updatedAt: Value(now),
                syncStatus: const Value(SyncRecordStatus.pending),
              ),
            );
      }

      await _auditService.recordLog(
        companyId: companyId,
        userId: actorUserId,
        entityType: 'bank_statement',
        entityId: statementId,
        action: AuditAction.insert,
        newState: {
          'bankAccountId': bankAccountId,
          'statementName': statementName,
          'lineCount': rows.length,
          'closingBalanceInCents': closingBalanceInCents,
        },
      );
    });

    return BankStatement(
      id: statementId,
      companyId: companyId,
      bankAccountId: bankAccountId,
      statementName: statementName,
      startDate: startDate,
      endDate: endDate,
      openingBalanceInCents: openingBalanceInCents,
      closingBalanceInCents: closingBalanceInCents,
      status: BankStatementStatus.inProgress,
      createdBy: actorUserId,
      modifiedBy: actorUserId,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<List<BankStatement>> listStatements(
    String companyId, {
    String? bankAccountId,
  }) async {
    final query = _db.select(_db.bankStatements)
      ..where((t) => t.companyId.equals(companyId) & t.isDeleted.equals(false));
    if (bankAccountId != null) {
      query.where((t) => t.bankAccountId.equals(bankAccountId));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.endDate)]);
    final rows = await query.get();
    return rows.map(_statementFromRow).toList();
  }

  Future<List<BankStatementLine>> listStatementLines(String statementId) async {
    final rows = await (_db.select(_db.bankStatementLines)
          ..where((t) =>
              t.statementId.equals(statementId) & t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.transactionDate)]))
        .get();
    return rows.map(_lineFromRow).toList();
  }

  Future<List<BookBankEntry>> listBookEntries({
    required String companyId,
    required String bankAccountId,
    String? statementId,
  }) async {
    final lines = await (_db.select(_db.journalLines)
          ..where((t) =>
              t.companyId.equals(companyId) &
              t.accountId.equals(bankAccountId) &
              t.isDeleted.equals(false)))
        .get();

    final journals = await (_db.select(_db.journals)
          ..where((t) =>
              t.companyId.equals(companyId) &
              t.status.equals('posted') &
              t.isDeleted.equals(false)))
        .get();
    final journalById = {for (final j in journals) j.id: j};

    final matchedLineIds = <String>{};
    if (statementId != null) {
      final stmtLines = await (_db.select(_db.bankStatementLines)
            ..where((t) =>
                t.companyId.equals(companyId) &
                t.isDeleted.equals(false) &
                t.matchedJournalLineId.isNotNull()))
          .get();
      for (final sl in stmtLines) {
        if (sl.matchedJournalLineId != null) {
          matchedLineIds.add(sl.matchedJournalLineId!);
        }
      }
    }

    final result = <BookBankEntry>[];
    for (final l in lines) {
      final j = journalById[l.journalId];
      if (j == null) continue;
      result.add(
        BookBankEntry(
          journalLineId: l.id,
          journalId: j.id,
          voucherId: j.voucherId,
          journalNumber: j.journalNumber,
          date: j.date,
          narration: l.narration ?? j.narration ?? j.journalNumber,
          debitInCents: l.debitInCents,
          creditInCents: l.creditInCents,
          isMatched: matchedLineIds.contains(l.id),
        ),
      );
    }
    result.sort((a, b) => a.date.compareTo(b.date));
    return result;
  }

  /// Automatically matches unmatched statement lines against unmatched book entries.
  Future<int> autoMatch({
    required String statementId,
    required Role actorRole,
    required String actorUserId,
    int dateToleranceDays = 5,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);

    final stmt = await (_db.select(_db.bankStatements)
          ..where((t) => t.id.equals(statementId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (stmt == null) throw StateError('Bank statement not found.');
    if (stmt.status == 'reconciled') {
      throw StateError('Statement is already reconciled.');
    }

    final stmtLines = await listStatementLines(statementId);
    final bookEntries = await listBookEntries(
      companyId: stmt.companyId,
      bankAccountId: stmt.bankAccountId,
      statementId: statementId,
    );

    final availableBook =
        bookEntries.where((b) => !b.isMatched).toList();
    int matchCount = 0;
    final now = DateTime.now();

    await _db.transaction(() async {
      for (final sLine in stmtLines) {
        if (sLine.matchStatus != BankLineMatchStatus.unmatched) continue;

        BookBankEntry? best;
        int bestScore = -1;

        for (final book in availableBook) {
          // Bank statement deposit (credit) == Book debit; withdrawal (debit) == Book credit.
          if (book.netAmountInCents != sLine.netAmountInCents) continue;

          final dayDiff =
              book.date.difference(sLine.transactionDate).inDays.abs();
          if (dayDiff > dateToleranceDays) continue;

          int score = (dateToleranceDays - dayDiff) * 10;
          if (sLine.referenceNumber != null &&
              sLine.referenceNumber!.isNotEmpty &&
              book.narration
                  .toLowerCase()
                  .contains(sLine.referenceNumber!.toLowerCase())) {
            score += 100;
          }
          if (score > bestScore) {
            bestScore = score;
            best = book;
          }
        }

        if (best != null) {
          availableBook.removeWhere((b) => b.journalLineId == best!.journalLineId);
          await (_db.update(_db.bankStatementLines)
                ..where((t) => t.id.equals(sLine.id)))
              .write(
            BankStatementLinesCompanion(
              matchStatus: const Value('matched'),
              matchedJournalId: Value(best.journalId),
              matchedJournalLineId: Value(best.journalLineId),
              matchedVoucherId: Value(best.voucherId),
              modifiedBy: Value(actorUserId),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
          matchCount++;
        }
      }
    });

    return matchCount;
  }

  Future<void> manualMatch({
    required String lineId,
    required String journalLineId,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);

    final sLine = await (_db.select(_db.bankStatementLines)
          ..where((t) => t.id.equals(lineId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (sLine == null) throw StateError('Statement line not found.');

    final jLine = await (_db.select(_db.journalLines)
          ..where((t) =>
              t.id.equals(journalLineId) &
              t.companyId.equals(sLine.companyId) &
              t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (jLine == null) throw StateError('Book journal line not found.');

    final journal = await (_db.select(_db.journals)
          ..where((t) => t.id.equals(jLine.journalId)))
        .getSingleOrNull();

    final bookNet = jLine.debitInCents - jLine.creditInCents;
    final bankNet = sLine.creditInCents - sLine.debitInCents;
    if (bookNet != bankNet) {
      throw StateError(
        'Selected book entry amount ($bookNet) does not match bank statement line amount ($bankNet).',
      );
    }

    await (_db.update(_db.bankStatementLines)..where((t) => t.id.equals(lineId)))
        .write(
      BankStatementLinesCompanion(
        matchStatus: const Value('matched'),
        matchedJournalId: Value(jLine.journalId),
        matchedJournalLineId: Value(jLine.id),
        matchedVoucherId: Value(journal?.voucherId),
        modifiedBy: Value(actorUserId),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );
  }

  Future<void> unmatchLine({
    required String lineId,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);
    final sLine = await (_db.select(_db.bankStatementLines)
          ..where((t) => t.id.equals(lineId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (sLine == null) return;
    if (sLine.matchStatus == 'reconciled') {
      throw StateError('Reconciled lines cannot be unmatched.');
    }

    await (_db.update(_db.bankStatementLines)..where((t) => t.id.equals(lineId)))
        .write(
      BankStatementLinesCompanion(
        matchStatus: const Value('unmatched'),
        matchedJournalId: const Value(null),
        matchedJournalLineId: const Value(null),
        matchedVoucherId: const Value(null),
        modifiedBy: Value(actorUserId),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );
  }

  /// Creates a balanced adjustment journal (e.g., Bank Charges, Interest) and links it to the statement line.
  Future<JournalModel> createAdjustmentJournal({
    required String lineId,
    required String counterAccountId,
    String? narration,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);

    final sLine = await (_db.select(_db.bankStatementLines)
          ..where((t) => t.id.equals(lineId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (sLine == null) throw StateError('Statement line not found.');

    final stmt = await (_db.select(_db.bankStatements)
          ..where((t) => t.id.equals(sLine.statementId)))
        .getSingleOrNull();
    if (stmt == null) throw StateError('Bank statement not found.');

    await _periodService.assertDateEditable(sLine.companyId, sLine.transactionDate);

    final isDeposit = sLine.creditInCents > 0;
    final amount = isDeposit ? sLine.creditInCents : sLine.debitInCents;
    if (amount <= 0) {
      throw StateError('Cannot create adjustment journal for zero amount.');
    }

    final journalId = _uuid.v4();
    final bankLineId = _uuid.v4();
    final counterLineId = _uuid.v4();
    final now = DateTime.now();
    final effectiveNarration =
        (narration != null && narration.trim().isNotEmpty)
            ? narration.trim()
            : 'BRS Adjustment: ${sLine.description}';

    final journal = JournalModel(
      id: journalId,
      companyId: sLine.companyId,
      journalNumber: 'BRS-${now.millisecondsSinceEpoch.toString().substring(7)}',
      date: sLine.transactionDate,
      narration: effectiveNarration,
      totalAmountInCents: amount,
      createdAt: now,
      updatedAt: now,
      lines: [
        JournalLineModel(
          id: bankLineId,
          companyId: sLine.companyId,
          journalId: journalId,
          accountId: stmt.bankAccountId,
          debitInCents: isDeposit ? amount : 0,
          creditInCents: isDeposit ? 0 : amount,
          narration: effectiveNarration,
          createdAt: now,
          updatedAt: now,
        ),
        JournalLineModel(
          id: counterLineId,
          companyId: sLine.companyId,
          journalId: journalId,
          accountId: counterAccountId,
          debitInCents: isDeposit ? 0 : amount,
          creditInCents: isDeposit ? amount : 0,
          narration: effectiveNarration,
          createdAt: now,
          updatedAt: now,
        ),
      ],
    );

    await _postingEngine.postJournalEntry(journal: journal, userId: actorUserId);

    await (_db.update(_db.bankStatementLines)..where((t) => t.id.equals(lineId)))
        .write(
      BankStatementLinesCompanion(
        matchStatus: const Value('adjusted'),
        matchedJournalId: Value(journalId),
        matchedJournalLineId: Value(bankLineId),
        adjustmentJournalId: Value(journalId),
        modifiedBy: Value(actorUserId),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );

    return journal;
  }

  Future<BankReconciliationSummary> computeSummary(String statementId) async {
    final stmt = await (_db.select(_db.bankStatements)
          ..where((t) => t.id.equals(statementId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (stmt == null) throw StateError('Bank statement not found.');

    final bankAcc = await (_db.select(_db.accounts)
          ..where((t) =>
              t.id.equals(stmt.bankAccountId) &
              t.companyId.equals(stmt.companyId)))
        .getSingleOrNull();
    final bookBalance = bankAcc?.currentBalanceInCents ?? 0;

    final lines = await listStatementLines(statementId);
    final bookEntries = await listBookEntries(
      companyId: stmt.companyId,
      bankAccountId: stmt.bankAccountId,
      statementId: statementId,
    );

    int matchedCount = 0;
    int unmatchedCount = 0;
    int adjustedCount = 0;
    int unmatchedBankCredits = 0;
    int unmatchedBankDebits = 0;

    for (final l in lines) {
      switch (l.matchStatus) {
        case BankLineMatchStatus.matched:
        case BankLineMatchStatus.reconciled:
          matchedCount++;
          break;
        case BankLineMatchStatus.adjusted:
          adjustedCount++;
          break;
        case BankLineMatchStatus.unmatched:
          unmatchedCount++;
          unmatchedBankCredits += l.creditInCents;
          unmatchedBankDebits += l.debitInCents;
          break;
      }
    }

    int unmatchedBookDeposits = 0;
    int unmatchedBookWithdrawals = 0;
    for (final b in bookEntries) {
      if (!b.isMatched && !b.date.isAfter(stmt.endDate)) {
        unmatchedBookDeposits += b.debitInCents;
        unmatchedBookWithdrawals += b.creditInCents;
      }
    }

    // Reconciled Bank Balance = Book Balance + Unpresented Cheques - Deposits in Transit
    //                         + Unmatched Bank Credits - Unmatched Bank Debits
    final reconciled = bookBalance +
        unmatchedBookWithdrawals -
        unmatchedBookDeposits +
        unmatchedBankCredits -
        unmatchedBankDebits;
    final difference = stmt.closingBalanceInCents - reconciled;

    return BankReconciliationSummary(
      statementId: statementId,
      bookBalanceInCents: bookBalance,
      statementClosingBalanceInCents: stmt.closingBalanceInCents,
      matchedStatementCount: matchedCount,
      unmatchedStatementCount: unmatchedCount,
      adjustedStatementCount: adjustedCount,
      unmatchedBookDepositsInCents: unmatchedBookDeposits,
      unmatchedBookWithdrawalsInCents: unmatchedBookWithdrawals,
      unmatchedBankCreditsInCents: unmatchedBankCredits,
      unmatchedBankDebitsInCents: unmatchedBankDebits,
      reconciledBalanceInCents: reconciled,
      differenceInCents: difference,
    );
  }

  Future<void> finalizeReconciliation({
    required String statementId,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.updateEntry);

    final summary = await computeSummary(statementId);
    if (!summary.isBalanced) {
      throw StateError(
        'Cannot finalize reconciliation: ${summary.unmatchedStatementCount} unmatched statement lines and difference of ${summary.differenceInCents} cents.',
      );
    }

    final stmt = await (_db.select(_db.bankStatements)
          ..where((t) => t.id.equals(statementId)))
        .getSingle();
    final now = DateTime.now();

    await _db.transaction(() async {
      await (_db.update(_db.bankStatementLines)
            ..where((t) => t.statementId.equals(statementId)))
          .write(
        BankStatementLinesCompanion(
          matchStatus: const Value('reconciled'),
          modifiedBy: Value(actorUserId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await (_db.update(_db.bankStatements)
            ..where((t) => t.id.equals(statementId)))
          .write(
        BankStatementsCompanion(
          status: const Value('reconciled'),
          reconciledBy: Value(actorUserId),
          reconciledAt: Value(now),
          modifiedBy: Value(actorUserId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await _auditService.recordLog(
        companyId: stmt.companyId,
        userId: actorUserId,
        entityType: 'bank_statement',
        entityId: statementId,
        action: AuditAction.update,
        newState: {
          'status': 'reconciled',
          'reconciledBy': actorUserId,
          'closingBalanceInCents': stmt.closingBalanceInCents,
        },
      );
    });
  }

  Future<List<AccountModel>> listBankAccounts(String companyId) async {
    final rows = await (_db.select(_db.accounts)
          ..where((t) =>
              t.companyId.equals(companyId) &
              t.type.equals('asset') &
              t.isDeleted.equals(false)))
        .get();
    return rows
        .where((a) =>
            a.id.endsWith('_${DefaultAccounts.bankId}') ||
            a.kind == 'wallet' ||
            a.name.toLowerCase().contains('bank'))
        .map((r) => AccountModel(
              id: r.id,
              companyId: r.companyId,
              code: r.code,
              name: r.name,
              type: AccountType.asset,
              kind: r.kind,
              isSystem: r.isSystem,
              isActive: r.isActive,
              currentBalanceInCents: r.currentBalanceInCents,
              createdAt: r.createdAt,
              updatedAt: r.updatedAt,
            ))
        .toList();
  }

  List<String> _splitCsvRow(String line) {
    final cols = <String>[];
    final buf = StringBuffer();
    bool inQuotes = false;
    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        cols.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    cols.add(buf.toString());
    return cols;
  }

  DateTime? _parseFlexibleDate(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final iso = DateTime.tryParse(clean);
    if (iso != null) return iso;

    final slashOrDash = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})$').firstMatch(clean);
    if (slashOrDash != null) {
      final d = int.parse(slashOrDash.group(1)!);
      final m = int.parse(slashOrDash.group(2)!);
      var y = int.parse(slashOrDash.group(3)!);
      if (y < 100) y += 2000;
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, m, d);
      }
    }
    return null;
  }

  BankStatement _statementFromRow(BankStatementTableData r) => BankStatement(
        id: r.id,
        companyId: r.companyId,
        bankAccountId: r.bankAccountId,
        statementName: r.statementName,
        startDate: r.startDate,
        endDate: r.endDate,
        openingBalanceInCents: r.openingBalanceInCents,
        closingBalanceInCents: r.closingBalanceInCents,
        status: BankStatementStatus.fromName(r.status),
        reconciledBy: r.reconciledBy,
        reconciledAt: r.reconciledAt,
        createdBy: r.createdBy,
        modifiedBy: r.modifiedBy,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
        isDeleted: r.isDeleted,
      );

  BankStatementLine _lineFromRow(BankStatementLineTableData r) =>
      BankStatementLine(
        id: r.id,
        companyId: r.companyId,
        statementId: r.statementId,
        transactionDate: r.transactionDate,
        description: r.description,
        referenceNumber: r.referenceNumber,
        debitInCents: r.debitInCents,
        creditInCents: r.creditInCents,
        balanceInCents: r.balanceInCents,
        matchStatus: BankLineMatchStatus.fromName(r.matchStatus),
        matchedJournalId: r.matchedJournalId,
        matchedJournalLineId: r.matchedJournalLineId,
        matchedVoucherId: r.matchedVoucherId,
        adjustmentJournalId: r.adjustmentJournalId,
        notes: r.notes,
        createdBy: r.createdBy,
        modifiedBy: r.modifiedBy,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
        isDeleted: r.isDeleted,
      );
}
