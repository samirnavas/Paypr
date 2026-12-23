import 'dart:async';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/sync_codec.dart';
import '../../core/network/sync_engine.dart';
import '../local/audit_service.dart';
import '../local/database.dart';
import '../local/drift_expense_repository.dart';
import '../local/outbox_helper.dart';
import '../models/audit_log_model.dart';
import '../models/company_model.dart';
import '../models/rbac_model.dart';
import '../models/recurring_rule_model.dart';
import '../models/voucher_model.dart';
import '../security/access_control_service.dart';

/// Dedicated service responsible for generating due recurring transactions,
/// scheduling, and managing recurring rules. Operates on dedicated `expense_recurring_rules`
/// and posts to `exp_transactions` through [DriftExpenseRepository].
class RecurringService {
  final AppDatabase _db;
  final DriftExpenseRepository _expenseRepo;
  final AuditService _auditService;
  final SyncEngine? _syncEngine;
  final _uuid = const Uuid();

  final StreamController<void> _updateStreamController =
      StreamController<void>.broadcast();

  String _currentCompanyId;
  String _currentUserId;
  Role _currentRole;
  Company? _cachedCompany;
  bool _isDisposed = false;
  Future<int>? _generationInFlight;

  RecurringService({
    required AppDatabase db,
    required DriftExpenseRepository expenseRepo,
    AuditService? auditService,
    SyncEngine? syncEngine,
    String currentCompanyId = 'cmp_default',
    String currentUserId = 'usr_default',
    Role currentRole = Role.admin,
    Company? company,
  }) : _db = db,
       _expenseRepo = expenseRepo,
       _auditService = auditService ?? AuditService(db),
       _syncEngine = syncEngine,
       _currentCompanyId = currentCompanyId,
       _currentUserId = currentUserId,
       _currentRole = currentRole,
       _cachedCompany = company;

  Stream<void> get repositoryUpdatesStream => _updateStreamController.stream;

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

  void setContext({
    String? companyId,
    String? userId,
    Role? role,
    Company? company,
  }) {
    if (companyId != null && companyId != _currentCompanyId) {
      _currentCompanyId = companyId;
      _cachedCompany = null;
    }
    if (userId != null) _currentUserId = userId;
    if (role != null) _currentRole = role;
    if (company != null) {
      _cachedCompany = company;
      _currentCompanyId = company.id;
    }
    _expenseRepo.setContext(
      companyId: _currentCompanyId,
      userId: _currentUserId,
      role: _currentRole,
      company: _cachedCompany,
    );
  }

  Future<Company> _getCompany() async {
    if (_cachedCompany != null && _cachedCompany!.id == _currentCompanyId) {
      return _cachedCompany!;
    }
    // Check canonical profiles table first so a stale legacy companies row
    // (for example mode='ledger') cannot block an expense workspace.
    final prof = await (_db.select(
      _db.profiles,
    )..where((t) => t.id.equals(_currentCompanyId))).getSingleOrNull();
    final row = await (_db.select(
      _db.companies,
    )..where((t) => t.id.equals(_currentCompanyId))).getSingleOrNull();

    if (row != null &&
        (prof == null ||
            CompanyMode.fromName(row.mode) ==
                CompanyMode.fromName(prof.profileType))) {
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
        mode: CompanyMode.fromName(row.mode),
        enabledModules: AppModule.parseSet(row.enabledModulesJson),
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
      );
      return _cachedCompany!;
    }

    if (prof != null) {
      _cachedCompany = Company(
        id: prof.id,
        name: prof.name,
        legalName: prof.name,
        currencyCode: prof.currencyCode,
        mode: CompanyMode.fromName(prof.profileType),
        enabledModules: const {AppModule.vouchers, AppModule.recurring},
        createdAt: prof.createdAt,
        updatedAt: prof.updatedAt,
      );
      return _cachedCompany!;
    }

