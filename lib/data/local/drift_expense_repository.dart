import 'dart:async';
import 'dart:convert';
import 'dart:developer' show TimelineTask;
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/sync_codec.dart';
import '../../core/network/sync_engine.dart';
import '../../core/network/workspace_sync_engine.dart';
import '../../domain/exceptions/ledger_exceptions.dart';
import '../local/audit_service.dart';
import '../local/database.dart';
import '../local/outbox_helper.dart';
import '../models/account_model.dart';
import '../models/expense/expense_wallet_model.dart';
import '../models/audit_log_model.dart';
import '../models/company_model.dart';
import '../models/expense/expense_category_model.dart';
import '../models/rbac_model.dart';
import '../models/voucher_model.dart';
import '../security/access_control_service.dart';

/// Month summary data structure for expense tracker mode.
enum ExpenseTransactionSort { newest, oldest, highestAmount, lowestAmount }

class ExpenseMonthSummary {
  final DateTime month;
  final int totalIncomeInCents;
  final int totalExpenseInCents;
  final int netInCents;
  final Map<String, int> walletBalancesInCents;
  final Map<String, int> categoryTotalsInCents;
  final Map<String, int> incomeCategoryTotalsInCents;
  final Map<String, int> expenseCategoryTotalsInCents;

  const ExpenseMonthSummary({
    required this.month,
    required this.totalIncomeInCents,
    required this.totalExpenseInCents,
    required this.netInCents,
    required this.walletBalancesInCents,
    required this.categoryTotalsInCents,
    this.incomeCategoryTotalsInCents = const {},
    this.expenseCategoryTotalsInCents = const {},
  });

  int get income => totalIncomeInCents;
  int get expense => totalExpenseInCents;
  int get net => netInCents;
  Map<String, int> get walletBalances => walletBalancesInCents;
  Map<String, int> get categoryTotals => categoryTotalsInCents;

  factory ExpenseMonthSummary.empty(DateTime month) => ExpenseMonthSummary(
        month: month,
        totalIncomeInCents: 0,
        totalExpenseInCents: 0,
        netInCents: 0,
        walletBalancesInCents: const {},
        categoryTotalsInCents: const {},
      );

  @override
  String toString() =>
      'ExpenseMonthSummary(month: $month, income: $totalIncomeInCents, expense: $totalExpenseInCents, net: $netInCents)';
}

/// Filter criteria for querying expense tracker transactions.
class TransactionFilters {
  final DateTime? startDate;
  final DateTime? endDate;
  final List<String>? categoryIds;
  final List<String>? walletIds;
  final String? textQuery;
  final VoucherType? type;

  const TransactionFilters({
    this.startDate,
    this.endDate,
    this.categoryIds,
    this.walletIds,
    this.textQuery,
    this.type,
  });

  static const Object _sentinel = Object();

  TransactionFilters copyWith({
    Object? startDate = _sentinel,
    Object? endDate = _sentinel,
    Object? categoryIds = _sentinel,
    Object? walletIds = _sentinel,
    Object? textQuery = _sentinel,
    Object? type = _sentinel,
    bool clearTextQuery = false,
    bool clearType = false,
  }) {
    return TransactionFilters(
      startDate: identical(startDate, _sentinel)
          ? this.startDate
          : startDate as DateTime?,
      endDate: identical(endDate, _sentinel)
          ? this.endDate
          : endDate as DateTime?,
      categoryIds: identical(categoryIds, _sentinel)
          ? this.categoryIds
          : categoryIds as List<String>?,
      walletIds: identical(walletIds, _sentinel)
          ? this.walletIds
          : walletIds as List<String>?,
      textQuery: clearTextQuery
          ? null
          : (identical(textQuery, _sentinel)
              ? this.textQuery
              : textQuery as String?),
      type: clearType
          ? null
          : (identical(type, _sentinel)
              ? this.type
              : type as VoucherType?),
    );
  }
}

/// Dedicated repository for Expense Tracker mode operations.
/// Operates exclusively on dedicated single-entry Expense tables:
/// `exp_transactions`, `exp_wallets`, and `exp_categories`,
/// with full RBAC, audit logging, outbox synchronization, and reactive update stream.
class DriftExpenseRepository {
  final AppDatabase _db;
  final AuditService _auditService;
  final SyncEngine? _syncEngine;
  final _uuid = const Uuid();

  final StreamController<void> _updateStreamController =
      StreamController<void>.broadcast();

  String _currentCompanyId;
  String _currentUserId;
  Role _currentRole;
  Company? _cachedCompany;
  DateTime? _companyCacheTime;
  bool _isDisposed = false;

  DriftExpenseRepository({
    required AppDatabase db,
    Object? postingEngine,
    Object? voucherRepo,
    AuditService? auditService,
    SyncEngine? syncEngine,
    String currentCompanyId = 'cmp_default',
    String currentUserId = 'usr_default',
    Role currentRole = Role.admin,
    Company? company,
  })  : _db = db,
        _auditService = auditService ?? AuditService(db),
        _syncEngine = syncEngine,
        _currentCompanyId = currentCompanyId,
        _currentUserId = currentUserId,
        _currentRole = currentRole,
        _cachedCompany = company,
        _companyCacheTime = company != null ? DateTime.now() : null;

  AppDatabase get db => _db;
  AuditService get auditService => _auditService;
  SyncEngine? get syncEngine => _syncEngine;
  String get currentCompanyId => _currentCompanyId;
  String get currentUserId => _currentUserId;
  Role get currentRole => _currentRole;

  Stream<void> get repositoryUpdatesStream => _updateStreamController.stream;

  void setContext({
    String? companyId,
    String? userId,
    Role? role,
    Company? company,
  }) {
    if (companyId != null && companyId != _currentCompanyId) {
      _cachedCompany = null;
      _companyCacheTime = null;
      _currentCompanyId = companyId;
    }
    if (userId != null) _currentUserId = userId;
    if (role != null) _currentRole = role;
    if (company != null) {
      _cachedCompany = company;
      _companyCacheTime = DateTime.now();
    }
  }

  void invalidateCompanyCache() {
    _cachedCompany = null;
    _companyCacheTime = null;
  }

  Future<Company> _getActiveCompany([Company? override]) async {
    if (override != null) return override;
    if (_cachedCompany != null &&
        _companyCacheTime != null &&
        DateTime.now().difference(_companyCacheTime!).inSeconds < 10) {
      return _cachedCompany!;
    }
    // Check canonical profiles table first so a stale legacy companies row
    // (for example mode='ledger' or unreadable legacy metadata) cannot break
    // an expense workspace after the 10s cache expires.
    final prof = await (_db.select(_db.profiles)
          ..where((t) => t.id.equals(_currentCompanyId)))
        .getSingleOrNull();
    if (prof != null) {
      final comp = Company(
        id: prof.id,
        name: prof.name,
        legalName: prof.name,
        currencyCode: prof.currencyCode,
        mode: CompanyMode.fromName(prof.profileType),
        isActive: prof.isActive,
        createdAt: prof.createdAt,
        updatedAt: prof.updatedAt,
      );
      _cachedCompany = comp;
      _companyCacheTime = DateTime.now();
      return comp;
    }

    final row = await (_db.select(_db.companies)
          ..where((t) =>
              t.id.equals(_currentCompanyId) |
              t.profileId.equals(_currentCompanyId)))
        .getSingleOrNull();
    if (row != null) {
      _cachedCompany = Company(
        id: row.id,
        name: row.name,
        legalName: row.legalName,
        gstin: row.gstin,
        stateCode: row.stateCode,
        dealerType: row.dealerType,
        currencyCode: row.currencyCode,
        address: row.address,
        email: row.email,
        phoneNumber: row.phoneNumber,
        logoUrl: row.logoUrl,
        signatureUrl: row.signatureUrl,
        signatoryName: row.signatoryName,
        bankName: row.bankName,
        bankAccountNumber: row.bankAccountNumber,
        bankIfsc: row.bankIfsc,
        upiId: row.upiId,
        isCloudSyncEnabled: row.isCloudSyncEnabled,
        isDropboxSyncEnabled: row.isDropboxSyncEnabled,
        isActive: row.isActive,
        mode: CompanyMode.fromName(row.mode),
        enabledModules: AppModule.parseSet(row.enabledModulesJson),
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
      );
      _companyCacheTime = DateTime.now();
      return _cachedCompany!;
    }

    throw Exception('Active profile/company not found: $_currentCompanyId');
  }

