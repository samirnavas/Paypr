import '../local/ledger_entry_balance.dart';
import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import '../../core/network/sync_codec.dart';
import '../../domain/exceptions/ledger_exceptions.dart';
import '../local/audit_service.dart';
import '../local/database.dart';
import '../local/outbox_helper.dart';
import '../local/ledger_command_writer.dart';
import '../../core/network/ledger_sync_serializer.dart';
import '../../core/network/drift_ledger_projection.dart'
    show hasLedgerJournalReversal;
import '../models/account_model.dart';
import '../models/accounting_period_model.dart';
import '../models/audit_log_model.dart';
import '../models/company_model.dart';
import '../models/journal_model.dart';
import '../models/stock_ledger_model.dart';
import '../models/transaction_model.dart';
import '../models/voucher_model.dart';

class VoucherPostingEngine {
  final AppDatabase _db;
  final AuditService _auditService;

  VoucherPostingEngine(this._db, this._auditService);

  Future<void> _assertPeriodOpen(String companyId, DateTime date) async {
    final normalized = DateTime(date.year, date.month, date.day);
    final company = await (_db.select(
      _db.companies,
    )..where((t) => t.id.equals(companyId))).getSingleOrNull();
    if (company?.booksLockedBefore != null) {
      final lock = DateTime(
        company!.booksLockedBefore!.year,
        company.booksLockedBefore!.month,
        company.booksLockedBefore!.day,
      );
      if (!normalized.isAfter(lock)) {
        throw ClosedPeriodException(
          'Books are locked on or before ${lock.toIso8601String().split('T').first}.',
          transactionDate: date,
        );
      }
    }

    final periods =
        await (_db.select(_db.accountingPeriods)..where(
              (t) => t.companyId.equals(companyId) & t.isDeleted.equals(false),
            ))
            .get();
    for (final row in periods) {
      final start = DateTime(
        row.startDate.year,
        row.startDate.month,
        row.startDate.day,
      );
      final end = DateTime(
        row.endDate.year,
        row.endDate.month,
        row.endDate.day,
      );
      if (!normalized.isBefore(start) && !normalized.isAfter(end)) {
        final status = AccountingPeriodStatus.fromName(row.status);
        if (status.blocksPosting) {
          throw ClosedPeriodException(
            'Accounting period "${row.name}" is ${status.name} and cannot be modified.',
            transactionDate: date,
            periodName: row.name,
          );
        }
      }
    }
  }