    return Company(
      id: _currentCompanyId,
      name: 'Default Company',
      legalName: 'Default Company',
      mode: CompanyMode.expenseTracker,
      enabledModules: const {AppModule.vouchers, AppModule.recurring},
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> isRecurringEnabled() async {
    final company = await _getCompany();
    return company.mode == CompanyMode.expenseTracker &&
        company.isModuleEnabled(AppModule.recurring);
  }

  Future<void> _ensureRecurringEnabled() async {
    final enabled = await isRecurringEnabled();
    if (!enabled) {
      final company = await _getCompany();
      throw StateError(
        'Recurring module is disabled for company ${company.name} (${company.id}).',
      );
    }
  }

  // ==========================================
  // GENERATE DUE TRANSACTIONS
  // ==========================================

  Stream<DateTime?> watchNextRun() => _nextRunQuery()
      .watchSingleOrNull()
      .map((rule) => rule?.nextRunDate)
      .distinct();

  Future<DateTime?> nextRun() async =>
      (await _nextRunQuery().getSingleOrNull())?.nextRunDate;

  SimpleSelectStatement<
    $ExpenseRecurringRulesTable,
    ExpenseRecurringRuleTableData
  >
  _nextRunQuery() {
    final rules = _db.expenseRecurringRules;
    return _db.select(rules)
      ..where(
        (row) =>
            row.profileId.equals(_currentCompanyId) &
            row.isActive.equals(true) &
            row.isDeleted.equals(false),
      )
      ..orderBy([(row) => OrderingTerm.asc(row.nextRunDate)])
      ..limit(1);
  }

  /// Evaluates all active recurring rules for the company that have `nextRunDate <= now`.
  /// Posts transactions through [DriftExpenseRepository] with a deterministic transaction ID
  /// (e.g. `rec_<ruleId>_<yyyyMMdd>`), advances `nextRunDate`, and deactivates rules whose
  /// end date has elapsed.
  Future<int> generateDue(
    DateTime now, {
    int maxIterations = 366,
    Future<bool> Function()? canContinue,
  }) async {
    final inFlight = _generationInFlight;
    if (inFlight != null) {
      await inFlight;
      return generateDue(
        now,
        maxIterations: maxIterations,
        canContinue: canContinue,
      );
    }
    final run = _generateDue(
      now,
      maxIterations: maxIterations,
      canContinue: canContinue,
    );
    _generationInFlight = run;
    try {
      return await run;
    } finally {
      _generationInFlight = null;
    }
  }

  Future<int> _generateDue(
    DateTime now, {
    required int maxIterations,
    required Future<bool> Function()? canContinue,
  }) async {
    final enabled = await isRecurringEnabled();
    if (!enabled) return 0;

    final dueRules =
        await (_db.select(_db.expenseRecurringRules)..where(
              (t) =>
                  t.profileId.equals(_currentCompanyId) &
                  t.isActive.equals(true) &
                  t.isDeleted.equals(false) &
                  t.nextRunDate.isSmallerOrEqualValue(now),
            ))
            .get();

    int generatedCount = 0;
    final failedRules = <String>[];

    for (final candidate in dueRules) {
      if (canContinue != null && !await canContinue()) break;
      await _db.transaction(() async {
        final ruleRow =
            await (_db.select(_db.expenseRecurringRules)..where(
                  (row) =>
                      row.id.equals(candidate.id) &
                      row.profileId.equals(_currentCompanyId) &
                      row.isActive.equals(true) &
                      row.isDeleted.equals(false) &
                      row.nextRunDate.isSmallerOrEqualValue(now),
                ))
                .getSingleOrNull();
        if (ruleRow == null) return;
        final rule = _ruleFromRow(ruleRow);
        DateTime currentRun = rule.nextRunDate;
        int iterations = 0;
        bool ruleActive = rule.isActive;

        while ((currentRun.isBefore(now) || currentRun.isAtSameMomentAs(now)) &&
            iterations < maxIterations) {
          if (rule.endDate != null && currentRun.isAfter(rule.endDate!)) {
            ruleActive = false;
            break;
          }

          final dateStr = DateFormat('yyyyMMdd').format(currentRun);
          final deterministicId = _uuid.v5(
            Namespace.url.value,
            'ledgerpulse:${rule.companyId}:occurrence:${rule.id}:$dateStr',
          );
          final legacyId = 'rec_${rule.id}_$dateStr';

          // Check if transaction already exists for this execution in exp_transactions
          final existingTxn =
              await (_db.select(_db.expenseTransactions)..where(
                    (t) =>
                        t.profileId.equals(rule.companyId) &
                        t.id.isIn([deterministicId, legacyId]),
                  ))
                  .get();

          if (existingTxn.isEmpty) {
            try {
              final t = rule.template;
              _validateTemplate(t);
              switch (t.type) {
                case VoucherType.expense:
                  if (t.categoryAccountId != null &&
                      t.walletAccountId != null) {
                    await _expenseRepo.addExpense(
                      categoryAccountId: t.categoryAccountId!,
                      walletAccountId: t.walletAccountId!,
                      amountInCents: t.amountInCents,
                      date: currentRun,
                      narration: t.narration,
                      referenceNumber: t.referenceNumber,
                      receiptPhotoUrl: t.receiptPhotoUrl,
                      customId: deterministicId,
                    );
                    generatedCount++;
                  }
                  break;

                case VoucherType.income:
                  if (t.categoryAccountId != null &&
                      t.walletAccountId != null) {
                    await _expenseRepo.addIncome(
                      categoryAccountId: t.categoryAccountId!,
                      walletAccountId: t.walletAccountId!,
                      amountInCents: t.amountInCents,
                      date: currentRun,
                      narration: t.narration,
                      referenceNumber: t.referenceNumber,
                      receiptPhotoUrl: t.receiptPhotoUrl,
                      customId: deterministicId,
                    );
                    generatedCount++;
                  }
                  break;

                case VoucherType.transfer:
                  if (t.walletAccountId != null &&
                      t.toWalletAccountId != null) {
                    await _expenseRepo.addTransfer(
                      walletAccountId: t.walletAccountId!,
                      toWalletAccountId: t.toWalletAccountId!,
                      amountInCents: t.amountInCents,
                      date: currentRun,
                      narration: t.narration,
                      referenceNumber: t.referenceNumber,
                      customId: deterministicId,
                    );
                    generatedCount++;
                  }
                  break;

                default:
                  break;
              }
            } catch (e) {
              debugPrint(
                'Failed to post recurring transaction for rule ${rule.id}: $e',
              );
              failedRules.add(rule.id);
              break; // Leave the failed occurrence due for retry.
            }
          }

          currentRun = advanceDate(
            currentRun,
            rule.intervalType,
            rule.intervalCount,
          );
          iterations++;
        }

        if (rule.endDate != null && currentRun.isAfter(rule.endDate!)) {
          ruleActive = false;
        }
        final updatedRule = rule.copyWith(
          nextRunDate: currentRun,
          isActive: ruleActive,
          updatedAt: now,
        );

        if (currentRun == rule.nextRunDate && ruleActive == rule.isActive) {
          return;
        }
        final updated =
            await (_db.update(_db.expenseRecurringRules)..where(
                  (t) =>
                      t.id.equals(rule.id) &
                      t.profileId.equals(_currentCompanyId) &
                      t.isActive.equals(true) &
                      t.isDeleted.equals(false) &
                      t.nextRunDate.equals(ruleRow.nextRunDate) &
                      t.updatedAt.equals(ruleRow.updatedAt),
                ))
                .write(
                  ExpenseRecurringRulesCompanion(
                    nextRunDate: Value(currentRun),
                    isActive: Value(ruleActive),
                    updatedAt: Value(now),
                    syncStatus: const Value(SyncRecordStatus.pending),
                  ),
                );
        if (updated == 0) return;
        await enqueueMutation(
          db: _db,
          table: 'exp_recurring_rules',
          recordId: rule.id,
          type: 'UPDATE',
          fullRowMap: _outboxRow(updatedRule),
        );
      });
    }

    if (dueRules.isNotEmpty) _notifyUpdates();
    if (failedRules.isNotEmpty) {
      throw StateError(
        'Some automations could not run. Check their wallets and categories, then try again.',
      );
    }

    return generatedCount;
  }

  /// Advances [date] forward by [intervalCount] units of [intervalType].
  static DateTime advanceDate(
    DateTime date,
    RecurringIntervalType intervalType, [
    int intervalCount = 1,
  ]) {
    final count = intervalCount < 1 ? 1 : intervalCount;
    // Add calendar days so local schedules keep their time across DST changes.
    final buildDate = date.isUtc ? DateTime.utc : DateTime.new;
    DateTime atScheduledTime(int year, int month, int day) => buildDate(
      year,
      month,
      day,
      date.hour,
      date.minute,
      date.second,
      date.millisecond,
      date.microsecond,
    );

    switch (intervalType) {
      case RecurringIntervalType.daily:
        return atScheduledTime(date.year, date.month, date.day + count);

      case RecurringIntervalType.weekly:
        return atScheduledTime(date.year, date.month, date.day + 7 * count);

      case RecurringIntervalType.monthly:
        final nextMonth = date.month + count;
        final yearOffset = (nextMonth - 1) ~/ 12;
        final targetYear = date.year + yearOffset;
        final targetMonth = ((nextMonth - 1) % 12) + 1;
        final daysInTargetMonth = DateTime(targetYear, targetMonth + 1, 0).day;
        final targetDay = date.day > daysInTargetMonth
            ? daysInTargetMonth
            : date.day;
        return atScheduledTime(targetYear, targetMonth, targetDay);

      case RecurringIntervalType.yearly:
        final targetYear = date.year + count;
        final isLeapTarget =
            (targetYear % 4 == 0 && targetYear % 100 != 0) ||
            (targetYear % 400 == 0);
        final targetDay = (date.month == 2 && date.day == 29 && !isLeapTarget)
            ? 28
            : date.day;
        return atScheduledTime(targetYear, date.month, targetDay);
    }
  }

  /// Returns the first scheduled occurrence strictly after [after],
  /// advancing from [scheduled] in steps of [intervalCount] [intervalType].
  /// Used when resuming a paused automation so missed occurrences during the
  /// pause are skipped and never backfilled.
  static DateTime nextScheduledAfter(
    DateTime scheduled,
    DateTime after,
    RecurringIntervalType intervalType, [
    int intervalCount = 1,
  ]) {
    if (scheduled.isAfter(after)) return scheduled;
    final count = intervalCount < 1 ? 1 : intervalCount;
    var next = scheduled;
    if (intervalType == RecurringIntervalType.daily ||
        intervalType == RecurringIntervalType.weekly) {
      final stepDays =
          intervalType == RecurringIntervalType.daily ? count : 7 * count;
      final scheduledDay = DateTime.utc(next.year, next.month, next.day);
      final afterDay = DateTime.utc(after.year, after.month, after.day);
      final diffDays = afterDay.difference(scheduledDay).inDays;
      if (diffDays > stepDays) {
        final jumps = (diffDays ~/ stepDays) - 1;
        final buildDate = next.isUtc ? DateTime.utc : DateTime.new;
        next = buildDate(
          next.year,
          next.month,
          next.day + jumps * stepDays,
          next.hour,
          next.minute,
          next.second,
          next.millisecond,
          next.microsecond,
        );
      }
    }
    while (!next.isAfter(after)) {
      next = advanceDate(next, intervalType, count);
    }
    return next;
  }

  // ==========================================
  // CRUD OPERATIONS FOR RECURRING RULES
  // ==========================================

  Future<RecurringRuleModel> createRule({
    required RecurringTemplate template,
    RecurringIntervalType? intervalType,
    RecurringIntervalType? interval,
    int intervalCount = 1,
    required DateTime nextRunDate,
    DateTime? endDate,
  }) async {
    await _ensureRecurringEnabled();
    AccessControlService.verifyPermission(
      _currentRole,
      UserAction.createExpense,
    );

    final effectiveInterval =
        intervalType ?? interval ?? RecurringIntervalType.monthly;
    _validateTemplate(template);
    if (intervalCount < 1) {
      throw ArgumentError('Interval count must be positive.');
    }
    if (endDate != null && endDate.isBefore(nextRunDate)) {
      throw ArgumentError('End date must be on or after the first run.');
    }
    final ruleId = _uuid.v4();
    final now = DateTime.now();

    final companion = ExpenseRecurringRulesCompanion.insert(
      id: ruleId,
      profileId: _currentCompanyId,
      templateJson: template.toJson(),
      intervalType: effectiveInterval.name,
      intervalCount: Value(intervalCount),
      nextRunDate: nextRunDate,
      endDate: Value(endDate),
      isActive: const Value(true),
      createdAt: Value(now),
      updatedAt: Value(now),
      isDeleted: const Value(false),
      syncStatus: const Value(SyncRecordStatus.pending),
    );

    final model = RecurringRuleModel(
      id: ruleId,
      companyId: _currentCompanyId,
      template: template,
      intervalType: effectiveInterval,
      intervalCount: intervalCount,
      nextRunDate: nextRunDate,
      endDate: endDate,
      isActive: true,
      createdAt: now,
      updatedAt: now,
      isDeleted: false,
      syncStatus: SyncRecordStatus.pending,
    );

    await _db.transaction(() async {
      await _db
          .into(_db.expenseRecurringRules)
          .insertOnConflictUpdate(companion);

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'recurring_rule',
        entityId: ruleId,
        action: AuditAction.insert,
        newState: model.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_recurring_rules',
        recordId: ruleId,
        type: 'INSERT',
        fullRowMap: _outboxRow(model),
      );
    });

    _notifyUpdates();
    return model;
  }