  Future<void> _ensureExpenseTrackerMode() async {
    final company = await _getActiveCompany();
    if (company.mode != CompanyMode.expenseTracker) {
      throw ExpenseModeRequiredException(
        'Operation refused: Active profile "${company.name}" is in ${company.mode.name} mode. Expense repository requires expenseTracker mode.',
      );
    }
  }

  void _notifyUpdates() {
    if (!_isDisposed && !_updateStreamController.isClosed) {
      _updateStreamController.add(null);
      _syncEngine?.triggerBackgroundSync(companyId: _currentCompanyId);
    }
  }

  void dispose() {
    _isDisposed = true;
    _updateStreamController.close();
  }

  // ==========================================
  // TRANSACTIONS (EXPENSE, INCOME, TRANSFER)
  // ==========================================

  Future<VoucherModel?> _findTransactionReplay({
    required String id,
    required VoucherType type,
    required int amount,
    required String walletId,
    String? toWalletId,
    String? categoryId,
    DateTime? date,
    String? note,
    String? referenceNumber,
    String? receiptPhotoUrl,
  }) async {
    final row = await (_db.select(_db.expenseTransactions)
          ..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    if (row == null) return null;
    if (row.profileId != _currentCompanyId ||
        row.isDeleted ||
        row.transactionType != type.name ||
        row.amountInCents != amount ||
        row.walletId != walletId ||
        row.toWalletId != toWalletId ||
        row.categoryId != categoryId ||
        (date != null && row.transactionDate.millisecondsSinceEpoch ~/ 1000 !=
            date.millisecondsSinceEpoch ~/ 1000) ||
        row.note != note ||
        row.referenceNumber != referenceNumber ||
        row.receiptPhotoUrl != receiptPhotoUrl) {
      throw StateError('Transaction ID is already in use.');
    }
    return _rowToVoucher(row);
  }

  Future<void> _validateTransactionReferences({
    required VoucherType type,
    required String walletId,
    String? toWalletId,
    String? categoryId,
  }) async {
    final source = await _getWalletRow(walletId);
    if (source.isArchived || source.isDeleted) {
      throw ArgumentError('Source wallet must be active.');
    }
    if (type == VoucherType.transfer) {
      if (toWalletId == null || walletId == toWalletId || categoryId != null) {
        throw ArgumentError('Transfer requires two distinct wallets.');
      }
      final destination = await _getWalletRow(toWalletId);
      if (destination.isArchived || destination.isDeleted) {
        throw ArgumentError('Destination wallet must be active.');
      }
      return;
    }
    if ((type != VoucherType.expense && type != VoucherType.income) || toWalletId != null) {
      throw ArgumentError('Invalid Expense transaction type.');
    }
    if (categoryId != null) {
      final category = await getCategoryById(categoryId);
      if (!category.isActive || category.type.name != type.name) {
        throw ArgumentError('Category must be active and match transaction type.');
      }
    }
  }

  Future<VoucherModel> addExpense({
    required String categoryAccountId,
    required String walletAccountId,
    required int amountInCents,
    DateTime? date,
    String? narration,
    String? referenceNumber,
    String? receiptPhotoUrl,
    String? customId,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.createExpense);

    if (amountInCents <= 0) {
      throw ArgumentError('Transaction amount must be greater than zero.');
    }

    final now = DateTime.now();
    final txnDate = date ?? now;
    final txnId = customId ?? _uuid.v4();

    final (voucher, changed) = await _db.transaction(() async {
      final replay = await _findTransactionReplay(
        id: txnId,
        type: VoucherType.expense,
        amount: amountInCents,
        walletId: walletAccountId,
        categoryId: categoryAccountId,
        date: date,
        note: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
      );
      if (replay != null) return (replay, false);
      await _validateTransactionReferences(
        type: VoucherType.expense, walletId: walletAccountId, categoryId: categoryAccountId,
      );
      await _db.into(_db.expenseTransactions).insert(
            ExpenseTransactionsCompanion.insert(
              id: txnId,
              profileId: _currentCompanyId,
              transactionType: 'expense',
              amountInCents: amountInCents,
              walletId: walletAccountId,
              toWalletId: const Value(null),
              categoryId: Value(categoryAccountId),
              transactionDate: txnDate,
              note: Value(narration),
              payeeOrPayer: const Value(null),
              referenceNumber: Value(referenceNumber),
              receiptPhotoUrl: Value(receiptPhotoUrl),
              isCleared: const Value(true),
              createdAt: Value(now),
              updatedAt: Value(now),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      // Adjust wallet balance (decrease for asset, increase for liability)
      await _adjustWalletBalance(walletAccountId, -amountInCents);

      final model = VoucherModel(
        id: txnId,
        companyId: _currentCompanyId,
        voucherNumber: referenceNumber ?? txnId,
        type: VoucherType.expense,
        date: txnDate,
        status: VoucherStatus.posted,
        totalAmountInCents: amountInCents,
        categoryAccountId: categoryAccountId,
        walletAccountId: walletAccountId,
        narration: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
        createdAt: now,
        updatedAt: now,
      );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'expense_transaction',
        entityId: txnId,
        action: AuditAction.insert,
        newState: model.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: txnId,
        type: 'INSERT',
        fullRowMap: {
          'id': txnId,
          'profile_id': _currentCompanyId,
          'transaction_type': 'expense',
          'amount_in_cents': amountInCents,
          'wallet_id': walletAccountId,
          'to_wallet_id': null,
          'category_id': categoryAccountId,
          'transaction_date': encodeTime(txnDate),
          'note': narration,
          'payee_or_payer': null,
          'reference_number': referenceNumber,
          'receipt_photo_url': receiptPhotoUrl,
          'is_cleared': true,
          'created_at': encodeTime(now),
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );

      return (model, true);
    });
    if (changed) _notifyUpdates();
    return voucher;
  }

  Future<VoucherModel> addIncome({
    required String categoryAccountId,
    required String walletAccountId,
    required int amountInCents,
    DateTime? date,
    String? narration,
    String? referenceNumber,
    String? receiptPhotoUrl,
    String? customId,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.createExpense);

    if (amountInCents <= 0) {
      throw ArgumentError('Transaction amount must be greater than zero.');
    }

    final now = DateTime.now();
    final txnDate = date ?? now;
    final txnId = customId ?? _uuid.v4();

    final (voucher, changed) = await _db.transaction(() async {
      final replay = await _findTransactionReplay(
        id: txnId,
        type: VoucherType.income,
        amount: amountInCents,
        walletId: walletAccountId,
        categoryId: categoryAccountId,
        date: date,
        note: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
      );
      if (replay != null) return (replay, false);
      await _validateTransactionReferences(
        type: VoucherType.income, walletId: walletAccountId, categoryId: categoryAccountId,
      );
      await _db.into(_db.expenseTransactions).insert(
            ExpenseTransactionsCompanion.insert(
              id: txnId,
              profileId: _currentCompanyId,
              transactionType: 'income',
              amountInCents: amountInCents,
              walletId: walletAccountId,
              toWalletId: const Value(null),
              categoryId: Value(categoryAccountId),
              transactionDate: txnDate,
              note: Value(narration),
              payeeOrPayer: const Value(null),
              referenceNumber: Value(referenceNumber),
              receiptPhotoUrl: Value(receiptPhotoUrl),
              isCleared: const Value(true),
              createdAt: Value(now),
              updatedAt: Value(now),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      // Adjust wallet balance (increase for asset, decrease for liability)
      await _adjustWalletBalance(walletAccountId, amountInCents);

      final model = VoucherModel(
        id: txnId,
        companyId: _currentCompanyId,
        voucherNumber: referenceNumber ?? txnId,
        type: VoucherType.income,
        date: txnDate,
        status: VoucherStatus.posted,
        totalAmountInCents: amountInCents,
        categoryAccountId: categoryAccountId,
        walletAccountId: walletAccountId,
        narration: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
        createdAt: now,
        updatedAt: now,
      );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'expense_transaction',
        entityId: txnId,
        action: AuditAction.insert,
        newState: model.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: txnId,
        type: 'INSERT',
        fullRowMap: {
          'id': txnId,
          'profile_id': _currentCompanyId,
          'transaction_type': 'income',
          'amount_in_cents': amountInCents,
          'wallet_id': walletAccountId,
          'to_wallet_id': null,
          'category_id': categoryAccountId,
          'transaction_date': encodeTime(txnDate),
          'note': narration,
          'payee_or_payer': null,
          'reference_number': referenceNumber,
          'receipt_photo_url': receiptPhotoUrl,
          'is_cleared': true,
          'created_at': encodeTime(now),
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );

      return (model, true);
    });
    if (changed) _notifyUpdates();
    return voucher;
  }

  Future<VoucherModel> addTransfer({
    required String walletAccountId,
    required String toWalletAccountId,
    required int amountInCents,
    DateTime? date,
    String? narration,
    String? referenceNumber,
    String? receiptPhotoUrl,
    String? customId,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.createExpense);

    if (amountInCents <= 0) {
      throw ArgumentError('Transaction amount must be greater than zero.');
    }
    if (walletAccountId == toWalletAccountId) {
      throw ArgumentError('Source and destination wallets must be different.');
    }

    final now = DateTime.now();
    final txnDate = date ?? now;
    final txnId = customId ?? _uuid.v4();

    final (voucher, changed) = await _db.transaction(() async {
      final replay = await _findTransactionReplay(
        id: txnId,
        type: VoucherType.transfer,
        amount: amountInCents,
        walletId: walletAccountId,
        toWalletId: toWalletAccountId,
        date: date,
        note: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
      );
      if (replay != null) return (replay, false);
      await _validateTransactionReferences(
        type: VoucherType.transfer, walletId: walletAccountId, toWalletId: toWalletAccountId,
      );
      await _db.into(_db.expenseTransactions).insert(
            ExpenseTransactionsCompanion.insert(
              id: txnId,
              profileId: _currentCompanyId,
              transactionType: 'transfer',
              amountInCents: amountInCents,
              walletId: walletAccountId,
              toWalletId: Value(toWalletAccountId),
              categoryId: const Value(null),
              transactionDate: txnDate,
              note: Value(narration),
              payeeOrPayer: const Value(null),
              referenceNumber: Value(referenceNumber),
              receiptPhotoUrl: Value(receiptPhotoUrl),
              isCleared: const Value(true),
              createdAt: Value(now),
              updatedAt: Value(now),
              isDeleted: const Value(false),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      // Decrement source wallet, increment destination wallet
      await _adjustWalletBalance(walletAccountId, -amountInCents);
      await _adjustWalletBalance(toWalletAccountId, amountInCents);

      final model = VoucherModel(
        id: txnId,
        companyId: _currentCompanyId,
        voucherNumber: referenceNumber ?? txnId,
        type: VoucherType.transfer,
        date: txnDate,
        status: VoucherStatus.posted,
        totalAmountInCents: amountInCents,
        walletAccountId: walletAccountId,
        toWalletAccountId: toWalletAccountId,
        narration: narration,
        referenceNumber: referenceNumber,
        receiptPhotoUrl: receiptPhotoUrl,
        createdAt: now,
        updatedAt: now,
      );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'expense_transaction',
        entityId: txnId,
        action: AuditAction.insert,
        newState: model.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: txnId,
        type: 'INSERT',
        fullRowMap: {
          'id': txnId,
          'profile_id': _currentCompanyId,
          'transaction_type': 'transfer',
          'amount_in_cents': amountInCents,
          'wallet_id': walletAccountId,
          'to_wallet_id': toWalletAccountId,
          'category_id': null,
          'transaction_date': encodeTime(txnDate),
          'note': narration,
          'payee_or_payer': null,
          'reference_number': referenceNumber,
          'receipt_photo_url': receiptPhotoUrl,
          'is_cleared': true,
          'created_at': encodeTime(now),
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );

      return (model, true);
    });
    if (changed) _notifyUpdates();
    return voucher;
  }

  Future<VoucherModel> updateTransaction(VoucherModel voucher) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.editExpense);

    final updated = await _db.transaction(() async {
      final existing = await (_db.select(_db.expenseTransactions)
            ..where((t) => t.id.equals(voucher.id) & t.profileId.equals(_currentCompanyId)))
          .getSingleOrNull();

      if (existing == null || existing.isDeleted) {
        throw StateError('Active transaction was not found in this workspace.');
      }
      if (voucher.totalAmountInCents <= 0) {
        throw ArgumentError('Transaction amount must be greater than zero.');
      }
      final effectiveWalletId = voucher.walletAccountId ?? existing.walletId;
      if ((voucher.type.name, effectiveWalletId, voucher.toWalletAccountId, voucher.categoryAccountId) !=
          (existing.transactionType, existing.walletId, existing.toWalletId, existing.categoryId)) {
        await _validateTransactionReferences(
          type: voucher.type, walletId: effectiveWalletId,
          toWalletId: voucher.toWalletAccountId, categoryId: voucher.categoryAccountId,
        );
      }
      await _applyTransactionBalanceEffects(
        type: existing.transactionType,
        amountInCents: existing.amountInCents,
        walletId: existing.walletId,
        toWalletId: existing.toWalletId,
        isReversal: true,
      );

      final now = DateTime.now();
      final typeStr = voucher.type.name;

      await (_db.update(_db.expenseTransactions)..where((t) =>
        t.id.equals(voucher.id) & t.profileId.equals(_currentCompanyId)))
          .write(
        ExpenseTransactionsCompanion(
          transactionType: Value(typeStr),
          amountInCents: Value(voucher.totalAmountInCents),
          walletId: Value(effectiveWalletId),
          toWalletId: Value(voucher.toWalletAccountId),
          categoryId: Value(voucher.categoryAccountId),
          transactionDate: Value(voucher.date),
          note: Value(voucher.narration),
          referenceNumber: Value(voucher.referenceNumber),
          receiptPhotoUrl: Value(voucher.receiptPhotoUrl),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      // Apply new effect
      await _applyTransactionBalanceEffects(
        type: typeStr,
        amountInCents: voucher.totalAmountInCents,
        walletId: effectiveWalletId,
        toWalletId: voucher.toWalletAccountId,
        isReversal: false,
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: voucher.id,
        type: 'UPDATE',
        fullRowMap: {
          'id': voucher.id,
          'profile_id': _currentCompanyId,
          'transaction_type': typeStr,
          'amount_in_cents': voucher.totalAmountInCents,
          'wallet_id': effectiveWalletId,
          'to_wallet_id': voucher.toWalletAccountId,
          'category_id': voucher.categoryAccountId,
          'transaction_date': encodeTime(voucher.date),
          'note': voucher.narration,
          'reference_number': voucher.referenceNumber,
          'receipt_photo_url': voucher.receiptPhotoUrl,
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );

      return voucher.copyWith(updatedAt: now);
    });
    _notifyUpdates();
    return updated;
  }

  Future<void> voidTransaction(String voucherId) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.voidExpense);

    final changed = await _db.transaction(() async {
      final existing = await (_db.select(_db.expenseTransactions)
            ..where((t) => t.id.equals(voucherId) & t.profileId.equals(_currentCompanyId)))
          .getSingleOrNull();

      if (existing == null || existing.isDeleted) return false;

      // Revert balance effect
      await _applyTransactionBalanceEffects(
        type: existing.transactionType,
        amountInCents: existing.amountInCents,
        walletId: existing.walletId,
        toWalletId: existing.toWalletId,
        isReversal: true,
      );

      final now = DateTime.now();
      await (_db.update(_db.expenseTransactions)..where((t) => t.id.equals(voucherId)))
          .write(
        ExpenseTransactionsCompanion(
          isDeleted: const Value(true),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: voucherId,
        type: 'DELETE',
        fullRowMap: {
          'id': voucherId,
          'profile_id': _currentCompanyId,
          'is_deleted': true,
          'updated_at': encodeTime(now),
        },
      );

      return true;
    });
    if (changed) _notifyUpdates();
  }

  Future<void> deleteTransaction(String id) => voidTransaction(id);

  Future<void> restoreTransaction(String voucherId) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.createExpense);

    final changed = await _db.transaction(() async {
      final existing = await (_db.select(_db.expenseTransactions)
            ..where((t) => t.id.equals(voucherId) & t.profileId.equals(_currentCompanyId)))
          .getSingleOrNull();

      if (existing == null || !existing.isDeleted) return false;

      // Re-apply balance effect
      await _applyTransactionBalanceEffects(
        type: existing.transactionType,
        amountInCents: existing.amountInCents,
        walletId: existing.walletId,
        toWalletId: existing.toWalletId,
        isReversal: false,
      );

      final now = DateTime.now();
      await (_db.update(_db.expenseTransactions)..where((t) => t.id.equals(voucherId)))
          .write(
        ExpenseTransactionsCompanion(
          isDeleted: const Value(false),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_transactions',
        recordId: voucherId,
        type: 'UPDATE',
        fullRowMap: {
          'id': voucherId,
          'profile_id': _currentCompanyId,
          'is_deleted': false,
          'updated_at': encodeTime(now),
        },
      );

      return true;
    });
    if (changed) _notifyUpdates();
  }

  Future<List<VoucherModel>> getTransactions({
    DateTime? startDate,
    DateTime? endDate,
    List<String>? categoryIds,
    List<String>? walletIds,
    String? textQuery,
    VoucherType? type,
    bool includeVoided = false,
    int? limit,
    int offset = 0,
    ExpenseTransactionSort sort = ExpenseTransactionSort.newest,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final query = _db.select(_db.expenseTransactions)
      ..where((_) => _transactionScope(
        startDate: startDate,
        endDate: endDate,
        categoryIds: categoryIds,
        walletIds: walletIds,
        type: type,
        includeVoided: includeVoided,
      ))
      ..orderBy([
        if (sort == ExpenseTransactionSort.highestAmount)
          (t) => OrderingTerm.desc(t.amountInCents),
        if (sort == ExpenseTransactionSort.lowestAmount)
          (t) => OrderingTerm.asc(t.amountInCents),
        if (sort == ExpenseTransactionSort.oldest)
          (t) => OrderingTerm.asc(t.transactionDate)
        else
          (t) => OrderingTerm.desc(t.transactionDate),
        (t) => OrderingTerm.desc(t.createdAt),
        (t) => OrderingTerm.desc(t.id),
      ]);

    final textFilter = textQuery?.trim().toLowerCase() ?? '';
    if (limit != null && textFilter.isEmpty) query.limit(limit, offset: offset);
    final trace = TimelineTask()..start('Paypr transaction query');
    try {
      Iterable<ExpenseTransactionTableData> rows = await query.get();

      if (textFilter.isNotEmpty) {
        rows = rows.where((row) {
          final narration = row.note?.toLowerCase() ?? '';
          final reference = (row.referenceNumber ?? row.id).toLowerCase();
          return narration.contains(textFilter) || reference.contains(textFilter);
        });
        rows = rows.skip(offset);
        if (limit != null) rows = rows.take(limit);
      }

      return rows.map(_rowToVoucher).toList();
    } finally {
      trace.finish();
    }
  }

  Expression<bool> _transactionScope({
    DateTime? startDate,
    DateTime? endDate,
    List<String>? categoryIds,
    List<String>? walletIds,
    VoucherType? type,
    bool includeVoided = false,
  }) {
    final table = _db.expenseTransactions;
    return Expression.and([
      table.profileId.equals(_currentCompanyId),
      if (!includeVoided) table.isDeleted.equals(false),
      if (type != null) table.transactionType.equals(type.name),
      if (startDate != null) table.transactionDate.isBiggerOrEqualValue(startDate),
      if (endDate != null) table.transactionDate.isSmallerOrEqualValue(endDate),
      if (categoryIds != null && categoryIds.isNotEmpty) table.categoryId.isIn(categoryIds),
      if (walletIds != null && walletIds.isNotEmpty)
        table.walletId.isIn(walletIds) | table.toWalletId.isIn(walletIds),
    ]);
  }

  Future<({int income, int expense, bool hasTransactions})> getTransactionTotals({
    DateTime? startDate,
    DateTime? endDate,
    List<String>? categoryIds,
    List<String>? walletIds,
    String? textQuery,
    VoucherType? type,
  }) async {
    var income = 0;
    var expense = 0;
    if (textQuery != null && textQuery.trim().isNotEmpty) {
      final matches = await getTransactions(
        startDate: startDate,
        endDate: endDate,
        categoryIds: categoryIds,
        walletIds: walletIds,
        textQuery: textQuery,
        type: type,
      );
      for (final transaction in matches) {
        if (transaction.type == VoucherType.income) income += transaction.totalAmountInCents;
        if (transaction.type == VoucherType.expense) expense += transaction.totalAmountInCents;
      }
      return (income: income, expense: expense, hasTransactions: matches.isNotEmpty);
    }

    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);
    final table = _db.expenseTransactions;
    final amount = table.amountInCents.sum();
    final totals = await (_db.selectOnly(table)
          ..addColumns([table.transactionType, amount])
          ..where(_transactionScope(
            startDate: startDate,
            endDate: endDate,
            categoryIds: categoryIds,
            walletIds: walletIds,
            type: type,
          ))
          ..groupBy([table.transactionType]))
        .get();
    for (final row in totals) {
      switch (row.read(table.transactionType)) {
        case 'income':
          income += row.read(amount) ?? 0;
        case 'transfer':
          break;
        default:
          expense += row.read(amount) ?? 0;
      }
    }
    return (income: income, expense: expense, hasTransactions: totals.isNotEmpty);
  }

  Stream<List<VoucherModel>> watchTransactions({
    DateTime? startDate,
    DateTime? endDate,
    List<String>? categoryIds,
    List<String>? walletIds,
    String? textQuery,
    VoucherType? type,
    bool includeVoided = false,
  }) {
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final query = _db.select(_db.expenseTransactions)
      ..where((t) => t.profileId.equals(_currentCompanyId))
      ..orderBy([(t) => OrderingTerm.desc(t.transactionDate), (t) => OrderingTerm.desc(t.createdAt)]);

    if (!includeVoided) {
      query.where((t) => t.isDeleted.equals(false));
    }

    if (type != null) {
      query.where((t) => t.transactionType.equals(type.name));
    }

    if (startDate != null) {
      query.where((t) => t.transactionDate.isBiggerOrEqualValue(startDate));
    }
    if (endDate != null) {
      query.where((t) => t.transactionDate.isSmallerOrEqualValue(endDate));
    }

    if (categoryIds != null && categoryIds.isNotEmpty) {
      query.where((t) => t.categoryId.isIn(categoryIds));
    }

    if (walletIds != null && walletIds.isNotEmpty) {
      query.where((t) =>
          t.walletId.isIn(walletIds) |
          t.toWalletId.isIn(walletIds));
    }

    return query.watch().map((rows) {
      var result = rows.map(_rowToVoucher).toList();
      if (textQuery != null && textQuery.trim().isNotEmpty) {
        final q = textQuery.trim().toLowerCase();
        result = result.where((v) {
          final narr = v.narration?.toLowerCase() ?? '';
          final vNum = v.voucherNumber.toLowerCase();
          final refNum = v.referenceNumber?.toLowerCase() ?? '';
          return narr.contains(q) || vNum.contains(q) || refNum.contains(q);
        }).toList();
      }
      return result;
    });
  }

  /// All-time activity includes voided entries so a workspace with prior activity
  /// does not return to the first-use layout after an expense is removed.
  Future<({bool hasActivity, bool hasExpense})> getTransactionHistory() async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final transactions = _db.expenseTransactions;
    final query = _db.selectOnly(transactions, distinct: true)
      ..addColumns([transactions.transactionType])
      ..where(transactions.profileId.equals(_currentCompanyId));

    final rows = await query.get();
    return (
      hasActivity: rows.isNotEmpty,
      hasExpense: rows.any((row) => row.read(transactions.transactionType) == VoucherType.expense.name),
    );
  }

  // --- Balance Calculation Helpers ---

  Future<void> _applyTransactionBalanceEffects({
    required String type,
    required int amountInCents,
    required String walletId,
    String? toWalletId,
    required bool isReversal,
  }) async {
    final factor = isReversal ? -1 : 1;

    switch (type) {
      case 'expense':
        await _adjustWalletBalance(walletId, -1 * amountInCents * factor);
        break;
      case 'income':
        await _adjustWalletBalance(walletId, amountInCents * factor);
        break;
      case 'transfer':
        await _adjustWalletBalance(walletId, -1 * amountInCents * factor);
        if (toWalletId != null && toWalletId.isNotEmpty) {
          await _adjustWalletBalance(toWalletId, amountInCents * factor);
        }
        break;
    }
  }

  Future<void> _adjustWalletBalance(String walletId, int deltaInCents) async {
    final wallet = await (_db.select(_db.expenseWallets)
          ..where((t) => t.id.equals(walletId) & t.profileId.equals(_currentCompanyId)))
        .getSingleOrNull();

    if (wallet == null) return;

    final isLiability = ExpenseWalletType.fromString(wallet.walletType).isLiability;
    final effectiveDelta = isLiability ? -deltaInCents : deltaInCents;
    final newBalance = wallet.currentBalanceInCents + effectiveDelta;

    await (_db.update(_db.expenseWallets)..where((t) => t.id.equals(walletId)))
        .write(
      ExpenseWalletsCompanion(
        currentBalanceInCents: Value(newBalance),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );

    // Cloud balances are derived from the transaction command.
    if (_syncEngine?.workspaceSync != null) return;

    await enqueueMutation(
      db: _db,
      table: 'exp_wallets',
      recordId: walletId,
      type: 'UPDATE',
      fullRowMap: {
        'id': walletId,
        'profile_id': _currentCompanyId,
        'name': wallet.name,
        'wallet_type': wallet.walletType,
        'currency_code': wallet.currencyCode,
        'starting_balance_in_cents': wallet.startingBalanceInCents,
        'current_balance_in_cents': newBalance,
        'color_hex': wallet.colorHex,
        'icon_name': wallet.iconName,
        'is_archived': wallet.isArchived,
        'updated_at': encodeTime(DateTime.now()),
        'is_deleted': wallet.isDeleted,
      },
    );
  }

  // ==========================================
  // WALLET CRUD & OPENING BALANCE
  // ==========================================

  Future<List<AccountModel>> getWallets({bool includeArchived = false}) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final query = _db.select(_db.expenseWallets)
      ..where((t) => t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false))
      ..orderBy([
        (t) => OrderingTerm(expression: t.walletType.equals('cash'), mode: OrderingMode.desc),
        (t) => OrderingTerm.asc(t.createdAt),
        (t) => OrderingTerm.asc(t.name),
      ]);

    if (!includeArchived) {
      query.where((t) => t.isArchived.equals(false));
    }

    final rows = await query.get();
    return rows.map(_walletToAccount).toList();
  }

  Future<AccountModel> getWalletById(String id) async =>
      _walletToAccount(await _getWalletRow(id));

  Selectable<UserPreferenceTableData> _defaultWalletPreference() =>
      _db.select(_db.userPreferences)..where(
        (row) =>
            row.profileId.equals(_currentCompanyId) &
            row.key.equals(defaultExpenseWalletKey),
      );

  Future<String?> getDefaultWalletId() async =>
      (await _defaultWalletPreference().getSingleOrNull())?.value;

  Future<void> setDefaultWalletId(String? id) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.createExpense);
    await _db.transaction(() async {
      if (id != null) {
        final wallet = await _getWalletRow(id);
        if (wallet.isArchived) {
          throw StateError('Choose an active wallet.');
        }
      }
      await writeDefaultWalletPreference(
        _db, _currentCompanyId, id, pending: true,
      );
    });
    _notifyUpdates();
  }

  Future<int> getWalletOpeningBalance(String id) async =>
      (await _getWalletRow(id)).startingBalanceInCents;

  Stream<AccountModel?> watchWallet(String id) {
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);
    return _walletQuery(id)
        .watchSingleOrNull()
        .map((row) => row == null ? null : _walletToAccount(row));
  }

  Selectable<ExpenseWalletTableData> _walletQuery(String id) =>
      _db.select(_db.expenseWallets)
        ..where((t) =>
            t.id.equals(id) &
            t.profileId.equals(_currentCompanyId) &
            t.isDeleted.equals(false));

  Future<ExpenseWalletTableData> _getWalletRow(String id) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final row = await _walletQuery(id).getSingleOrNull();

    if (row == null) {
      throw AccountNotFoundException(id, 'Wallet account not found: $id');
    }
    return row;
  }