  /// Seeds the initial Chart of Accounts for [company].
  /// Branches on [company.mode] to seed either standard double-entry ledger accounts
  /// or lightweight expense tracker wallets and categories.
  Future<void> seedAccountsFor(
    Company company, {
    Map<String, int>? initialWalletBalancesInCents,
  }) async {
    // Ensure canonical profile and company rows exist to guarantee foreign key referential integrity
    final existingComp = await (_db.select(
      _db.companies,
    )..where((c) => c.id.equals(company.id))).getSingleOrNull();
    final profileId = company.mode == CompanyMode.ledger
        ? existingComp?.profileId ?? company.id
        : company.id;
    final existingProf = await (_db.select(
      _db.profiles,
    )..where((p) => p.id.equals(profileId))).getSingleOrNull();
    if (existingProf == null) {
      await _db
          .into(_db.profiles)
          .insertOnConflictUpdate(
            ProfilesCompanion.insert(
              id: profileId,
              name: company.name,
              profileType: Value(
                company.mode == CompanyMode.ledger ? 'ledger' : 'expense',
              ),
              currencyCode: Value(company.currencyCode),
              createdAt: Value(company.createdAt),
              updatedAt: Value(company.updatedAt),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
    }

    if (existingComp == null) {
      await _db
          .into(_db.companies)
          .insertOnConflictUpdate(
            CompaniesCompanion.insert(
              id: company.id,
              profileId: Value(company.id),
              name: company.name,
              legalName: company.legalName,
              mode: Value(company.mode.canonicalValue),
              currencyCode: Value(company.currencyCode),
              createdAt: Value(company.createdAt),
              updatedAt: Value(company.updatedAt),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
    }

    final existingCount =
        await (_db.select(_db.accounts)..where(
              (t) => t.companyId.equals(company.id) & t.isDeleted.equals(false),
            ))
            .get();

    if (existingCount.isNotEmpty) return;

    final List<AccountModel> accountsToSeed;
    switch (company.mode) {
      case CompanyMode.expenseTracker:
        accountsToSeed = ExpenseTrackerDefaults.getDefaultAccounts(
          company.id,
          initialWalletBalancesInCents: initialWalletBalancesInCents,
        );
        break;
      case CompanyMode.ledger:
        accountsToSeed = DefaultAccounts.getEssentialAccounts(company.id);
        break;
    }

    for (final acc in accountsToSeed) {
      await _db
          .into(_db.accounts)
          .insertOnConflictUpdate(
            AccountsCompanion.insert(
              id: acc.id,
              companyId: Value(company.id),
              code: acc.code,
              name: acc.name,
              type: acc.type.name,
              kind: Value(acc.kind),
              parentAccountId: Value(acc.parentAccountId),
              isSystem: Value(acc.isSystem),
              isActive: Value(acc.isActive),
              description: Value(acc.description),
              currentBalanceInCents: Value(acc.currentBalanceInCents),
              createdAt: Value(acc.createdAt),
              updatedAt: Value(acc.updatedAt),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      if (company.mode == CompanyMode.expenseTracker) {
        if (acc.kind == 'wallet' || acc.type == AccountType.asset) {
          await _db
              .into(_db.expenseWallets)
              .insertOnConflictUpdate(
                ExpenseWalletsCompanion.insert(
                  id: acc.id,
                  profileId: company.id,
                  name: acc.name,
                  walletType: Value(acc.id.contains('bank') ? 'bank' : 'cash'),
                  currencyCode: Value(company.currencyCode),
                  startingBalanceInCents: Value(acc.currentBalanceInCents),
                  currentBalanceInCents: Value(acc.currentBalanceInCents),
                  createdAt: Value(acc.createdAt),
                  updatedAt: Value(acc.updatedAt),
                  syncStatus: const Value(SyncRecordStatus.synced),
                ),
              );
        } else if (acc.type == AccountType.expense ||
            acc.type == AccountType.income) {
          await _db
              .into(_db.expenseCategories)
              .insertOnConflictUpdate(
                ExpenseCategoriesCompanion.insert(
                  id: acc.id,
                  profileId: company.id,
                  name: acc.name,
                  categoryType: Value(
                    acc.type == AccountType.income ? 'income' : 'expense',
                  ),
                  parentCategoryId: Value(acc.parentAccountId),
                  isSystem: Value(acc.isSystem),
                  createdAt: Value(acc.createdAt),
                  updatedAt: Value(acc.updatedAt),
                  syncStatus: const Value(SyncRecordStatus.synced),
                ),
              );
        }
      }
    }

    // If expense tracker wallets have initial balances, post a balanced opening journal entry
    if (company.mode == CompanyMode.expenseTracker &&
        initialWalletBalancesInCents != null) {
      final cashId = '${company.id}_${ExpenseTrackerDefaults.walletCashId}';
      final bankId = '${company.id}_${ExpenseTrackerDefaults.walletBankId}';
      final equityId =
          '${company.id}_${ExpenseTrackerDefaults.openingBalanceEquityId}';

      final cashBal =
          initialWalletBalancesInCents[ExpenseTrackerDefaults.walletCashId] ??
          initialWalletBalancesInCents[cashId] ??
          initialWalletBalancesInCents['cash'] ??
          0;
      final bankBal =
          initialWalletBalancesInCents[ExpenseTrackerDefaults.walletBankId] ??
          initialWalletBalancesInCents[bankId] ??
          initialWalletBalancesInCents['bank'] ??
          0;

      final totalEquity = cashBal + bankBal;
      if (totalEquity > 0) {
        final journalId = 'jnl_opening_${company.id}';
        final journalNumber = 'JNL-OPENING-${company.id}';
        final now = DateTime.now();
        final List<JournalLinesCompanion> lines = [];

        if (cashBal > 0) {
          lines.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_cash',
              companyId: Value(company.id),
              journalId: journalId,
              accountId: cashId,
              debitInCents: Value(cashBal),
              creditInCents: const Value(0),
              narration: const Value('Opening Wallet Balance - Cash'),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
        }

        if (bankBal > 0) {
          lines.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_bank',
              companyId: Value(company.id),
              journalId: journalId,
              accountId: bankId,
              debitInCents: Value(bankBal),
              creditInCents: const Value(0),
              narration: const Value('Opening Wallet Balance - Bank'),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
        }

        lines.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_equity',
            companyId: Value(company.id),
            journalId: journalId,
            accountId: equityId,
            debitInCents: const Value(0),
            creditInCents: Value(totalEquity),
            narration: const Value('Opening Balance Equity'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

        await _db
            .into(_db.journals)
            .insertOnConflictUpdate(
              JournalsCompanion.insert(
                id: journalId,
                companyId: Value(company.id),
                journalNumber: journalNumber,
                voucherId: const Value(null),
                date: now,
                narration: const Value('Opening Wallet Balances'),
                totalAmountInCents: Value(totalEquity),
                status: const Value('posted'),
                createdAt: Value(now),
                updatedAt: Value(now),
              ),
            );

        for (final line in lines) {
          await _db.into(_db.journalLines).insertOnConflictUpdate(line);
        }

        for (final line in lines) {
          await _recalculateAccountBalance(line.accountId.value, company.id);
        }
      }
    }
  }

  /// Seeds essential accounts and any optional system accounts required by a posting.
  /// Existing accounts and historical postings are retained.
  ///
  /// Idempotent if called multiple times: only missing accounts are inserted.
  Future<List<AccountModel>> seedMissingLedgerAccountsFor(
    String companyId, {
    Set<String> requiredOptionalAccounts = const {},
  }) async {
    final existingAccounts = await (_db.select(
      _db.accounts,
    )..where((t) => t.companyId.equals(companyId))).get();
    final existingIds = existingAccounts.map((a) => a.id).toSet();

    final standardAccounts = DefaultAccounts.getDefaultAccounts(companyId)
        .where(
          (account) =>
              !DefaultAccounts.isOptionalSystemAccount(companyId, account.id) ||
              requiredOptionalAccounts.contains(account.id),
        );
    final missingAccounts = standardAccounts
        .where((a) => !existingIds.contains(a.id))
        .toList();

    for (final acc in missingAccounts) {
      await _db
          .into(_db.accounts)
          .insertOnConflictUpdate(
            AccountsCompanion.insert(
              id: acc.id,
              companyId: Value(companyId),
              code: acc.code,
              name: acc.name,
              type: acc.type.name,
              kind: Value(acc.kind),
              parentAccountId: Value(acc.parentAccountId),
              isSystem: Value(acc.isSystem),
              isActive: Value(acc.isActive),
              description: Value(acc.description),
              currentBalanceInCents: const Value(0),
              createdAt: Value(acc.createdAt),
              updatedAt: Value(acc.updatedAt),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
    }

    return missingAccounts;
  }

  /// Verifies that accounts exist for [companyId].
  /// If accounts are missing (for legacy companies created before transactional seeding),
  /// seeds them when first used for backwards compatibility.
  Future<void> ensureCompanyAccounts(
    String companyId, {
    bool fillLedgerDefaults = false,
  }) async {
    if (fillLedgerDefaults) {
      await seedMissingLedgerAccountsFor(companyId);
      return;
    }
    final existingAccounts =
        await (_db.select(_db.accounts)..where(
              (t) => t.companyId.equals(companyId) & t.isDeleted.equals(false),
            ))
            .get();

    if (existingAccounts.isNotEmpty) return;

    // Backward-compatibility: companies created before transactional seeding get accounts when first used.
    final companyRow = await (_db.select(
      _db.companies,
    )..where((t) => t.id.equals(companyId))).getSingleOrNull();

    final company = companyRow != null
        ? Company(
            id: companyRow.id,
            name: companyRow.name,
            legalName: companyRow.legalName,
            gstin: companyRow.gstin,
            stateCode: companyRow.stateCode,
            dealerType: companyRow.dealerType,
            currencyCode: companyRow.currencyCode,
            address: companyRow.address,
            email: companyRow.email,
            phoneNumber: companyRow.phoneNumber,
            mode: CompanyMode.fromName(companyRow.mode),
            createdAt: companyRow.createdAt,
            updatedAt: companyRow.updatedAt,
          )
        : Company(
            id: companyId,
            name: 'Company $companyId',
            legalName: 'Company $companyId',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          );

    await seedAccountsFor(company);
  }

  /// Validates business and posting rules for a voucher.
  /// Throws [VoucherValidationException] if any rule is violated.
  Future<void> _validateVoucher(VoucherModel voucher) async {
    // 1. Amount must be greater than zero
    if (voucher.totalAmountInCents <= 0) {
      throw VoucherValidationException(
        'Transaction amount must be greater than zero. Received: ${voucher.totalAmountInCents}',
      );
    }

    if (voucher.partyId != null) {
      final party =
          await (_db.select(_db.parties)..where(
                (row) =>
                    row.id.equals(voucher.partyId!) &
                    row.companyId.equals(voucher.companyId) &
                    row.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (party == null) {
        throw const VoucherValidationException(
          'The selected entity does not exist in this company.',
        );
      }
    }

    // 2. Transfer / Contra source differs from destination
    if (voucher.type == VoucherType.transfer ||
        voucher.type == VoucherType.contra) {
      final source = voucher.walletAccountId;
      final dest = voucher.toWalletAccountId;
      if (source != null && dest != null && source == dest) {
        throw const VoucherValidationException(
          'Source and destination accounts must be different.',
        );
      }
    }

    // 3. Wallet and Category belong to the same company
    final companyId = voucher.companyId;

    if (voucher.walletAccountId != null) {
      final walletAcc =
          await (_db.select(_db.accounts)..where(
                (t) =>
                    t.id.equals(voucher.walletAccountId!) &
                    t.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (walletAcc == null || walletAcc.companyId != companyId) {
        throw VoucherValidationException(
          'Wallet account ${voucher.walletAccountId} does not belong to company $companyId or does not exist.',
        );
      }
    }

    if (voucher.toWalletAccountId != null) {
      final toWalletAcc =
          await (_db.select(_db.accounts)..where(
                (t) =>
                    t.id.equals(voucher.toWalletAccountId!) &
                    t.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (toWalletAcc == null || toWalletAcc.companyId != companyId) {
        throw VoucherValidationException(
          'Destination wallet account ${voucher.toWalletAccountId} does not belong to company $companyId or does not exist.',
        );
      }
    }

    if (voucher.categoryAccountId != null) {
      final categoryAcc =
          await (_db.select(_db.accounts)..where(
                (t) =>
                    t.id.equals(voucher.categoryAccountId!) &
                    t.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (categoryAcc == null || categoryAcc.companyId != companyId) {
        throw VoucherValidationException(
          'Category account ${voucher.categoryAccountId} does not belong to company $companyId or does not exist.',
        );
      }

      // Category type matches the voucher type
      final catType = AccountType.values.firstWhere(
        (e) => e.name.toLowerCase() == categoryAcc.type.toLowerCase(),
        orElse: () => AccountType.expense,
      );

      if (voucher.type == VoucherType.expense &&
          catType != AccountType.expense) {
        throw VoucherValidationException(
          'Category account ${categoryAcc.name} must be of type Expense for an expense voucher. Found: ${catType.name}',
        );
      }

      if (voucher.type == VoucherType.income && catType != AccountType.income) {
        throw VoucherValidationException(
          'Category account ${categoryAcc.name} must be of type Income for an income voucher. Found: ${catType.name}',
        );
      }
    }
  }

  /// Posts a voucher into the database, generating double-entry journal entries,
  /// party ledger records, and stock ledger movements atomically in a single transaction.
  Future<VoucherModel> postVoucher({
    required VoucherModel voucher,
    required String userId,
  }) async {
    return await _db.transaction(() async {
      final now = DateTime.now();
      final commands = await LedgerCommandWriter.forCompany(
        _db,
        voucher.companyId,
      );
      await _assertPeriodOpen(voucher.companyId, voucher.date);
      final existing = await (_db.select(
        _db.vouchers,
      )..where((row) => row.id.equals(voucher.id))).getSingleOrNull();
      if (existing != null) {
        if (existing.companyId != voucher.companyId ||
            existing.isDeleted ||
            existing.status == 'voided') {
          throw const VoucherValidationException('Voucher ID is unavailable');
        }
        final company = await (_db.select(
          _db.companies,
        )..where((row) => row.id.equals(voucher.companyId))).getSingleOrNull();
        if (company?.mode == 'ledger' &&
            existing.status == 'posted' &&
            VoucherType.values.any(
              (type) => type.name == existing.type && type.isFinancialPosting,
            )) {
          final previous = _voucherFromRow(existing).copyWith(
            items: (jsonDecode(existing.itemsJson ?? '[]') as List)
                .map(
                  (item) =>
                      VoucherItemModel.fromMap(item as Map<String, dynamic>),
                )
                .toList(),
          );
          Map<String, dynamic> comparable(VoucherModel model) => model.toMap()
            ..removeWhere(
              (key, _) => const {'createdAt', 'updatedAt'}.contains(key),
            )
            ..['date'] = model.date.millisecondsSinceEpoch ~/ 1000
            ..['dueDate'] = model.dueDate == null
                ? null
                : model.dueDate!.millisecondsSinceEpoch ~/ 1000;
          if (jsonEncode(comparable(previous)) !=
              jsonEncode(comparable(voucher))) {
            throw const VoucherValidationException(
              'Void the posted voucher and create a replacement to correct it',
            );
          }
          return previous;
        }
      }

      // Prevent duplicate active voucher numbers for the same company and voucher type
      final duplicateNumber =
          await (_db.select(_db.vouchers)..where(
                (row) =>
                    row.companyId.equals(voucher.companyId) &
                    row.type.equals(voucher.type.name) &
                    row.voucherNumber.equals(voucher.voucherNumber) &
                    row.isDeleted.equals(false) &
                    row.status.isNotIn(const ['voided', 'cancelled']) &
                    row.id.equals(voucher.id).not(),
              ))
              .getSingleOrNull();
      if (duplicateNumber != null) {
        throw VoucherValidationException(
          'Duplicate voucher number "${voucher.voucherNumber}" for ${voucher.type.name}.',
        );
      }

      // Ensure accounts exist for this company
      await ensureCompanyAccounts(
        voucher.companyId,
        fillLedgerDefaults: commands != null,
      );
      if (voucher.taxInCents > 0 &&
          (voucher.type == VoucherType.sales ||
              voucher.type == VoucherType.purchase)) {
        final taxAccount = voucher.type == VoucherType.sales
            ? DefaultAccounts.outputGstId
            : DefaultAccounts.inputGstId;
        await seedMissingLedgerAccountsFor(
          voucher.companyId,
          requiredOptionalAccounts: {"${voucher.companyId}_$taxAccount"},
        );
      }
      if (voucher.categoryAccountId != null &&
          DefaultAccounts.isOptionalSystemAccount(
            voucher.companyId,
            voucher.categoryAccountId!,
          )) {
        await seedMissingLedgerAccountsFor(
          voucher.companyId,
          requiredOptionalAccounts: {voucher.categoryAccountId!},
        );
      }
      if (voucher.partyId == null &&
          voucher.categoryAccountId == null &&
          (voucher.type == VoucherType.receipt ||
              voucher.type == VoucherType.income ||
              voucher.type == VoucherType.payment ||
              voucher.type == VoucherType.expense)) {
        final comp = await (_db.select(
          _db.companies,
        )..where((t) => t.id.equals(voucher.companyId))).getSingleOrNull();
        if (comp == null ||
            CompanyMode.tryParse(comp.mode) != CompanyMode.expenseTracker) {
          final fallbackId =
              (voucher.type == VoucherType.receipt ||
                  voucher.type == VoucherType.income)
              ? DefaultAccounts.otherIncomeId
              : DefaultAccounts.indirectExpensesId;
          await seedMissingLedgerAccountsFor(
            voucher.companyId,
            requiredOptionalAccounts: {'${voucher.companyId}_$fallbackId'},
          );
        }
      }

      // Validate voucher rules before writing
      await _validateVoucher(voucher);

      // 1. Insert or update the voucher record
      final itemsJsonString = jsonEncode(
        voucher.items.map((i) => i.toMap()).toList(),
      );
      await _db
          .into(_db.vouchers)
          .insertOnConflictUpdate(
            VouchersCompanion.insert(
              id: voucher.id,
              companyId: Value(voucher.companyId),
              voucherNumber: voucher.voucherNumber,
              type: voucher.type.name,
              date: voucher.date,
              dueDate: Value(voucher.dueDate),
              partyId: Value(voucher.partyId),
              partyName: Value(voucher.partyName),
              status: Value(voucher.status.name),
              paymentMode: Value(voucher.paymentMode.name),
              subtotalInCents: Value(voucher.subtotalInCents),
              taxInCents: Value(voucher.taxInCents),
              discountInCents: Value(voucher.discountInCents),
              totalAmountInCents: Value(voucher.totalAmountInCents),
              narration: Value(voucher.narration),
              referenceNumber: Value(voucher.referenceNumber),
              sourceVoucherId: Value(voucher.sourceVoucherId),
              receiptPhotoUrl: Value(voucher.receiptPhotoUrl),
              itemsJson: Value(itemsJsonString),
              categoryAccountId: Value(voucher.categoryAccountId),
              walletAccountId: Value(voucher.walletAccountId),
              toWalletAccountId: Value(voucher.toWalletAccountId),
              createdBy: Value(existing?.createdBy ?? userId),
              modifiedBy: Value(userId),
              createdAt: Value(voucher.createdAt),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      // 2. Double-Entry Posting for Financial Vouchers
      JournalModel? posting;
      if (voucher.type.isFinancialPosting &&
          voucher.status == VoucherStatus.posted) {
        // Post balanced Journal Header & Lines
        posting = await _postDoubleEntryJournal(
          voucher,
          useLegacyOutbox: commands == null,
        );

        // Maintain party subledger entry for party statement compatibility
        await _postPartyLedgerEntry(
          voucher,
          normalizedPosting: commands == null ? null : posting,
        );

        // Maintain inventory stock movements
        await _postInventoryStockMovements(voucher);

        // Apply payment/receipt invoice/bill allocations
        await _applyVoucherAllocations(voucher, now: now);
      }
      await commands?.voucher(voucher, existing, posting);

      // 3. If this voucher converted a source order or estimate, mark source as converted
      if (voucher.sourceVoucherId != null) {
        final sourceRow =
            await (_db.select(_db.vouchers)..where(
                  (t) =>
                      t.id.equals(voucher.sourceVoucherId!) &
                      t.companyId.equals(voucher.companyId),
                ))
                .getSingleOrNull();
        final isConvertibleSource =
            sourceRow != null &&
            (sourceRow.type == VoucherType.salesOrder.name ||
                sourceRow.type == VoucherType.purchaseOrder.name ||
                sourceRow.type == VoucherType.estimate.name) &&
            sourceRow.status != VoucherStatus.voided.name &&
            sourceRow.status != VoucherStatus.cancelled.name;
        if (isConvertibleSource) {
          await (_db.update(_db.vouchers)..where(
                (t) =>
                    t.id.equals(voucher.sourceVoucherId!) &
                    t.companyId.equals(voucher.companyId),
              ))
              .write(
                const VouchersCompanion(
                  status: Value('converted'),
                  syncStatus: Value(SyncRecordStatus.pending),
                ),
              );
        }
      }

      // 4. Audit Log
      await _auditService.recordLog(
        companyId: voucher.companyId,
        userId: userId,
        entityType: 'voucher',
        entityId: voucher.id,
        action: AuditAction.insert,
        newState: voucher.toMap(),
      );

      // 5. Sync Outbox
      if (commands == null) {
        await enqueueMutation(
          db: _db,
          table: 'vouchers',
          recordId: voucher.id,
          type: 'INSERT',
          fullRowMap: voucher.toMap(),
        );
      }

      return voucher;
    });
  }

  /// Posts a balanced Journal Header and Journal Lines for a Voucher.
  /// Enforces Total Debit == Total Credit.
  Future<JournalModel> _postDoubleEntryJournal(
    VoucherModel voucher, {
    required bool useLegacyOutbox,
  }) async {
    final companyId = voucher.companyId;
    final totalAmount = voucher.totalAmountInCents;
    if (totalAmount <= 0) {
      throw UnbalancedJournalException(
        totalDebit: 0,
        totalCredit: 0,
        message:
            'Cannot post a transaction with zero or negative total amount.',
      );
    }

    final journalId = 'jnl_${voucher.id}';
    final journalNumber = 'JNL-${voucher.voucherNumber}';
    final now = DateTime.now();

    final List<JournalLinesCompanion> linesToInsert = [];

    // Account ID helpers
    final arAccountId = '${companyId}_${DefaultAccounts.arId}';
    final apAccountId = '${companyId}_${DefaultAccounts.apId}';
    final salesAccountId = '${companyId}_${DefaultAccounts.salesId}';
    final purchasesAccountId =
        '${companyId}_${DefaultAccounts.purchasesCogsId}';
    final outputGstAccountId = '${companyId}_${DefaultAccounts.outputGstId}';
    final inputGstAccountId = '${companyId}_${DefaultAccounts.inputGstId}';
    final companyRow = await (_db.select(
      _db.companies,
    )..where((t) => t.id.equals(companyId))).getSingleOrNull();
    final isExpenseCompany =
        companyRow != null &&
        CompanyMode.tryParse(companyRow.mode) == CompanyMode.expenseTracker;

    final cashAccountId = isExpenseCompany
        ? '${companyId}_${ExpenseTrackerDefaults.walletCashId}'
        : '${companyId}_${DefaultAccounts.cashId}';
    final bankAccountId = isExpenseCompany
        ? '${companyId}_${ExpenseTrackerDefaults.walletBankId}'
        : '${companyId}_${DefaultAccounts.bankId}';
    final operatingExpenseAccountId = isExpenseCompany
        ? '${companyId}_${ExpenseTrackerDefaults.otherExpensesId}'
        : '${companyId}_${DefaultAccounts.indirectExpensesId}';
    final otherIncomeAccountId =
        '${companyId}_${DefaultAccounts.otherIncomeId}';

    final liquidAccountId =
        (voucher.paymentMode == PaymentMode.bank ||
            voucher.paymentMode == PaymentMode.upi)
        ? bankAccountId
        : cashAccountId;

    switch (voucher.type) {
      case VoucherType.sales:
        // SALE Posting Rule:
        // AR Dr (credit) or Cash/Bank Dr (liquid) = invoice total
        // Sales Cr = taxable amount
        // Output GST Cr = tax
        final taxAmount = voucher.taxInCents;
        final taxableAmount = !useLegacyOutbox
            ? totalAmount - taxAmount
            : voucher.subtotalInCents > 0
            ? voucher.subtotalInCents
            : (totalAmount - taxAmount);

        final salesDrAccountId = (voucher.paymentMode == PaymentMode.credit)
            ? arAccountId
            : liquidAccountId;
        final salesDrNarration = (voucher.paymentMode == PaymentMode.credit)
            ? 'Trade Receivable - ${voucher.partyName ?? "Customer"}'
            : 'Settlement via ${voucher.paymentMode.displayName} - ${voucher.partyName ?? "Customer"}';

        // AR / Liquid Debit Line
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: salesDrAccountId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(salesDrNarration),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        // Sales Revenue Credit Line
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_sales',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: salesAccountId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(taxableAmount),
            narration: Value('Sales Revenue #${voucher.voucherNumber}'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        // Output GST Credit Line (if tax > 0)
        if (taxAmount > 0) {
          linesToInsert.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_line_tax',
              companyId: Value(companyId),
              journalId: journalId,
              accountId: outputGstAccountId,
              partyId: Value(voucher.partyId),
              debitInCents: const Value(0),
              creditInCents: Value(taxAmount),
              narration: Value('Output GST on Sales #${voucher.voucherNumber}'),
              createdAt: Value(voucher.date),
              updatedAt: Value(now),
            ),
          );
        }
        break;

      case VoucherType.purchase:
        // PURCHASE Posting Rule:
        // Purchase/Inventory Dr = taxable amount
        // Input GST Dr = tax
        // AP Cr (credit) or Cash/Bank Cr (liquid) = total
        final taxAmount = voucher.taxInCents;
        final taxableAmount = !useLegacyOutbox
            ? totalAmount - taxAmount
            : voucher.subtotalInCents > 0
            ? voucher.subtotalInCents
            : (totalAmount - taxAmount);

        // Purchases / COGS Debit Line
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_purchases',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: purchasesAccountId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(taxableAmount),
            creditInCents: const Value(0),
            narration: Value('Purchases #${voucher.voucherNumber}'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        // Input GST Debit Line (if tax > 0)
        if (taxAmount > 0) {
          linesToInsert.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_line_tax',
              companyId: Value(companyId),
              journalId: journalId,
              accountId: inputGstAccountId,
              partyId: Value(voucher.partyId),
              debitInCents: Value(taxAmount),
              creditInCents: const Value(0),
              narration: Value(
                'Input GST ITC on Purchases #${voucher.voucherNumber}',
              ),
              createdAt: Value(voucher.date),
              updatedAt: Value(now),
            ),
          );
        }

        final purchaseCrAccountId = (voucher.paymentMode == PaymentMode.credit)
            ? apAccountId
            : liquidAccountId;
        final purchaseCrNarration = (voucher.paymentMode == PaymentMode.credit)
            ? 'Trade Payable - ${voucher.partyName ?? "Supplier"}'
            : 'Payment disbursed via ${voucher.paymentMode.displayName} - ${voucher.partyName ?? "Supplier"}';

        // AP / Liquid Credit Line
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: purchaseCrAccountId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(purchaseCrNarration),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.receipt:
        // RECEIPT Posting Rule:
        // Cash/Bank Dr = receipt amount
        // AR (or classification account if non-party) Cr = receipt amount
        final recDrAccId = voucher.walletAccountId ?? liquidAccountId;
        final recCrAccId = voucher.partyId != null
            ? arAccountId
            : (voucher.categoryAccountId ?? otherIncomeAccountId);
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: recDrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(
              'Payment received via ${voucher.paymentMode.displayName}',
            ),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: recCrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(
              'Settlement of receivable - ${voucher.partyName ?? "Customer"}',
            ),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.payment:
        // PAYMENT Posting Rule:
        // AP (or classification account if non-party) Dr = payment amount
        // Cash/Bank Cr = payment amount
        final payDrAccId = voucher.partyId != null
            ? apAccountId
            : (voucher.categoryAccountId ?? operatingExpenseAccountId);
        final payCrAccId = voucher.walletAccountId ?? liquidAccountId;
        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: payDrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(
              'Settlement of payable - ${voucher.partyName ?? "Supplier"}',
            ),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: payCrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(
              'Payment disbursed via ${voucher.paymentMode.displayName}',
            ),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.expense:
        // EXPENSE Posting Rule:
        // Debit: categoryAccountId (or operatingExpenseAccountId fallback)
        // Credit: walletAccountId (or liquidAccountId fallback)
        final expDrAccId =
            voucher.categoryAccountId ?? operatingExpenseAccountId;
        final expCrAccId = voucher.walletAccountId ?? liquidAccountId;

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: expDrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(voucher.narration ?? 'Expense'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: expCrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(voucher.narration ?? 'Paid from wallet'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.income:
        // INCOME Posting Rule:
        // Debit: walletAccountId (or liquidAccountId fallback)
        // Credit: categoryAccountId (or otherIncomeAccountId fallback)
        final incDrAccId = voucher.walletAccountId ?? liquidAccountId;
        final incCrAccId = voucher.categoryAccountId ?? otherIncomeAccountId;

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: incDrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(voucher.narration ?? 'Received into wallet'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: incCrAccId,
            partyId: Value(voucher.partyId),
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(voucher.narration ?? 'Income'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.transfer:
        // TRANSFER Posting Rule:
        // Debit: toWalletAccountId (or bank/cash fallback based on paymentMode)
        // Credit: walletAccountId (or cash/bank fallback based on paymentMode)
        final isTransferCashToBank = voucher.paymentMode == PaymentMode.bank;
        final trfDrAccId =
            voucher.toWalletAccountId ??
            (isTransferCashToBank ? bankAccountId : cashAccountId);
        final trfCrAccId =
            voucher.walletAccountId ??
            (isTransferCashToBank ? cashAccountId : bankAccountId);

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: trfDrAccId,
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value(voucher.narration ?? 'Fund Transfer Inflow'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: trfCrAccId,
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value(voucher.narration ?? 'Fund Transfer Outflow'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.contra:
        // CONTRA Posting Rule (Cash / Bank transfer):
        // Destination Dr, Source Cr
        final isCashDepositToBank = voucher.paymentMode == PaymentMode.bank;
        final drAcc =
            voucher.toWalletAccountId ??
            (isCashDepositToBank ? bankAccountId : cashAccountId);
        final crAcc =
            voucher.walletAccountId ??
            (isCashDepositToBank ? cashAccountId : bankAccountId);

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_dr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: drAcc,
            debitInCents: Value(totalAmount),
            creditInCents: const Value(0),
            narration: Value('Fund Transfer (Contra) Inflow'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );

        linesToInsert.add(
          JournalLinesCompanion.insert(
            id: '${journalId}_line_cr',
            companyId: Value(companyId),
            journalId: journalId,
            accountId: crAcc,
            debitInCents: const Value(0),
            creditInCents: Value(totalAmount),
            narration: Value('Fund Transfer (Contra) Outflow'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
          ),
        );
        break;

      case VoucherType.journal:
        // MANUAL JOURNAL / ADJUSTMENT
        // If items are specified, map them to lines
        if (voucher.items.isNotEmpty) {
          for (int i = 0; i < voucher.items.length; i++) {
            final itm = voucher.items[i];
            final isDr = itm.unitPriceInCents > 0;
            linesToInsert.add(
              JournalLinesCompanion.insert(
                id: '${journalId}_line_$i',
                companyId: Value(companyId),
                journalId: journalId,
                accountId: itm.itemId.isNotEmpty
                    ? itm.itemId
                    : operatingExpenseAccountId,
                partyId: Value(voucher.partyId),
                debitInCents: Value(isDr ? itm.totalInCents : 0),
                creditInCents: Value(!isDr ? itm.totalInCents : 0),
                narration: Value(itm.itemName),
                createdAt: Value(voucher.date),
                updatedAt: Value(now),
              ),
            );
          }
        } else {
          // Default symmetrical 2-leg entry for party
          linesToInsert.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_line_dr',
              companyId: Value(companyId),
              journalId: journalId,
              accountId: arAccountId,
              partyId: Value(voucher.partyId),
              debitInCents: Value(totalAmount),
              creditInCents: const Value(0),
              narration: Value(voucher.narration ?? 'Journal Debit'),
              createdAt: Value(voucher.date),
              updatedAt: Value(now),
            ),
          );
          linesToInsert.add(
            JournalLinesCompanion.insert(
              id: '${journalId}_line_cr',
              companyId: Value(companyId),
              journalId: journalId,
              accountId: salesAccountId,
              partyId: Value(voucher.partyId),
              debitInCents: const Value(0),
              creditInCents: Value(totalAmount),
              narration: Value(voucher.narration ?? 'Journal Credit'),
              createdAt: Value(voucher.date),
              updatedAt: Value(now),
            ),
          );
        }
        break;

      default:
        return JournalModel(
          id: journalId,
          companyId: companyId,
          journalNumber: journalNumber,
          date: voucher.date,
          createdAt: now,
          updatedAt: now,
        );
    }

    // Verify mathematical Double-Entry equality: Total Debit == Total Credit
    final sumDebit = linesToInsert.fold<int>(
      0,
      (acc, l) => acc + l.debitInCents.value,
    );
    final sumCredit = linesToInsert.fold<int>(
      0,
      (acc, l) => acc + l.creditInCents.value,
    );

    if (sumDebit != sumCredit || sumDebit <= 0) {
      throw UnbalancedJournalException(
        totalDebit: sumDebit,
        totalCredit: sumCredit,
        message:
            'Unbalanced Journal: Total Debit ($sumDebit cents) != Total Credit ($sumCredit cents). Transaction rejected.',
      );
    }

    // Insert Journal Header
    await _db
        .into(_db.journals)
        .insertOnConflictUpdate(
          JournalsCompanion.insert(
            id: journalId,
            companyId: Value(companyId),
            journalNumber: journalNumber,
            voucherId: Value(voucher.id),
            date: voucher.date,
            narration: Value(
              voucher.narration ??
                  '${voucher.type.displayName} #${voucher.voucherNumber}',
            ),
            totalAmountInCents: Value(sumDebit),
            status: const Value('posted'),
            createdAt: Value(voucher.date),
            updatedAt: Value(now),
            syncStatus: const Value(SyncRecordStatus.pending),
          ),
        );

    final createdJournal = JournalModel(
      id: journalId,
      companyId: companyId,
      journalNumber: journalNumber,
      voucherId: voucher.id,
      date: voucher.date,
      narration:
          voucher.narration ??
          '${voucher.type.displayName} #${voucher.voucherNumber}',
      totalAmountInCents: sumDebit,
      status: 'posted',
      createdAt: voucher.date,
      updatedAt: now,
    );

    if (useLegacyOutbox) {
      await enqueueMutation(
        db: _db,
        table: 'journals',
        recordId: journalId,
        type: 'INSERT',
        fullRowMap: createdJournal.toMap(),
      );
    }

    // Query any previous lines before replacing them (for edit/repost)
    final previousLines = await (_db.select(
      _db.journalLines,
    )..where((t) => t.journalId.equals(journalId))).get();
    final previousAccountIds = previousLines.map((l) => l.accountId).toSet();

    // Soft-delete previous lines if re-posting/updating
    await (_db.update(
      _db.journalLines,
    )..where((t) => t.journalId.equals(journalId))).write(
      JournalLinesCompanion(
        isDeleted: const Value(true),
        syncStatus: const Value(SyncRecordStatus.pending),
        updatedAt: Value(now),
      ),
    );

    // Insert Journal Lines
    for (final line in linesToInsert) {
      if (!useLegacyOutbox &&
          line.debitInCents.value == 0 &&
          line.creditInCents.value == 0) {
        continue;
      }
      final lineWithPending = line.copyWith(
        isDeleted: const Value(false),
        syncStatus: const Value(SyncRecordStatus.pending),
        partyId:
            useLegacyOutbox ||
                LedgerSyncSerializer.isControl(companyId, line.accountId.value)
            ? line.partyId
            : const Value(null),
      );
      await _db.into(_db.journalLines).insertOnConflictUpdate(lineWithPending);

      final lineMap = {
        'id': lineWithPending.id.value,
        'companyId': lineWithPending.companyId.value,
        'journalId': lineWithPending.journalId.value,
        'accountId': lineWithPending.accountId.value,
        'partyId': lineWithPending.partyId.value,
        'debitInCents': lineWithPending.debitInCents.value,
        'creditInCents': lineWithPending.creditInCents.value,
        'narration': lineWithPending.narration.value,
        'isDeleted': false,
        'createdAt': encodeTime(lineWithPending.createdAt.value),
        'updatedAt': encodeTime(lineWithPending.updatedAt.value),
      };

      if (useLegacyOutbox) {
        await enqueueMutation(
          db: _db,
          table: 'journal_lines',
          recordId: lineWithPending.id.value,
          type: 'INSERT',
          fullRowMap: lineMap,
        );
      }
    }

    // Update all affected Account balances (both previously affected and newly affected)
    final affectedAccountIds = {
      ...previousAccountIds,
      ...linesToInsert.map((l) => l.accountId.value),
    };
    for (final accId in affectedAccountIds) {
      await _recalculateAccountBalance(accId, companyId);
    }

    return JournalModel(
      id: journalId,
      companyId: companyId,
      journalNumber: journalNumber,
      voucherId: voucher.id,
      date: voucher.date,
      narration: voucher.narration,
      totalAmountInCents: sumDebit,
      status: 'posted',
      lines: linesToInsert
          .where(
            (line) =>
                useLegacyOutbox ||
                line.debitInCents.value != 0 ||
                line.creditInCents.value != 0,
          )
          .map(
            (l) => JournalLineModel(
              id: l.id.value,
              companyId: l.companyId.value,
              journalId: l.journalId.value,
              accountId: l.accountId.value,
              partyId: l.partyId.value,
              debitInCents: l.debitInCents.value,
              creditInCents: l.creditInCents.value,
              narration: l.narration.value,
              createdAt: l.createdAt.value,
              updatedAt: l.updatedAt.value,
            ),
          )
          .toList(),
      createdAt: voucher.date,
      updatedAt: now,
    );
  }

  /// Posts a standalone balanced Journal Entry (manual journal or adjustment).
  /// Rejects any unbalanced journal entry.
  Future<JournalModel> postJournalEntry({
    required JournalModel journal,
    required String userId,
    bool opening = false,
    String? replacesOpening,
  }) async {
    return await _db.transaction(() async {
      final commands = await LedgerCommandWriter.forCompany(
        _db,
        journal.companyId,
      );
      await _assertPeriodOpen(journal.companyId, journal.date);
      await ensureCompanyAccounts(
        journal.companyId,
        fillLedgerDefaults: commands != null,
      );
      final requiredOptional = journal.lines
          .map((line) => line.accountId)
          .where(
            (id) =>
                DefaultAccounts.isOptionalSystemAccount(journal.companyId, id),
          )
          .toSet();
      if (requiredOptional.isNotEmpty) {
        await seedMissingLedgerAccountsFor(
          journal.companyId,
          requiredOptionalAccounts: requiredOptional,
        );
      }

      final totalDebit = journal.totalDebit;
      final totalCredit = journal.totalCredit;

      if (totalDebit != totalCredit ||
          totalDebit <= 0 ||
          journal.lines.length < 2 ||
          journal.lines.length > 500 ||
          journal.lines.any(
            (line) =>
                line.companyId != journal.companyId ||
                line.journalId != journal.id ||
                !((line.debitInCents > 0 && line.creditInCents == 0) ||
                    (line.creditInCents > 0 && line.debitInCents == 0)),
          )) {
        throw UnbalancedJournalException(
          totalDebit: totalDebit,
          totalCredit: totalCredit,
          message:
              'Cannot post unbalanced journal entry. Total Debit ($totalDebit) != Total Credit ($totalCredit).',
        );
      }

      final now = DateTime.now();
      final source = opening ? 'opening' : 'manual';
      final accountIds = journal.lines.map((line) => line.accountId).toSet();
      final accounts =
          await (_db.select(_db.accounts)..where(
                (row) =>
                    row.companyId.equals(journal.companyId) &
                    row.id.isIn(accountIds) &
                    row.isDeleted.equals(false) &
                    row.isActive.equals(true),
              ))
              .get();
      if (accounts.length != accountIds.length) {
        throw StateError(
          'A posting account is inactive or outside this workspace.',
        );
      }
      final partyIds = journal.lines
          .map((line) => line.partyId)
          .nonNulls
          .toSet();
      if (partyIds.isNotEmpty) {
        final parties =
            await (_db.select(_db.parties)..where(
                  (row) =>
                      row.companyId.equals(journal.companyId) &
                      row.id.isIn(partyIds) &
                      row.isDeleted.equals(false),
                ))
                .get();
        if (parties.length != partyIds.length) {
          throw StateError('A posting party is outside this workspace.');
        }
      }
      final existing = await (_db.select(
        _db.journals,
      )..where((row) => row.id.equals(journal.id))).getSingleOrNull();
      JournalTableData? original;
      if (replacesOpening != null) {
        original =
            await (_db.select(_db.journals)..where(
                  (row) =>
                      row.companyId.equals(journal.companyId) &
                      row.id.equals(replacesOpening),
                ))
                .getSingleOrNull();
        if (!opening ||
            original == null ||
            original.isDeleted ||
            !original.journalNumber.startsWith('JNL-OPENING') ||
            journal.date.isBefore(original.date)) {
          throw const VoucherValidationException(
            'Choose an opening posting on or before the adjustment date.',
          );
        }
      }
      final priorLines = original == null
          ? <JournalLineTableData>[]
          : await (_db.select(_db.journalLines)..where(
                  (row) =>
                      row.companyId.equals(journal.companyId) &
                      row.journalId.equals(original!.id) &
                      row.isDeleted.equals(false),
                ))
                .get();
      if (commands != null) {
        if (existing != null) {
          if (existing.companyId == journal.companyId &&
              existing.status == 'posted') {
            final previous = await commands.localJournal(journal.id);
            final previousWire = await commands.posting(
              previous,
              source: source,
            );
            final newWire = await commands.posting(journal, source: source);
            if (jsonEncode(previousWire) == jsonEncode(newWire)) {
              return previous;
            }
          }
          throw const VoucherValidationException(
            'Posted journals cannot be overwritten.',
          );
        }
        if (journal.voucherId != null || journal.status != 'posted') {
          throw const VoucherValidationException(
            'Manual posting requires a new standalone journal.',
          );
        }
        if (original == null) {
          await commands.post(journal, source: source);
        } else {
          if (original.status != 'posted' ||
              !await commands.hasLocalPosting(original.id)) {
            throw const VoucherValidationException(
              'Opening posting has no confirmed or pending Ledger command.',
            );
          }
          await commands.stage('replace_journal', {
            'reversal': commands.reversal(original.id, journal.date),
            'replacement': await commands.posting(journal, source: 'opening'),
          });
        }
      } else if (existing != null) {
        if (existing.companyId == journal.companyId &&
            existing.status == 'posted' &&
            existing.date == journal.date &&
            existing.narration == journal.narration) {
          final lines =
              await (_db.select(_db.journalLines)..where(
                    (row) =>
                        row.companyId.equals(journal.companyId) &
                        row.journalId.equals(journal.id) &
                        row.isDeleted.equals(false),
                  ))
                  .get();
          final byId = {for (final line in lines) line.id: line};
          if (lines.length == journal.lines.length &&
              journal.lines.every((line) {
                final saved = byId[line.id];
                return saved != null &&
                    saved.accountId == line.accountId &&
                    saved.partyId == line.partyId &&
                    saved.debitInCents == line.debitInCents &&
                    saved.creditInCents == line.creditInCents &&
                    saved.narration == line.narration;
              })) {
            return journal.copyWith(totalAmountInCents: totalDebit);
          }
        }
        throw const VoucherValidationException(
          'Posted journals cannot be overwritten.',
        );
      }
      if (original != null) {
        if (original.status != 'posted' ||
            await _openingWasReversed(journal.companyId, original.id)) {
          throw const VoucherValidationException(
            'Opening posting has already been adjusted.',
          );
        }
        await (_db.update(_db.journals)..where(
              (row) =>
                  row.companyId.equals(journal.companyId) &
                  row.id.equals(original!.id),
            ))
            .write(const JournalsCompanion(status: Value('voided')));
        await (_db.update(_db.ledgerEntries)..where(
              (row) =>
                  row.companyId.equals(journal.companyId) &
                  row.id.isIn([
                    for (final party
                        in priorLines
                            .map((line) => line.partyId)
                            .nonNulls
                            .toSet()) ...[
                      'open_ar_${party}_${original!.id}',
                      'open_ap_${party}_${original.id}',
                    ],
                  ]),
            ))
            .write(const LedgerEntriesCompanion(isVoided: Value(true)));
      }

      final lineIds = journal.lines.map((line) => line.id).toSet();
      if (lineIds.length != journal.lines.length ||
          await (_db.select(_db.journalLines)
                    ..where((line) => line.id.isIn(lineIds))
                    ..limit(1))
                  .getSingleOrNull() !=
              null) {
        throw const VoucherValidationException(
          'Journal line ID is already in use.',
        );
      }

      // Insert Journal Header
      await _db
          .into(_db.journals)
          .insertOnConflictUpdate(
            JournalsCompanion.insert(
              id: journal.id,
              companyId: Value(journal.companyId),
              journalNumber: journal.journalNumber,
              voucherId: Value(journal.voucherId),
              date: journal.date,
              narration: Value(journal.narration),
              totalAmountInCents: Value(totalDebit),
              status: Value(journal.status),
              createdBy: Value(existing?.createdBy ?? userId),
              modifiedBy: Value(userId),
              createdAt: Value(journal.createdAt),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      for (final line in journal.lines) {
        await _db
            .into(_db.journalLines)
            .insertOnConflictUpdate(
              JournalLinesCompanion.insert(
                id: line.id,
                companyId: Value(journal.companyId),
                journalId: journal.id,
                accountId: line.accountId,
                partyId: Value(line.partyId),
                debitInCents: Value(line.debitInCents),
                creditInCents: Value(line.creditInCents),
                narration: Value(line.narration),
                createdAt: Value(line.createdAt),
                updatedAt: Value(now),
              ),
            );
      }
      if (opening || commands != null) {
        await _projectStandaloneJournal(journal, opening: opening);
      }
      for (final party in {
        ...journal.lines.map((line) => line.partyId).nonNulls,
        ...priorLines.map((line) => line.partyId).nonNulls,
      }) {
        await _recalculatePartyBalance(party, journal.companyId);
      }

      // Update Account balances
      final affectedAccountIds = {
        ...journal.lines.map((l) => l.accountId),
        ...priorLines.map((l) => l.accountId),
      };
      for (final accId in affectedAccountIds) {
        await _recalculateAccountBalance(accId, journal.companyId);
      }

      // Record audit
      await _auditService.recordLog(
        companyId: journal.companyId,
        userId: userId,
        entityType: 'journal',
        entityId: journal.id,
        action: original == null ? AuditAction.insert : AuditAction.update,
        oldState: original?.toJson(),
        newState: journal.toMap(),
      );

      return journal.copyWith(totalAmountInCents: totalDebit);
    });
  }

  Future<bool> _openingWasReversed(String company, String journal) async {
    final scope = await LedgerCommandWriter.forCompany(_db, company);
    if (scope == null) return false;
    return hasLedgerJournalReversal(
      _db,
      scope.workspace,
      scope.id('journal', journal),
    );
  }

  Future<void> _projectStandaloneJournal(
    JournalModel journal, {
    required bool opening,
  }) async {
    final deltas = <String, int>{};
    for (final line in journal.lines) {
      final party = line.partyId;
      if (party == null ||
          !LedgerSyncSerializer.isControl(journal.companyId, line.accountId)) {
        continue;
      }
      deltas[party] =
          (deltas[party] ?? 0) + line.debitInCents - line.creditInCents;
    }
    for (final MapEntry(key: party, value: amount) in deltas.entries) {
      if (amount == 0) continue;
      final id = opening
          ? 'open_${amount > 0 ? 'ar' : 'ap'}_${party}_${journal.id}'
          : 'journal_entry_${journal.id}_$party';
      final existing = await (_db.select(
        _db.ledgerEntries,
      )..where((row) => row.id.equals(id))).getSingleOrNull();
      if (existing != null && existing.companyId != journal.companyId) {
        throw StateError('Ledger projection belongs to another workspace.');
      }
      await _db
          .into(_db.ledgerEntries)
          .insertOnConflictUpdate(
            LedgerEntriesCompanion.insert(
              id: id,
              companyId: Value(journal.companyId),
              partyId: party,
              amountInCents: amount.abs(),
              type: amount > 0 ? EntryType.gave : EntryType.got,
              date: journal.date,
              note: Value(journal.narration),
              entryKind: opening
                  ? const Value(LedgerEntryKind.credit)
                  : const Value.absent(),
              createdAt: Value(journal.createdAt),
              updatedAt: Value(journal.updatedAt),
            ),
          );
    }
  }

  /// Posts the opening amounts entered during setup using a balanced journal.
  Future<JournalModel> postOpeningBalances({
    required String companyId,
    required String userId,
    String? customId,
    DateTime? date,
    int cashInCents = 0,
    int bankInCents = 0,
    int inventoryInCents = 0,
    Map<String, int> receivablesByParty = const {},
    Map<String, int> payablesByParty = const {},
    int? explicitCapitalInCents,
  }) async {
    final effective = date ?? DateTime.now();
    final id = customId ?? 'jnl_opening_${companyId}_${effective.year}';
    final effectiveDate = DateTime(
      effective.year,
      effective.month,
      effective.day,
    );
    final lines = <JournalLineModel>[];
    void add(String suffix, String account, int delta, {String? party}) {
      if (delta == 0) return;
      lines.add(
        JournalLineModel(
          id: '${id}_$suffix',
          companyId: companyId,
          journalId: id,
          accountId: '${companyId}_$account',
          partyId: party,
          debitInCents: delta > 0 ? delta : 0,
          creditInCents: delta < 0 ? -delta : 0,
          createdAt: effectiveDate,
          updatedAt: effectiveDate,
        ),
      );
    }

    if ([
      cashInCents,
      bankInCents,
      inventoryInCents,
      ...receivablesByParty.values,
      ...payablesByParty.values,
    ].any((amount) => amount < 0)) {
      throw ArgumentError('Opening amounts must be nonnegative.');
    }
    add('cash', DefaultAccounts.cashId, cashInCents);
    add('bank', DefaultAccounts.bankId, bankInCents);
    add('inventory', DefaultAccounts.inventoryId, inventoryInCents);
    final receivables = receivablesByParty.keys.toList()..sort();
    for (final (index, party) in receivables.indexed) {
      add(
        'ar_$index',
        DefaultAccounts.arId,
        receivablesByParty[party]!,
        party: party,
      );
    }
    final payables = payablesByParty.keys.toList()..sort();
    for (final (index, party) in payables.indexed) {
      add(
        'ap_$index',
        DefaultAccounts.apId,
        -payablesByParty[party]!,
        party: party,
      );
    }
    final capital =
        explicitCapitalInCents ??
        lines.fold<int>(
          0,
          (total, line) => total + line.debitInCents - line.creditInCents,
        );
    add('capital', DefaultAccounts.capitalId, -capital);
    return postJournalEntry(
      journal: JournalModel(
        id: id,
        companyId: companyId,
        journalNumber: 'JNL-OPENING-${effective.year}',
        date: effectiveDate,
        narration: 'Opening Balances Posting',
        createdAt: effectiveDate,
        updatedAt: effectiveDate,
        lines: lines,
      ),
      userId: userId,
      opening: true,
    );
  }

  /// Voids a voucher and all its associated double-entry ledger entries.
  Future<void> voidVoucher({
    required String voucherId,
    required String companyId,
    required String userId,
  }) async {
    await _db.transaction(() async {
      final existing =
          await (_db.select(_db.vouchers)..where(
                (row) =>
                    row.id.equals(voucherId) & row.companyId.equals(companyId),
              ))
              .getSingleOrNull();
      if (existing == null || existing.isDeleted || existing.status == 'voided') {
        return;
      }
      await _assertPeriodOpen(companyId, existing.date);
      final now = DateTime.now();
      final commands = await LedgerCommandWriter.forCompany(_db, companyId);
      final hostedJournal = commands == null
          ? null
          : await (_db.select(_db.journals)..where(
                  (row) =>
                      row.companyId.equals(companyId) &
                      row.voucherId.equals(voucherId) &
                      row.remoteUpdatedAt.isNotNull(),
                ))
                .getSingleOrNull();
      final journalId = hostedJournal?.id ?? 'jnl_$voucherId';
      if (commands != null) {
        final journal =
            await (_db.select(_db.journals)..where(
                  (row) =>
                      row.id.equals(journalId) &
                      row.companyId.equals(companyId),
                ))
                .getSingleOrNull();
        if (existing.status == 'draft' && existing.revision > 0) {
          await commands.writeEntity('vouchers', voucherId, existing.revision, {
            'deleted_at': true,
          });
        } else if (journal != null &&
            existing.status == 'posted' &&
            await commands.hasLocalPosting(journalId)) {
          await commands.stage(
            'reverse_journal',
            commands.reversal(
              journalId,
              now.isBefore(journal.date) ? journal.date : now,
            ),
          );
        } else {
          await commands.blocked(
            'Voucher has no supported hosted void transition.',
            voucherId,
          );
        }
      }

      // 1. Mark voucher voided, updated, and pending sync
      await (_db.update(_db.vouchers)..where(
            (t) => t.id.equals(voucherId) & t.companyId.equals(companyId),
          ))
          .write(
            VouchersCompanion(
              status: const Value('voided'),
              revision: commands == null
                  ? const Value.absent()
                  : Value(existing.revision + 1),
              modifiedBy: Value(userId),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 2. Void Journal Header and Lines
      await (_db.update(_db.journals)..where(
            (t) => t.id.equals(journalId) & t.companyId.equals(companyId),
          ))
          .write(
            JournalsCompanion(
              status: const Value('voided'),
              modifiedBy: Value(userId),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      await (_db.update(_db.journalLines)..where(
            (t) =>
                t.journalId.equals(journalId) & t.companyId.equals(companyId),
          ))
          .write(
            JournalLinesCompanion(
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 3. Void Party Ledger Entry
      final entryId = 'vch_entry_$voucherId';
      await (_db.update(
            _db.ledgerEntries,
          )..where((t) => t.id.equals(entryId) & t.companyId.equals(companyId)))
          .write(
            LedgerEntriesCompanion(
              isVoided: const Value(true),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      final voidedEntry =
          await (_db.select(_db.ledgerEntries)..where(
                (t) => t.id.equals(entryId) & t.companyId.equals(companyId),
              ))
              .getSingleOrNull();
      if (voidedEntry != null && commands == null) {
        await enqueueMutation(
          db: _db,
          table: 'ledger_entries',
          recordId: entryId,
          type: 'UPSERT',
          fullRowMap: {
            ...voidedEntry.toJson(),
            'date': encodeTime(voidedEntry.date),
            'createdAt': encodeTime(voidedEntry.createdAt),
            'updatedAt': encodeTime(voidedEntry.updatedAt),
          },
        );
      }

      // 4. Void Stock Ledger Entry & reverse inventory quantities
      final stockRows =
          await (_db.select(_db.stockLedger)..where(
                (t) =>
                    t.voucherId.equals(voucherId) &
                    t.companyId.equals(companyId) &
                    t.isDeleted.equals(false),
              ))
              .get();
      for (final s in stockRows) {
        final itemRow =
            await (_db.select(_db.inventoryItems)..where(
                  (t) => t.id.equals(s.itemId) & t.companyId.equals(companyId),
                ))
                .getSingleOrNull();
        if (itemRow != null) {
          final delta = s.transactionType == StockTransactionType.inward.name
              ? -s.quantity
              : s.quantity;
          final nextStock = itemRow.currentStockQuantity + delta;
          await (_db.update(
            _db.inventoryItems,
          )..where((t) => t.id.equals(itemRow.id))).write(
            InventoryItemsCompanion(
              currentStockQuantity: Value(nextStock),
              modifiedBy: Value(userId),
              updatedAt: Value(now),
              syncStatus: commands == null
                  ? const Value(SyncRecordStatus.pending)
                  : const Value.absent(),
            ),
          );
        }
      }
      await (_db.update(_db.stockLedger)..where(
            (t) =>
                t.voucherId.equals(voucherId) & t.companyId.equals(companyId),
          ))
          .write(
            StockLedgerCompanion(
              isDeleted: const Value(true),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 4b. Clear voucher allocations tied to this voucher
      await (_db.update(_db.voucherAllocations)..where(
            (t) =>
                t.companyId.equals(companyId) &
                (t.paymentVoucherId.equals(voucherId) |
                    t.targetVoucherId.equals(voucherId)),
          ))
          .write(
            VoucherAllocationsCompanion(
              isDeleted: const Value(true),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 5. Enqueue outbox mutations with FULL payloads for each affected entity
      final voucherRow = await (_db.select(
        _db.vouchers,
      )..where((t) => t.id.equals(voucherId))).getSingleOrNull();
      if (voucherRow != null) {
        final voucherModel = _voucherFromRow(voucherRow);
        if (commands == null) {
          await enqueueMutation(
            db: _db,
            table: 'vouchers',
            recordId: voucherId,
            type: 'UPDATE',
            fullRowMap: voucherModel.toMap(),
          );
        }

        if (voucherRow.partyId != null) {
          await _recalculatePartyBalance(voucherRow.partyId!, companyId);
        }
      }

      final journalRow = await (_db.select(
        _db.journals,
      )..where((t) => t.id.equals(journalId))).getSingleOrNull();
      if (journalRow != null && commands == null) {
        final journalModel = _journalFromRow(journalRow);
        await enqueueMutation(
          db: _db,
          table: 'journals',
          recordId: journalId,
          type: 'UPDATE',
          fullRowMap: journalModel.toMap(),
        );
      }

      final lines = await (_db.select(
        _db.journalLines,
      )..where((t) => t.journalId.equals(journalId))).get();
      for (final line in lines) {
        if (commands != null) break;
        await enqueueMutation(
          db: _db,
          table: 'journal_lines',
          recordId: line.id,
          type: 'UPDATE',
          fullRowMap: {
            'id': line.id,
            'companyId': line.companyId,
            'journalId': line.journalId,
            'accountId': line.accountId,
            'partyId': line.partyId,
            'debitInCents': line.debitInCents,
            'creditInCents': line.creditInCents,
            'narration': line.narration,
            'isDeleted': line.isDeleted,
            'createdAt': encodeTime(line.createdAt),
            'updatedAt': encodeTime(line.updatedAt),
          },
        );
      }

      // 6. Recalculate affected accounts
      final affectedAccountIds = lines.map((l) => l.accountId).toSet();
      for (final accId in affectedAccountIds) {
        await _recalculateAccountBalance(accId, companyId);
      }

      // 7. Audit log
      await _auditService.recordLog(
        companyId: companyId,
        userId: userId,
        entityType: 'voucher',
        entityId: voucherId,
        action: AuditAction.voided,
        newState: voucherRow != null
            ? _voucherFromRow(voucherRow).toMap()
            : {'id': voucherId, 'status': 'voided'},
      );
    });
  }

  /// Restores a voided voucher back to posted status and re-activates its double-entry journal lines.
  Future<void> restoreVoucher({
    required String voucherId,
    required String companyId,
    required String userId,
  }) async {
    await _db.transaction(() async {
      if (await LedgerCommandWriter.forCompany(_db, companyId) != null) {
        throw const VoucherValidationException(
          'A reversed Ledger voucher cannot be restored.',
        );
      }
      final existing =
          await (_db.select(_db.vouchers)..where(
                (t) => t.id.equals(voucherId) & t.companyId.equals(companyId),
              ))
              .getSingleOrNull();
      if (existing == null ||
          existing.isDeleted ||
          existing.status != 'voided') {
        throw const VoucherValidationException(
          'Only voided vouchers can be restored.',
        );
      }
      await _assertPeriodOpen(companyId, existing.date);
      final now = DateTime.now();

      // 1. Mark voucher posted, updated, and pending sync
      await (_db.update(_db.vouchers)..where(
            (t) => t.id.equals(voucherId) & t.companyId.equals(companyId),
          ))
          .write(
            VouchersCompanion(
              status: const Value('posted'),
              modifiedBy: Value(userId),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 2. Restore Journal Header and Lines
      final journalId = 'jnl_$voucherId';
      await (_db.update(_db.journals)..where(
            (t) => t.id.equals(journalId) & t.companyId.equals(companyId),
          ))
          .write(
            JournalsCompanion(
              status: const Value('posted'),
              modifiedBy: Value(userId),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      await (_db.update(_db.journalLines)..where(
            (t) =>
                t.journalId.equals(journalId) & t.companyId.equals(companyId),
          ))
          .write(
            JournalLinesCompanion(
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 3. Restore Party Ledger Entry
      final entryId = 'vch_entry_$voucherId';
      await (_db.update(
            _db.ledgerEntries,
          )..where((t) => t.id.equals(entryId) & t.companyId.equals(companyId)))
          .write(
            LedgerEntriesCompanion(
              isVoided: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 4. Restore Stock Ledger Entry & inventory quantities
      final voidedStockRows =
          await (_db.select(_db.stockLedger)..where(
                (t) =>
                    t.voucherId.equals(voucherId) &
                    t.companyId.equals(companyId) &
                    t.isDeleted.equals(true),
              ))
              .get();
      for (final s in voidedStockRows) {
        final itemRow =
            await (_db.select(_db.inventoryItems)..where(
                  (t) => t.id.equals(s.itemId) & t.companyId.equals(companyId),
                ))
                .getSingleOrNull();
        if (itemRow != null) {
          final delta = s.transactionType == 'inward'
              ? s.quantity
              : -s.quantity;
          await (_db.update(
            _db.inventoryItems,
          )..where((t) => t.id.equals(itemRow.id))).write(
            InventoryItemsCompanion(
              currentStockQuantity: Value(itemRow.currentStockQuantity + delta),
              modifiedBy: Value(userId),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
        }
      }
      await (_db.update(_db.stockLedger)..where(
            (t) =>
                t.voucherId.equals(voucherId) & t.companyId.equals(companyId),
          ))
          .write(
            StockLedgerCompanion(
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );

      // 5. Enqueue outbox mutations with FULL payloads
      final voucherRow = await (_db.select(
        _db.vouchers,
      )..where((t) => t.id.equals(voucherId))).getSingleOrNull();
      if (voucherRow != null) {
        final voucherModel = _voucherFromRow(voucherRow);
        await enqueueMutation(
          db: _db,
          table: 'vouchers',
          recordId: voucherId,
          type: 'UPDATE',
          fullRowMap: voucherModel.toMap(),
        );

        if (voucherRow.partyId != null) {
          await _recalculatePartyBalance(voucherRow.partyId!, companyId);
        }
      }

      final journalRow = await (_db.select(
        _db.journals,
      )..where((t) => t.id.equals(journalId))).getSingleOrNull();
      if (journalRow != null) {
        final journalModel = _journalFromRow(journalRow);
        await enqueueMutation(
          db: _db,
          table: 'journals',
          recordId: journalId,
          type: 'UPDATE',
          fullRowMap: journalModel.toMap(),
        );
      }

      // Recalculate all affected account balances from journal lines
      final restoredLines =
          await (_db.select(_db.journalLines)..where(
                (t) =>
                    t.journalId.equals(journalId) &
                    t.companyId.equals(companyId),
              ))
              .get();
      final affectedAccounts = <String>{
        ...restoredLines.map((l) => l.accountId),
        if (voucherRow?.walletAccountId != null) voucherRow!.walletAccountId!,
        if (voucherRow?.categoryAccountId != null)
          voucherRow!.categoryAccountId!,
        if (voucherRow?.toWalletAccountId != null)
          voucherRow!.toWalletAccountId!,
      };
      for (final accId in affectedAccounts) {
        await recalculateAccountBalance(accId, companyId);
      }

      await _auditService.recordLog(
        companyId: companyId,
        userId: userId,
        entityType: 'voucher',
        entityId: voucherId,
        action: AuditAction.update,
        newState: voucherRow != null
            ? _voucherFromRow(voucherRow).toMap()
            : {'id': voucherId, 'status': 'posted'},
      );
    });
  }

  VoucherModel _voucherFromRow(VoucherTableData row) {
    return VoucherModel(
      id: row.id,
      companyId: row.companyId,
      voucherNumber: row.voucherNumber,
      type: VoucherType.values.firstWhere(
        (e) => e.name == row.type,
        orElse: () => VoucherType.sales,
      ),
      date: row.date,
      dueDate: row.dueDate,
      partyId: row.partyId,
      partyName: row.partyName,
      status: VoucherStatus.values.firstWhere(
        (e) => e.name == row.status,
        orElse: () => VoucherStatus.posted,
      ),
      paymentMode: PaymentMode.values.firstWhere(
        (e) => e.name == row.paymentMode,
        orElse: () => PaymentMode.cash,
      ),
      subtotalInCents: row.subtotalInCents,
      taxInCents: row.taxInCents,
      discountInCents: row.discountInCents,
      totalAmountInCents: row.totalAmountInCents,
      narration: row.narration,
      referenceNumber: row.referenceNumber,
      sourceVoucherId: row.sourceVoucherId,
      receiptPhotoUrl: row.receiptPhotoUrl,
      categoryAccountId: row.categoryAccountId,
      walletAccountId: row.walletAccountId,
      toWalletAccountId: row.toWalletAccountId,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  JournalModel _journalFromRow(JournalTableData row) {
    return JournalModel(
      id: row.id,
      companyId: row.companyId,
      journalNumber: row.journalNumber,
      voucherId: row.voucherId,
      date: row.date,
      narration: row.narration,
      totalAmountInCents: row.totalAmountInCents,
      status: row.status,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  /// Edits an existing voucher. Drafts update in-place; posted financial vouchers
  /// perform an auditable reversal + replacement in a single transaction.
  Future<VoucherModel> editVoucher({
    required VoucherModel voucher,
    required String userId,
  }) async {
    final existing =
        await (_db.select(_db.vouchers)..where(
              (row) =>
                  row.id.equals(voucher.id) &
                  row.companyId.equals(voucher.companyId),
            ))
            .getSingleOrNull();
    if (existing != null &&
        existing.status == 'posted' &&
        VoucherType.values.any(
          (type) => type.name == existing.type && type.isFinancialPosting,
        )) {
      return await replaceVoucher(
        originalVoucherId: existing.id,
        replacement: voucher,
        userId: userId,
      );
    }
    return await postVoucher(voucher: voucher, userId: userId);
  }

  /// Cancels a draft/open voucher, or voids (reverses) a posted voucher.
  Future<void> cancelVoucher({
    required String voucherId,
    required String companyId,
    required String userId,
  }) async {
    final existing =
        await (_db.select(_db.vouchers)..where(
              (row) =>
                  row.id.equals(voucherId) & row.companyId.equals(companyId),
            ))
            .getSingleOrNull();
    if (existing == null ||
        existing.isDeleted ||
        existing.status == 'voided' ||
        existing.status == 'cancelled') {
      return;
    }
    if (existing.status == 'posted') {
      await voidVoucher(
        voucherId: voucherId,
        companyId: companyId,
        userId: userId,
      );
      return;
    }
    await _db.transaction(() async {
      final now = DateTime.now();
      final commands = await LedgerCommandWriter.forCompany(_db, companyId);
      if (commands != null && existing.revision > 0) {
        await commands.writeEntity('vouchers', voucherId, existing.revision, {
          'deleted_at': true,
        });
      }
      await (_db.update(_db.vouchers)..where(
            (t) => t.id.equals(voucherId) & t.companyId.equals(companyId),
          ))
          .write(
            VouchersCompanion(
              status: const Value('cancelled'),
              revision: commands == null
                  ? const Value.absent()
                  : Value(existing.revision + 1),
              syncStatus: const Value(SyncRecordStatus.pending),
              updatedAt: Value(now),
            ),
          );
      final updated = await (_db.select(
        _db.vouchers,
      )..where((t) => t.id.equals(voucherId))).getSingleOrNull();
      if (updated != null && commands == null) {
        await enqueueMutation(
          db: _db,
          table: 'vouchers',
          recordId: voucherId,
          type: 'UPDATE',
          fullRowMap: _voucherFromRow(updated).toMap(),
        );
      }
      await _auditService.recordLog(
        companyId: companyId,
        userId: userId,
        entityType: 'voucher',
        entityId: voucherId,
        action: AuditAction.update,
        oldState: _voucherFromRow(existing).toMap(),
        newState: updated != null
            ? _voucherFromRow(updated).toMap()
            : {'id': voucherId, 'status': 'cancelled'},
      );
    });
  }

  /// Auditable reversal and replacement for a posted financial voucher.
  Future<VoucherModel> replaceVoucher({
    required String originalVoucherId,
    required VoucherModel replacement,
    required String userId,
  }) async {
    return await _db.transaction(() async {
      final existing =
          await (_db.select(_db.vouchers)..where(
                (row) =>
                    row.id.equals(originalVoucherId) &
                    row.companyId.equals(replacement.companyId),
              ))
              .getSingleOrNull();
      if (existing == null || existing.isDeleted) {
        throw const VoucherValidationException('Original voucher not found.');
      }
      if (existing.status == 'voided' || existing.status == 'cancelled') {
        throw const VoucherValidationException(
          'Cannot replace an already voided or cancelled voucher.',
        );
      }

      await voidVoucher(
        voucherId: originalVoucherId,
        companyId: replacement.companyId,
        userId: userId,
      );

      final now = DateTime.now();
      final newId = replacement.id == originalVoucherId
          ? const Uuid().v4()
          : replacement.id;
      final prepared = replacement.copyWith(
        id: newId,
        sourceVoucherId: originalVoucherId,
        createdAt: now,
        updatedAt: now,
      );
      final posted = await postVoucher(voucher: prepared, userId: userId);
      await _auditService.recordLog(
        companyId: replacement.companyId,
        userId: userId,
        entityType: 'voucher',
        entityId: originalVoucherId,
        action: AuditAction.update,
        oldState: _voucherFromRow(existing).toMap(),
        newState: {...posted.toMap(), 'replacedVoucherId': originalVoucherId},
      );
      return posted;
    });
  }

  /// Finds active (non-voided, non-cancelled) vouchers with a matching reference number.
  Future<List<VoucherModel>> findDuplicateReferenceVouchers({
    required String companyId,
    required String referenceNumber,
    String? excludeVoucherId,
  }) async {
    final normalized = referenceNumber.trim().toLowerCase();
    if (normalized.isEmpty) return const [];
    final rows =
        await (_db.select(_db.vouchers)..where(
              (t) =>
                  t.companyId.equals(companyId) &
                  t.isDeleted.equals(false) &
                  t.referenceNumber.isNotNull(),
            ))
            .get();
    return rows
        .where(
          (r) =>
              r.id != excludeVoucherId &&
              r.status != 'voided' &&
              r.status != 'cancelled' &&
              (r.referenceNumber ?? '').trim().toLowerCase() == normalized,
        )
        .map(_voucherFromRow)
        .toList();
  }

  /// Applies payment/receipt allocations to target sales invoices or purchase bills.
  Future<void> _applyVoucherAllocations(
    VoucherModel voucher, {
    required DateTime now,
  }) async {
    if (voucher.type != VoucherType.receipt &&
        voucher.type != VoucherType.payment) {
      return;
    }

    // Clear previous allocations from this payment voucher (e.g. draft -> posted)
    await (_db.update(_db.voucherAllocations)..where(
          (t) =>
              t.companyId.equals(voucher.companyId) &
              t.paymentVoucherId.equals(voucher.id),
        ))
        .write(
          VoucherAllocationsCompanion(
            isDeleted: const Value(true),
            syncStatus: const Value(SyncRecordStatus.pending),
            updatedAt: Value(now),
          ),
        );

    List<VoucherAllocationModel> allocations = voucher.allocations;
    if (allocations.isEmpty && voucher.sourceVoucherId != null) {
      final target =
          await (_db.select(_db.vouchers)..where(
                (t) =>
                    t.id.equals(voucher.sourceVoucherId!) &
                    t.companyId.equals(voucher.companyId) &
                    t.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (target != null && target.status == 'posted') {
        final alreadyAllocated = await _allocatedAmountForTarget(
          companyId: voucher.companyId,
          targetVoucherId: target.id,
          excludePaymentVoucherId: voucher.id,
        );
        final remaining = target.totalAmountInCents - alreadyAllocated;
        final allocatable = remaining <= 0
            ? 0
            : (voucher.totalAmountInCents < remaining
                  ? voucher.totalAmountInCents
                  : remaining);
        if (allocatable > 0) {
          allocations = [
            VoucherAllocationModel(
              id: '${voucher.id}_${target.id}',
              companyId: voucher.companyId,
              paymentVoucherId: voucher.id,
              targetVoucherId: target.id,
              partyId: voucher.partyId ?? target.partyId,
              amountInCents: allocatable,
              createdAt: now,
              updatedAt: now,
            ),
          ];
        }
      }
    }

    if (allocations.isEmpty) return;

    var totalAllocated = 0;
    final expectedTargetType = voucher.type == VoucherType.receipt
        ? VoucherType.sales
        : VoucherType.purchase;

    for (final alloc in allocations) {
      if (alloc.amountInCents <= 0) {
        throw const VoucherValidationException(
          'Allocation amount must be greater than zero.',
        );
      }
      totalAllocated += alloc.amountInCents;
      if (totalAllocated > voucher.totalAmountInCents) {
        throw const VoucherValidationException(
          'Total allocated amount cannot exceed the payment/receipt amount.',
        );
      }

      final target =
          await (_db.select(_db.vouchers)..where(
                (t) =>
                    t.id.equals(alloc.targetVoucherId) &
                    t.companyId.equals(voucher.companyId) &
                    t.isDeleted.equals(false),
              ))
              .getSingleOrNull();
      if (target == null || target.status != 'posted') {
        throw VoucherValidationException(
          'Target document ${alloc.targetVoucherId} is not posted or does not exist.',
        );
      }
      if (target.type != expectedTargetType.name) {
        throw VoucherValidationException(
          '${voucher.type.displayName} cannot be allocated to ${target.type}.',
        );
      }
      if (voucher.partyId != null &&
          target.partyId != null &&
          voucher.partyId != target.partyId) {
        throw const VoucherValidationException(
          'Allocated document must belong to the same party.',
        );
      }

      final alreadyAllocated = await _allocatedAmountForTarget(
        companyId: voucher.companyId,
        targetVoucherId: target.id,
        excludePaymentVoucherId: voucher.id,
      );
      final remaining = target.totalAmountInCents - alreadyAllocated;
      if (alloc.amountInCents > remaining) {
        throw VoucherValidationException(
          'Allocation (${alloc.amountInCents}) exceeds remaining open balance ($remaining) for ${target.voucherNumber}.',
        );
      }

      final allocId = alloc.id.isNotEmpty
          ? alloc.id
          : '${voucher.id}_${target.id}';
      await _db
          .into(_db.voucherAllocations)
          .insertOnConflictUpdate(
            VoucherAllocationsCompanion.insert(
              id: allocId,
              companyId: Value(voucher.companyId),
              paymentVoucherId: voucher.id,
              targetVoucherId: target.id,
              partyId: Value(
                alloc.partyId ?? voucher.partyId ?? target.partyId,
              ),
              amountInCents: Value(alloc.amountInCents),
              createdAt: Value(alloc.createdAt),
              updatedAt: Value(now),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
    }
  }

  Future<int> _allocatedAmountForTarget({
    required String companyId,
    required String targetVoucherId,
    String? excludePaymentVoucherId,
  }) async {
    final rows =
        await (_db.select(_db.voucherAllocations)..where(
              (t) =>
                  t.companyId.equals(companyId) &
                  t.targetVoucherId.equals(targetVoucherId) &
                  t.isDeleted.equals(false),
            ))
            .get();
    var sum = 0;
    for (final row in rows) {
      if (excludePaymentVoucherId != null &&
          row.paymentVoucherId == excludePaymentVoucherId) {
        continue;
      }
      sum += row.amountInCents;
    }
    return sum;
  }

  /// Returns settlement summaries (allocated, outstanding, unallocated advance/overpayment)
  /// keyed by voucher ID for a company.
  Future<Map<String, VoucherSettlementSummary>> getVoucherSettlementSummaries({
    required String companyId,
    String? partyId,
  }) async {
    final voucherQuery = _db.select(_db.vouchers)
      ..where(
        (t) =>
            t.companyId.equals(companyId) &
            t.isDeleted.equals(false) &
            t.status.equals('posted'),
      );
    if (partyId != null) {
      voucherQuery.where((t) => t.partyId.equals(partyId));
    }
    final vouchers = await voucherQuery.get();
    final allocRows =
        await (_db.select(_db.voucherAllocations)..where(
              (t) => t.companyId.equals(companyId) & t.isDeleted.equals(false),
            ))
            .get();

    final allocatedToTarget = <String, int>{};
    final allocatedFromPayment = <String, int>{};
    for (final a in allocRows) {
      allocatedToTarget[a.targetVoucherId] =
          (allocatedToTarget[a.targetVoucherId] ?? 0) + a.amountInCents;
      allocatedFromPayment[a.paymentVoucherId] =
          (allocatedFromPayment[a.paymentVoucherId] ?? 0) + a.amountInCents;
    }

    final result = <String, VoucherSettlementSummary>{};
    for (final v in vouchers) {
      if (v.type == VoucherType.sales.name ||
          v.type == VoucherType.purchase.name) {
        final allocated = allocatedToTarget[v.id] ?? 0;
        final outstanding = (v.totalAmountInCents - allocated).clamp(
          0,
          v.totalAmountInCents,
        );
        result[v.id] = VoucherSettlementSummary(
          voucherId: v.id,
          totalInCents: v.totalAmountInCents,
          allocatedInCents: allocated,
          outstandingInCents: outstanding,
          unallocatedInCents: 0,
        );
      } else if (v.type == VoucherType.receipt.name ||
          v.type == VoucherType.payment.name) {
        final allocated = allocatedFromPayment[v.id] ?? 0;
        final unallocated = (v.totalAmountInCents - allocated).clamp(
          0,
          v.totalAmountInCents,
        );
        result[v.id] = VoucherSettlementSummary(
          voucherId: v.id,
          totalInCents: v.totalAmountInCents,
          allocatedInCents: allocated,
          outstandingInCents: 0,
          unallocatedInCents: unallocated,
        );
      }
    }
    return result;
  }

  /// Builds an Account Ledger report with opening, running, and closing balances
  /// and linked source transactions from posted journal lines.
  Future<AccountLedgerReport> getAccountLedger({
    required String accountId,
    required String companyId,
    DateTime? start,
    DateTime? end,
    String? search,
  }) async {
    final account =
        await (_db.select(_db.accounts)..where(
              (t) =>
                  t.id.equals(accountId) &
                  t.companyId.equals(companyId) &
                  t.isDeleted.equals(false),
            ))
            .getSingle();

    final isDebitNormal =
        account.type == AccountType.asset.name ||
        account.type == AccountType.expense.name;

    final journals =
        await (_db.select(_db.journals)
              ..where(
                (t) =>
                    t.companyId.equals(companyId) &
                    t.isDeleted.equals(false) &
                    t.status.equals('posted'),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.date),
                (t) => OrderingTerm.asc(t.createdAt),
              ]))
            .get();
    final journalById = {for (final j in journals) j.id: j};

    final lines =
        await (_db.select(_db.journalLines)..where(
              (t) =>
                  t.companyId.equals(companyId) &
                  t.accountId.equals(accountId) &
                  t.isDeleted.equals(false),
            ))
            .get();

    final voucherRows =
        await (_db.select(_db.vouchers)..where(
              (t) => t.companyId.equals(companyId) & t.isDeleted.equals(false),
            ))
            .get();
    final voucherById = {for (final v in voucherRows) v.id: v};

    final postedLines =
        <({JournalTableData journal, JournalLineTableData line})>[];
    for (final line in lines) {
      final journal = journalById[line.journalId];
      if (journal == null) continue;
      postedLines.add((journal: journal, line: line));
    }
    postedLines.sort((a, b) {
      final dateCmp = a.journal.date.compareTo(b.journal.date);
      if (dateCmp != 0) return dateCmp;
      final createdCmp = a.journal.createdAt.compareTo(b.journal.createdAt);
      if (createdCmp != 0) return createdCmp;
      return a.line.id.compareTo(b.line.id);
    });

    int signedDelta(JournalLineTableData l) => isDebitNormal
        ? (l.debitInCents - l.creditInCents)
        : (l.creditInCents - l.debitInCents);

    var openingInCents = 0;
    var runningInCents = 0;
    final entries = <AccountLedgerEntry>[];
    final normalizedQuery = search?.trim().toLowerCase() ?? '';
    final endInclusive = end == null
        ? null
        : DateTime(end.year, end.month, end.day, 23, 59, 59, 999);

    for (final item in postedLines) {
      final d = item.journal.date;
      final delta = signedDelta(item.line);
      if (start != null && d.isBefore(start)) {
        openingInCents += delta;
        runningInCents += delta;
        continue;
      }
      if (endInclusive != null && d.isAfter(endInclusive)) {
        continue;
      }
      runningInCents += delta;
      final voucher = item.journal.voucherId == null
          ? null
          : voucherById[item.journal.voucherId!];
      final entry = AccountLedgerEntry(
        lineId: item.line.id,
        journalId: item.journal.id,
        journalNumber: item.journal.journalNumber,
        voucherId: item.journal.voucherId,
        voucherNumber: voucher?.voucherNumber,
        voucherType: voucher?.type,
        partyId: item.line.partyId ?? voucher?.partyId,
        partyName: voucher?.partyName,
        referenceNumber: voucher?.referenceNumber,
        date: d,
        narration:
            item.line.narration ?? item.journal.narration ?? voucher?.narration,
        debitInCents: item.line.debitInCents,
        creditInCents: item.line.creditInCents,
        runningBalanceInCents: runningInCents,
      );
      if (normalizedQuery.isNotEmpty) {
        final haystack = [
          entry.journalNumber,
          entry.voucherNumber ?? '',
          entry.partyName ?? '',
          entry.referenceNumber ?? '',
          entry.narration ?? '',
        ].join(' ').toLowerCase();
        if (!haystack.contains(normalizedQuery)) {
          continue;
        }
      }
      entries.add(entry);
    }

    return AccountLedgerReport(
      accountId: account.id,
      accountCode: account.code,
      accountName: account.name,
      accountType: AccountType.values.firstWhere(
        (t) => t.name == account.type,
        orElse: () => AccountType.asset,
      ),
      openingBalanceInCents: openingInCents,
      closingBalanceInCents: runningInCents,
      entries: entries,
    );
  }

  Future<void> _postPartyLedgerEntry(
    VoucherModel voucher, {
    JournalModel? normalizedPosting,
  }) async {
    // Expense, income, and transfer do not touch party subledger entries
    if (voucher.type == VoucherType.expense ||
        voucher.type == VoucherType.income ||
        voucher.type == VoucherType.transfer) {
      return;
    }

    if (voucher.partyId == null || voucher.totalAmountInCents == 0) return;
    final controlDelta = normalizedPosting?.lines
        .where(
          (line) =>
              line.partyId == voucher.partyId &&
              LedgerSyncSerializer.isControl(voucher.companyId, line.accountId),
        )
        .fold<int>(
          0,
          (sum, line) => sum + line.debitInCents - line.creditInCents,
        );
    if (controlDelta == 0) return;

    final entryId = 'vch_entry_${voucher.id}';
    EntryType entryType;
    String note =
        voucher.narration ??
        '${voucher.type.displayName} #${voucher.voucherNumber}';

    switch (voucher.type) {
      case VoucherType.sales:
        // Sales to customer -> You will get (Receivable) -> EntryType.gave
        entryType = EntryType.gave;
        break;
      case VoucherType.purchase:
        // Purchase from supplier -> You owe (Payable) -> EntryType.got
        entryType = EntryType.got;
        break;
      case VoucherType.receipt:
        // Payment received from party -> Reduces receivable -> EntryType.got
        entryType = EntryType.got;
        break;
      case VoucherType.payment:
        // Payment made to party -> Reduces payable -> EntryType.gave
        entryType = EntryType.gave;
        break;
      case VoucherType.contra:
      case VoucherType.journal:
        entryType = EntryType.gave;
        break;
      default:
        return;
    }
    if (controlDelta != null) {
      entryType = controlDelta > 0 ? EntryType.gave : EntryType.got;
    }

    await _db
        .into(_db.ledgerEntries)
        .insertOnConflictUpdate(
          LedgerEntriesCompanion.insert(
            id: entryId,
            companyId: Value(voucher.companyId),
            partyId: voucher.partyId!,
            amountInCents: controlDelta?.abs() ?? voucher.totalAmountInCents,
            type: entryType,
            date: voucher.date,
            note: Value(note),
            receiptPhotoUrl: Value(voucher.receiptPhotoUrl),
            isVoided: const Value(false),
            createdAt: Value(voucher.createdAt),
            updatedAt: Value(voucher.updatedAt),
          ),
        );

    final row =
        await (_db.select(_db.ledgerEntries)..where(
              (entry) =>
                  entry.id.equals(entryId) &
                  entry.companyId.equals(voucher.companyId),
            ))
            .getSingle();
    if (normalizedPosting == null) {
      await enqueueMutation(
        db: _db,
        table: 'ledger_entries',
        recordId: entryId,
        type: 'UPSERT',
        fullRowMap: {
          ...row.toJson(),
          'date': encodeTime(row.date),
          'createdAt': encodeTime(row.createdAt),
          'updatedAt': encodeTime(row.updatedAt),
        },
      );
    }

    // Recalculate party balance
    await _recalculatePartyBalance(voucher.partyId!, voucher.companyId);
  }

  Future<void> _postInventoryStockMovements(VoucherModel voucher) async {
    if (voucher.items.isEmpty) return;

    for (int i = 0; i < voucher.items.length; i++) {
      final item = voucher.items[i];
      final stockEntryId = 'stk_${voucher.id}_$i';

      StockTransactionType txnType;
      double stockDelta;

      if (voucher.type == VoucherType.sales) {
        // Sale reduces stock
        txnType = StockTransactionType.outward;
        stockDelta = -item.quantity;
      } else if (voucher.type == VoucherType.purchase) {
        // Purchase adds stock
        txnType = StockTransactionType.inward;
        stockDelta = item.quantity;
      } else {
        continue;
      }

      final currentItem =
          await (_db.select(_db.inventoryItems)..where(
                (t) =>
                    t.id.equals(item.itemId) &
                    t.companyId.equals(voucher.companyId),
              ))
              .getSingleOrNull();

      if (currentItem != null) {
        final newStockQty = currentItem.currentStockQuantity + stockDelta;

        // Update item running stock
        await (_db.update(
          _db.inventoryItems,
        )..where((t) => t.id.equals(item.itemId))).write(
          InventoryItemsCompanion(
            currentStockQuantity: Value(newStockQty),
            updatedAt: Value(DateTime.now()),
          ),
        );

        // Record stock ledger movement
        await _db
            .into(_db.stockLedger)
            .insertOnConflictUpdate(
              StockLedgerCompanion.insert(
                id: stockEntryId,
                companyId: Value(voucher.companyId),
                itemId: item.itemId,
                voucherId: Value(voucher.id),
                transactionType: txnType.name,
                quantity: item.quantity,
                unitCostInCents: Value(item.unitPriceInCents),
                totalCostInCents: Value(item.totalInCents),
                runningStockQuantity: Value(newStockQty),
                date: voucher.date,
                note: Value(
                  '${voucher.type.displayName} #${voucher.voucherNumber}',
                ),
                createdAt: Value(DateTime.now()),
              ),
            );
      }
    }
  }

  Future<void> _recalculatePartyBalance(
    String partyId,
    String companyId,
  ) async {
    final partyQuery = _db.select(_db.parties)
      ..where((t) => t.id.equals(partyId) & t.companyId.equals(companyId));
    final party = await partyQuery.getSingleOrNull();
    if (party == null) return;

    final entriesQuery = _db.select(_db.ledgerEntries)
      ..where((t) => t.partyId.equals(partyId) & t.companyId.equals(companyId));
    final entries = await entriesQuery.get();

    final newBalance =
        (await readLedgerPartyBalances(_db, companyId))[partyId] ?? 0;
    DateTime latestDate = party.lastUpdated;

    for (final entry in entries) {
      if (entry.date.isAfter(latestDate)) {
        latestDate = entry.date;
      }
    }

    await (_db.update(_db.parties)
          ..where((t) => t.id.equals(partyId) & t.companyId.equals(companyId)))
        .write(
          PartiesCompanion(
            netBalanceInCents: Value(newBalance),
            lastUpdated: Value(latestDate),
          ),
        );
  }

  /// Recalculates and updates the running balance for an account from posted journal lines.
  Future<void> recalculateAccountBalance(String accountId, String companyId) =>
      _recalculateAccountBalance(accountId, companyId);

  Future<void> _recalculateAccountBalance(String accountId, String companyId) =>
      refreshLedgerAccountBalances(_db, companyId, accountId: accountId);
}

class VoucherSettlementSummary {
  final String voucherId;
  final int totalInCents;
  final int allocatedInCents;
  final int outstandingInCents;
  final int unallocatedInCents;

  const VoucherSettlementSummary({
    required this.voucherId,
    required this.totalInCents,
    required this.allocatedInCents,
    required this.outstandingInCents,
    required this.unallocatedInCents,
  });

  bool get isFullySettled => outstandingInCents == 0 && totalInCents > 0;
  bool get isPartiallySettled => allocatedInCents > 0 && outstandingInCents > 0;
  bool get hasUnallocatedAdvance => unallocatedInCents > 0;
}

class AccountLedgerEntry {
  final String lineId;
  final String journalId;
  final String journalNumber;
  final String? voucherId;
  final String? voucherNumber;
  final String? voucherType;
  final String? partyId;
  final String? partyName;
  final String? referenceNumber;
  final DateTime date;
  final String? narration;
  final int debitInCents;
  final int creditInCents;
  final int runningBalanceInCents;

  const AccountLedgerEntry({
    required this.lineId,
    required this.journalId,
    required this.journalNumber,
    this.voucherId,
    this.voucherNumber,
    this.voucherType,
    this.partyId,
    this.partyName,
    this.referenceNumber,
    required this.date,
    this.narration,
    required this.debitInCents,
    required this.creditInCents,
    required this.runningBalanceInCents,
  });
}

class AccountLedgerReport {
  final String accountId;
  final String accountCode;
  final String accountName;
  final AccountType accountType;
  final int openingBalanceInCents;
  final int closingBalanceInCents;
  final List<AccountLedgerEntry> entries;

  const AccountLedgerReport({
    required this.accountId,
    required this.accountCode,
    required this.accountName,
    required this.accountType,
    required this.openingBalanceInCents,
    required this.closingBalanceInCents,
    required this.entries,
  });
}