  Future<RecurringRuleModel> updateRule({
    RecurringRuleModel? rule,
    String? id,
    RecurringTemplate? template,
    RecurringIntervalType? intervalType,
    RecurringIntervalType? interval,
    int? intervalCount,
    DateTime? nextRunDate,
    DateTime? endDate,
    bool? isActive,
    DateTime? now,
  }) async {
    final effectiveId = id ?? rule?.id;
    if (effectiveId == null) throw ArgumentError('Rule id is required');
    final effectiveTemplate = template ?? rule?.template;
    final effectiveInterval = intervalType ?? interval ?? rule?.intervalType;
    final effectiveCount = intervalCount ?? rule?.intervalCount;
    final effectiveNextRun = nextRunDate ?? rule?.nextRunDate;
    final effectiveEndDate = endDate ?? rule?.endDate;
    final effectiveActive = isActive ?? rule?.isActive;

    await _ensureRecurringEnabled();
    AccessControlService.verifyPermission(_currentRole, UserAction.editExpense);

    final updated = await _db.transaction(() async {
      final existing = await getRuleById(effectiveId);
      final effectiveNow = now ?? DateTime.now();

      var next = existing.copyWith(
        template: effectiveTemplate,
        intervalType: effectiveInterval,
        intervalCount: effectiveCount,
        nextRunDate: effectiveNextRun,
        endDate: effectiveEndDate,
        isActive: effectiveActive,
        updatedAt: effectiveNow,
      );

      _validateTemplate(next.template);
      if (next.intervalCount < 1) {
        throw ArgumentError('Interval count must be positive.');
      }

      // When resuming a paused automation without explicitly setting a new
      // next run date, skip any occurrences that elapsed while paused.
      final explicitNextRunChange =
          (nextRunDate != null && nextRunDate != existing.nextRunDate) ||
          (rule != null && rule.nextRunDate != existing.nextRunDate);
      if (!existing.isActive && next.isActive && !explicitNextRunChange) {
        final resumedNextRun = nextScheduledAfter(
          next.nextRunDate,
          effectiveNow,
          next.intervalType,
          next.intervalCount,
        );
        final pastEndDate =
            next.endDate != null && resumedNextRun.isAfter(next.endDate!);
        next = next.copyWith(
          nextRunDate: resumedNextRun,
          isActive: !pastEndDate,
        );
      }

      await (_db.update(_db.expenseRecurringRules)..where(
            (t) =>
                t.id.equals(effectiveId) &
                t.profileId.equals(_currentCompanyId),
          ))
          .write(
            ExpenseRecurringRulesCompanion(
              templateJson: Value(next.template.toJson()),
              intervalType: Value(next.intervalType.name),
              intervalCount: Value(next.intervalCount),
              nextRunDate: Value(next.nextRunDate),
              endDate: Value(next.endDate),
              isActive: Value(next.isActive),
              updatedAt: Value(effectiveNow),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'recurring_rule',
        entityId: effectiveId,
        action: AuditAction.update,
        oldState: existing.toMap(),
        newState: next.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_recurring_rules',
        recordId: effectiveId,
        type: 'UPDATE',
        fullRowMap: _outboxRow(next),
      );

      return next;
    });

    _notifyUpdates();
    return updated;
  }

  Future<void> toggleRuleActive(
    String id,
    bool isActive, {
    DateTime? now,
  }) async {
    await updateRule(id: id, isActive: isActive, now: now);
  }

  Future<bool> deleteRule(String id) async {
    await _ensureRecurringEnabled();
    AccessControlService.verifyPermission(_currentRole, UserAction.editExpense);

    await _db.transaction(() async {
      final existing = await getRuleById(id);
      final now = DateTime.now();

      final updated = existing.copyWith(
        isDeleted: true,
        isActive: false,
        updatedAt: now,
      );

      await (_db.update(_db.expenseRecurringRules)..where(
            (t) => t.id.equals(id) & t.profileId.equals(_currentCompanyId),
          ))
          .write(
            ExpenseRecurringRulesCompanion(
              isDeleted: const Value(true),
              isActive: const Value(false),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      await _auditService.recordLog(
        companyId: _currentCompanyId,
        userId: _currentUserId,
        entityType: 'recurring_rule',
        entityId: id,
        action: AuditAction.delete,
        oldState: existing.toMap(),
        newState: updated.toMap(),
      );

      await enqueueMutation(
        db: _db,
        table: 'exp_recurring_rules',
        recordId: id,
        type: 'UPDATE',
        fullRowMap: _outboxRow(updated),
      );
    });

    _notifyUpdates();
    return true;
  }

  Future<RecurringRuleModel> getRuleById(String id) async {
    await _ensureRecurringEnabled();
    final row =
        await (_db.select(_db.expenseRecurringRules)..where(
              (t) =>
                  t.id.equals(id) &
                  t.profileId.equals(_currentCompanyId) &
                  t.isDeleted.equals(false),
            ))
            .getSingleOrNull();

    if (row == null) {
      throw StateError('Automation not found.');
    }
    return _ruleFromRow(row);
  }

  Future<List<RecurringRuleModel>> getRules({
    bool includeInactive = true,
  }) async {
    await _ensureRecurringEnabled();
    final query = _db.select(_db.expenseRecurringRules)
      ..where(
        (t) =>
            t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.nextRunDate)]);

    if (!includeInactive) {
      query.where((t) => t.isActive.equals(true));
    }

    final rows = await query.get();
    return rows.map(_ruleFromRow).toList();
  }

  Stream<List<RecurringRuleModel>> watchRules({bool includeInactive = true}) {
    final query = _db.select(_db.expenseRecurringRules)
      ..where(
        (t) =>
            t.profileId.equals(_currentCompanyId) & t.isDeleted.equals(false),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.nextRunDate)]);