  Future<AccountModel> createWallet({
    required String name,
    required AccountType type,
    int openingBalanceInCents = 0,
    String? description,
    String? code,
    String? walletType,
    String? colorHex,
    String? iconName,
    String? customId,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    if (type != AccountType.asset && type != AccountType.liability) {
      throw ArgumentError('Wallet must be of type asset or liability.');
    }

    final now = DateTime.now();
    final walletId = customId ?? _uuid.v4();
    final currencyCode = (await _getActiveCompany()).currencyCode;
    final resolvedWalletType = walletType ??
        (type == AccountType.liability
            ? ExpenseWalletType.creditCard.toDbValue()
            : ExpenseWalletType.cash.toDbValue());

    final companion = ExpenseWalletsCompanion.insert(
      id: walletId,
      profileId: _currentCompanyId,
      name: name,
      walletType: Value(resolvedWalletType),
      currencyCode: Value(currencyCode),
      startingBalanceInCents: Value(openingBalanceInCents),
      currentBalanceInCents: Value(openingBalanceInCents),
      colorHex: Value(colorHex),
      iconName: Value(iconName),
      isArchived: const Value(false),
      createdAt: Value(now),
      updatedAt: Value(now),
      isDeleted: const Value(false),
      syncStatus: const Value(SyncRecordStatus.pending),
    );

    final result = await _db.transaction(() async {
      if (customId != null) {
        final existing = await _walletQuery(walletId).getSingleOrNull();
        if (existing != null) return _walletToAccount(existing);
      }
      await _db.into(_db.expenseWallets).insert(companion);

      final created = await getWalletById(walletId);

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'wallet',
        entityId: walletId,
        action: AuditAction.insert,
        newState: created.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_wallets',
        recordId: walletId,
        type: 'INSERT',
        fullRowMap: {
          'id': walletId,
          'profile_id': _currentCompanyId,
          'name': name,
          'wallet_type': resolvedWalletType,
          'currency_code': currencyCode,
          'starting_balance_in_cents': openingBalanceInCents,
          'current_balance_in_cents': openingBalanceInCents,
          'color_hex': colorHex,
          'icon_name': iconName,
          'is_archived': false,
          'created_at': encodeTime(now),
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );
      return created;
    });
    _notifyUpdates();
    return result;
  }

  Future<AccountModel> updateWallet({
    required String id,
    String? name,
    ExpenseWalletType? walletType,
    int? openingBalanceInCents,
    String? description,
    bool? isActive,
    String? colorHex,
    String? iconName,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final updated = await _db.transaction(() async {
      final row = await _getWalletRow(id);
      final existing = _walletToAccount(row);
      final openingChanged = openingBalanceInCents != null &&
          openingBalanceInCents != row.startingBalanceInCents;
      final resolvedWalletType = walletType?.dbValue ?? row.walletType;
      final now = DateTime.now();

      await (_db.update(_db.expenseWallets)..where((t) => t.id.equals(id))).write(
        ExpenseWalletsCompanion(
          startingBalanceInCents: openingChanged
              ? Value(openingBalanceInCents)
              : const Value.absent(),
          name: name != null ? Value(name) : const Value.absent(),
          walletType: Value(resolvedWalletType),
          colorHex: colorHex != null ? Value(colorHex) : const Value.absent(),
          iconName: iconName != null ? Value(iconName) : const Value.absent(),
          isArchived: isActive != null ? Value(!isActive) : const Value.absent(),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      if (openingChanged || resolvedWalletType != row.walletType) {
        await recalculateWalletBalances(id);
      }
      final updated = await getWalletById(id);

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'wallet',
        entityId: id,
        action: AuditAction.update,
        oldState: existing.toMap(),
        newState: updated.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_wallets',
        recordId: id,
        type: 'UPDATE',
        fullRowMap: {
          'id': id,
          'profile_id': _currentCompanyId,
          'name': updated.name,
          'wallet_type': resolvedWalletType,
          'starting_balance_in_cents': openingBalanceInCents ?? row.startingBalanceInCents,
          'currency_code': row.currencyCode,
          'current_balance_in_cents': updated.currentBalanceInCents,
          'color_hex': colorHex ?? row.colorHex,
          'icon_name': iconName ?? row.iconName,
          'is_deleted': row.isDeleted,
          'created_at': encodeTime(row.createdAt),
          'is_archived': !updated.isActive,
          'updated_at': encodeTime(now),
        },
      );

      return updated;
    });
    _notifyUpdates();
    return updated;
  }

  Future<bool> walletHasTransactions(String id) async {
    await _getWalletRow(id);
    final transaction = await (_db.select(_db.expenseTransactions)
          ..where((t) =>
              t.profileId.equals(_currentCompanyId) &
              (t.walletId.equals(id) | t.toWalletId.equals(id)) &
              t.isDeleted.equals(false))
          ..limit(1))
        .getSingleOrNull();
    return transaction != null;
  }

  Future<bool> deleteWallet(String id) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final deleted = await _db.transaction(() async {
      if (await walletHasTransactions(id)) return false;

      final existing = await getWalletById(id);
      final now = DateTime.now();
      await (_db.update(_db.expenseWallets)..where((t) => t.id.equals(id))).write(
        ExpenseWalletsCompanion(
          isDeleted: const Value(true),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'wallet',
        entityId: id,
        action: AuditAction.delete,
        oldState: existing.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_wallets',
        recordId: id,
        type: 'DELETE',
        fullRowMap: {
          'id': id,
          'profile_id': _currentCompanyId,
          'is_deleted': true,
          'updated_at': encodeTime(now),
        },
      );

      return true;
    });
    if (deleted) _notifyUpdates();
    return deleted;
  }

  Future<void> setOpeningBalance(String walletId, int openingBalanceInCents) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final wallet = await (_db.select(_db.expenseWallets)
          ..where((t) => t.id.equals(walletId) & t.profileId.equals(_currentCompanyId)))
        .getSingleOrNull();

    if (wallet == null) {
      throw AccountNotFoundException(walletId, 'Wallet not found: $walletId');
    }

    final now = DateTime.now();

    await (_db.update(_db.expenseWallets)..where((t) => t.id.equals(walletId))).write(
      ExpenseWalletsCompanion(
        startingBalanceInCents: Value(openingBalanceInCents),
        updatedAt: Value(now),
        syncStatus: const Value(SyncRecordStatus.pending),
      ),
    );

    await recalculateWalletBalances(walletId);

    await enqueueMutation(
      db: _db,
      table: 'exp_wallets',
      recordId: walletId,
      type: 'UPDATE',
      fullRowMap: {
        'id': walletId,
        'profile_id': _currentCompanyId,
        'starting_balance_in_cents': openingBalanceInCents,
        'updated_at': encodeTime(now),
      },
    );

    _notifyUpdates();
  }

  Future<void> recalculateWalletBalances([String? targetWalletId]) async {
    final wallets = await (_db.select(_db.expenseWallets)
          ..where((t) => t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false)))
        .get();

    for (final w in wallets) {
      if (targetWalletId != null && w.id != targetWalletId) continue;

      int balance = w.startingBalanceInCents;
      final isLiability = ExpenseWalletType.fromString(w.walletType).isLiability;

      final txns = await (_db.select(_db.expenseTransactions)
            ..where((t) =>
                t.profileId.equals(_currentCompanyId) &
                t.isDeleted.equals(false) &
                (t.walletId.equals(w.id) | t.toWalletId.equals(w.id))))
          .get();

      for (final tx in txns) {
        if (tx.transactionType == 'expense' && tx.walletId == w.id) {
          balance += isLiability ? tx.amountInCents : -tx.amountInCents;
        } else if (tx.transactionType == 'income' && tx.walletId == w.id) {
          balance += isLiability ? -tx.amountInCents : tx.amountInCents;
        } else if (tx.transactionType == 'transfer') {
          if (tx.walletId == w.id) {
            balance += isLiability ? tx.amountInCents : -tx.amountInCents;
          }
          if (tx.toWalletId == w.id) {
            balance += isLiability ? -tx.amountInCents : tx.amountInCents;
          }
        }
      }

      await (_db.update(_db.expenseWallets)..where((t) => t.id.equals(w.id))).write(
        ExpenseWalletsCompanion(
          currentBalanceInCents: Value(balance),
          updatedAt: Value(DateTime.now()),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );
    }
  }

  // ==========================================
  // CATEGORIES CRUD
  // ==========================================

  Future<List<AccountModel>> getCategories({
    ExpenseCategoryType? type,
    bool includeArchived = false,
    bool usePriority = false,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final query = _db.select(_db.expenseCategories)
      ..where((t) => t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false))
      ..orderBy([(t) => OrderingTerm.asc(t.name)]);

    if (type != null) {
      query.where((t) => t.categoryType.equals(type.name));
    }

    if (!includeArchived) {
      query.where((t) => t.archivedAt.isNull());
    }
    final categories = (await query.get()).map(_categoryToAccount).toList();
    if (!usePriority || categories.isEmpty) return categories;

    final preferences = await (_db.select(_db.userPreferences)
          ..where((row) =>
              row.profileId.equals(_currentCompanyId) &
              row.key.isIn([
                _categoryPriorityKey(AccountType.expense),
                _categoryPriorityKey(AccountType.income),
              ])))
        .get();
    if (preferences.isEmpty) return categories;

    final orderByType = {for (final row in preferences) row.key: row.value};
    return [
      for (final type in [AccountType.expense, AccountType.income])
        ..._applyCategoryPriority(
          categories.where((category) => category.type == type).toList(),
          orderByType[_categoryPriorityKey(type)],
        ),
    ];
  }

  static String _categoryPriorityKey(AccountType type) =>
      'category_priority_${type.name}';

  List<AccountModel> _applyCategoryPriority(
    List<AccountModel> categories,
    String? preference,
  ) {
    if (preference == null) return categories;
    final List<String> ids;
    try {
      final decoded = jsonDecode(preference);
      if (decoded is! List) return categories;
      ids = decoded.whereType<String>().toList();
    } on FormatException {
      return categories;
    }
    final remaining = {for (final category in categories) category.id: category};
    final ordered = <AccountModel>[];
    for (final id in ids) {
      final category = remaining.remove(id);
      if (category != null) ordered.add(category);
    }
    ordered.addAll(remaining.values);

    final childrenByParent = <String, List<AccountModel>>{};
    for (final category in ordered) {
      final parentId = category.parentAccountId;
      if (parentId != null) {
        childrenByParent.putIfAbsent(parentId, () => []).add(category);
      }
    }
    final grouped = <AccountModel>[];
    final visited = <String>{};
    void addGroup(AccountModel category) {
      if (!visited.add(category.id)) return;
      grouped.add(category);
      for (final child in childrenByParent[category.id] ?? const []) {
        addGroup(child);
      }
    }
    for (final category in ordered.where((category) => category.parentAccountId == null)) {
      addGroup(category);
    }
    // An active category can outlive its archived parent.
    for (final category in ordered) {
      addGroup(category);
    }
    return grouped;
  }

  Future<void> saveCategoryPriority(AccountType type, List<String> ids) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
      _currentRole,
      UserAction.manageWalletsAndCategories,
    );
    await _db.into(_db.userPreferences).insertOnConflictUpdate(
      UserPreferencesCompanion.insert(
        key: _categoryPriorityKey(type),
        profileId: Value(_currentCompanyId),
        value: jsonEncode(ids),
        updatedAt: Value(DateTime.now()),
      ),
    );
    if (!_isDisposed) _updateStreamController.add(null);
  }