    if (!includeInactive) {
      query.where((t) => t.isActive.equals(true));
    }

    return query.watch().map((rows) => rows.map(_ruleFromRow).toList());
  }

  static void _validateTemplate(RecurringTemplate template) {
    if (template.amountInCents <= 0) {
      throw ArgumentError('Amount must be positive.');
    }
    if (template.walletAccountId == null || template.walletAccountId!.isEmpty) {
      throw ArgumentError('Select a wallet.');
    }
    switch (template.type) {
      case VoucherType.expense:
      case VoucherType.income:
        if (template.categoryAccountId == null ||
            template.categoryAccountId!.isEmpty) {
          throw ArgumentError('Select a category.');
        }
        break;
      case VoucherType.transfer:
        if (template.toWalletAccountId == null ||
            template.toWalletAccountId!.isEmpty ||
            template.toWalletAccountId == template.walletAccountId) {
          throw ArgumentError('Select a different destination wallet.');
        }
        break;
      default:
        throw ArgumentError('Unsupported recurring transaction type.');
    }
  }

  Map<String, dynamic> _outboxRow(RecurringRuleModel model) {
    return {
      'id': model.id,
      'profile_id': model.companyId,
      'template_json': model.template.toJson(),
      'interval_type': model.intervalType.name,
      'interval_count': model.intervalCount,
      'next_run_date': encodeTime(model.nextRunDate),
      'end_date': model.endDate != null ? encodeTime(model.endDate!) : null,
      'is_active': model.isActive,
      'created_at': encodeTime(model.createdAt),
      'updated_at': encodeTime(model.updatedAt),
      'is_deleted': model.isDeleted,
    };
  }

  RecurringRuleModel _ruleFromRow(ExpenseRecurringRuleTableData r) {
    return RecurringRuleModel(
      id: r.id,
      companyId: r.profileId,
      template: RecurringTemplate.fromJson(r.templateJson),
      intervalType: RecurringIntervalType.fromString(r.intervalType),
      intervalCount: r.intervalCount,
      nextRunDate: r.nextRunDate,
      endDate: r.endDate,
      isActive: r.isActive,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      isDeleted: r.isDeleted,
      syncStatus: r.syncStatus,
    );
  }
}