  Future<AccountModel> getCategoryById(String id) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final row = await (_db.select(_db.expenseCategories)
          ..where((t) =>
              t.id.equals(id) &
              t.profileId.equals(_currentCompanyId) &
              t.isDeleted.equals(false)))
        .getSingleOrNull();

    if (row == null) {
      throw AccountNotFoundException(id, 'Category account not found: $id');
    }
    return _categoryToAccount(row);
  }

  Future<void> _validateCategoryParent({
    required String parentId,
    required AccountType type,
    String? categoryId,
  }) async {
  final visited = <String>{?categoryId};
    String? nextId = parentId;
    while (nextId != null) {
      if (!visited.add(nextId)) {
        throw ArgumentError('Category hierarchy cannot contain a cycle.');
      }
      final parent = await getCategoryById(nextId);
      if (parent.type != type || !parent.isActive) {
        throw ArgumentError('Parent category must be active and of the same type.');
      }
      nextId = parent.parentAccountId;
    }
  }

  Future<AccountModel> createCategory({
    required String name,
    required dynamic type, // AccountType or ExpenseCategoryType
    String? parentAccountId,
    String? description,
    String? code,
    String? colorHex,
    String? iconName,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final String typeStr;
    if (type is AccountType) {
      typeStr = type == AccountType.income ? 'income' : 'expense';
    } else if (type is ExpenseCategoryType) {
      typeStr = type.name;
    } else {
      typeStr = type.toString().toLowerCase().contains('income') ? 'income' : 'expense';
    }

    final created = await _db.transaction(() async {
      if (parentAccountId != null) {
        await _validateCategoryParent(
          parentId: parentAccountId,
          type: typeStr == 'income' ? AccountType.income : AccountType.expense,
        );
      }
      final now = DateTime.now();
      final catId = _uuid.v4();

      final companion = ExpenseCategoriesCompanion.insert(
        id: catId,
        profileId: _currentCompanyId,
        name: name,
        categoryType: Value(typeStr),
        parentCategoryId: Value(parentAccountId),
        iconName: Value(iconName),
        colorHex: Value(colorHex),
        isSystem: const Value(false),
        createdAt: Value(now),
        updatedAt: Value(now),
        isDeleted: const Value(false),
        syncStatus: const Value(SyncRecordStatus.pending),
      );

      await _db.into(_db.expenseCategories).insert(companion);

      final created = await getCategoryById(catId);

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'category',
        entityId: catId,
        action: AuditAction.insert,
        newState: created.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_categories',
        recordId: catId,
        type: 'INSERT',
        fullRowMap: {
          'id': catId,
          'profile_id': _currentCompanyId,
          'name': name,
          'category_type': typeStr,
          'parent_category_id': parentAccountId,
          'icon_name': iconName,
          'color_hex': colorHex,
          'is_system': false,
          'created_at': encodeTime(now),
          'updated_at': encodeTime(now),
          'is_deleted': false,
        },
      );

      return created;
    });
    _notifyUpdates();
    return created;
  }

  Future<AccountModel> updateCategory({
    required String id,
    String? name,
    String? parentAccountId,
    String? description,
    bool? isActive,
    String? colorHex,
    String? iconName,
  }) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final updated = await _db.transaction(() async {
      final existing = await getCategoryById(id);
      final parentToValidate =
          parentAccountId ?? (isActive == true ? existing.parentAccountId : null);
      if (parentToValidate != null) {
        await _validateCategoryParent(
          parentId: parentToValidate,
          categoryId: id,
          type: existing.type,
        );
      }
      final now = DateTime.now();

      await (_db.update(_db.expenseCategories)..where((t) =>
        t.id.equals(id) & t.profileId.equals(_currentCompanyId))).write(
        ExpenseCategoriesCompanion(
          name: name != null ? Value(name) : const Value.absent(),
          parentCategoryId: parentAccountId != null ? Value(parentAccountId) : const Value.absent(),
          colorHex: colorHex != null ? Value(colorHex) : const Value.absent(),
          iconName: iconName != null ? Value(iconName) : const Value.absent(),
          archivedAt: isActive == null ? const Value.absent() : Value(isActive ? null : now),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      final updated = await getCategoryById(id);

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'category',
        entityId: id,
        action: AuditAction.update,
        oldState: existing.toMap(),
        newState: updated.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_categories',
        recordId: id,
        type: 'UPDATE',
        fullRowMap: {
          'id': id,
          'profile_id': _currentCompanyId,
          if (name != null) 'name': updated.name,
          if (parentAccountId != null) 'parent_category_id': updated.parentAccountId,
          'color_hex': ?colorHex,
          'icon_name': ?iconName,
          'updated_at': encodeTime(now),
        },
      );

      return updated;
    });
    _notifyUpdates();
    return updated;
  }

  Future<bool> deleteCategory(String id) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(
        _currentRole, UserAction.manageWalletsAndCategories);

    final deleted = await _db.transaction(() async {
      final existing = await getCategoryById(id);

      // Check if category has transactions
      final hasTxns = await (_db.select(_db.expenseTransactions)
            ..where((t) =>
                t.profileId.equals(_currentCompanyId) &
                t.categoryId.equals(id) &
                t.isDeleted.equals(false)))
          .get();

      final now = DateTime.now();

      final child = await (_db.select(_db.expenseCategories)
        ..where((t) => t.profileId.equals(_currentCompanyId) &
          t.parentCategoryId.equals(id) & t.isDeleted.equals(false))
        ..limit(1)).getSingleOrNull();
      final budget = await (_db.select(_db.expenseBudgets)
        ..where((t) => t.profileId.equals(_currentCompanyId) &
          t.categoryId.equals(id) & t.isDeleted.equals(false))
        ..limit(1)).getSingleOrNull();
      final archive = hasTxns.isNotEmpty || child != null || budget != null;
      await (_db.update(_db.expenseCategories)..where((t) =>
        t.id.equals(id) & t.profileId.equals(_currentCompanyId))).write(
        ExpenseCategoriesCompanion(
          isDeleted: Value(!archive),
          archivedAt: Value(archive ? now : null),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );
      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'category',
        entityId: id,
        action: archive ? AuditAction.update : AuditAction.delete,
        oldState: existing.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_categories',
        recordId: id,
        type: archive ? 'UPDATE' : 'DELETE',
        fullRowMap: {
          'id': id,
          'profile_id': _currentCompanyId,
          'is_deleted': !archive,
          'updated_at': encodeTime(now),
        },
      );

      return !archive;
    });
    _notifyUpdates();
    return deleted;
  }

  // ==========================================
  // MONTH SUMMARY
  // ==========================================

  Future<ExpenseMonthSummary> getMonthSummary(DateTime month) async {
    await _ensureExpenseTrackerMode();
    AccessControlService.verifyPermission(_currentRole, UserAction.viewExpenses);

    final start = DateTime(month.year, month.month, 1);
    final end = DateTime(month.year, month.month + 1, 0, 23, 59, 59, 999);

    final transactions = _db.expenseTransactions;
    final amountTotal = transactions.amountInCents.sum();
    final totals = await (_db.selectOnly(transactions)
          ..addColumns([
            transactions.transactionType,
            transactions.categoryId,
            amountTotal,
          ])
          ..where(
            transactions.profileId.equals(_currentCompanyId) &
                transactions.isDeleted.equals(false) &
                transactions.transactionDate.isBiggerOrEqualValue(start) &
                transactions.transactionDate.isSmallerOrEqualValue(end) &
                transactions.transactionType.isIn(['expense', 'income']),
          )
          ..groupBy([transactions.transactionType, transactions.categoryId]))
        .get();

    int totalIncome = 0;
    int totalExpense = 0;
    final categoryTotals = <String, int>{};
    final incomeCatTotals = <String, int>{};
    final expenseCatTotals = <String, int>{};

    for (final row in totals) {
      final amount = row.read(amountTotal) ?? 0;
      final categoryId = row.read(transactions.categoryId);
      if (row.read(transactions.transactionType) == 'expense') {
        totalExpense += amount;
        if (categoryId != null) expenseCatTotals[categoryId] = amount;
      } else {
        totalIncome += amount;
        if (categoryId != null) incomeCatTotals[categoryId] = amount;
      }
      if (categoryId != null) {
        categoryTotals[categoryId] = (categoryTotals[categoryId] ?? 0) + amount;
      }
    }

    final walletBalances = <String, int>{};
    final wallets = await (_db.select(_db.expenseWallets)
          ..where((t) => t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false)))
        .get();
    for (final w in wallets) {
      walletBalances[w.id] = w.currentBalanceInCents;
    }

    return ExpenseMonthSummary(
      month: month,
      totalIncomeInCents: totalIncome,
      totalExpenseInCents: totalExpense,
      netInCents: totalIncome - totalExpense,
      walletBalancesInCents: walletBalances,
      categoryTotalsInCents: categoryTotals,
      incomeCategoryTotalsInCents: incomeCatTotals,
      expenseCategoryTotalsInCents: expenseCatTotals,
    );
  }

  // ==========================================
  // MODEL MAPPING HELPERS
  // ==========================================

  VoucherModel _rowToVoucher(ExpenseTransactionTableData r) {
    VoucherType type;
    switch (r.transactionType) {
      case 'income':
        type = VoucherType.income;
        break;
      case 'transfer':
        type = VoucherType.transfer;
        break;
      case 'expense':
      default:
        type = VoucherType.expense;
        break;
    }

    return VoucherModel(
      id: r.id,
      companyId: r.profileId,
      voucherNumber: r.referenceNumber ?? r.id,
      type: type,
      date: r.transactionDate,
      status: r.isDeleted ? VoucherStatus.voided : VoucherStatus.posted,
      totalAmountInCents: r.amountInCents,
      subtotalInCents: r.amountInCents,
      categoryAccountId: r.categoryId,
      walletAccountId: r.walletId,
      toWalletAccountId: r.toWalletId,
      narration: r.note,
      referenceNumber: r.referenceNumber,
      receiptPhotoUrl: r.receiptPhotoUrl,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
    );
  }

  AccountModel _walletToAccount(ExpenseWalletTableData w) {
    return AccountModel(
      id: w.id,
      companyId: w.profileId,
      code: w.id,
      name: w.name,
      type: ExpenseWalletType.fromString(w.walletType).isLiability
          ? AccountType.liability
          : AccountType.asset,
      kind: 'wallet',
      walletType: w.walletType,
      isSystem: false,
      isActive: !w.isArchived && !w.isDeleted,
      description: 'Wallet: ${w.name}',
      currentBalanceInCents: w.currentBalanceInCents,
      createdAt: w.createdAt,
      updatedAt: w.updatedAt,
    );
  }

  AccountModel _categoryToAccount(ExpenseCategoryTableData c) {
    return AccountModel(
      id: c.id,
      companyId: c.profileId,
      code: c.id,
      name: c.name,
      type: c.categoryType == 'income' ? AccountType.income : AccountType.expense,
      kind: 'category',
      isSystem: c.isSystem,
      isActive: c.archivedAt == null && !c.isDeleted,
      parentAccountId: c.parentCategoryId,
      description: 'Category: ${c.name}',
      iconName: c.iconName,
      currentBalanceInCents: 0,
      createdAt: c.createdAt,
      updatedAt: c.updatedAt,
    );
  }
}
