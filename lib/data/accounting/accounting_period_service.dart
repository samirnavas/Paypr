import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../local/audit_service.dart';
import '../local/database.dart';
import '../models/accounting_period_model.dart';
import '../models/audit_log_model.dart';
import '../models/rbac_model.dart';
import '../security/access_control_service.dart';

/// Manages financial periods and enforces closed/locked-period posting rules.
class AccountingPeriodService {
  final AppDatabase _db;
  final AuditService _auditService;
  final Uuid _uuid = const Uuid();

  AccountingPeriodService(this._db, [AuditService? auditService])
      : _auditService = auditService ?? AuditService(_db);

  Future<List<AccountingPeriod>> listPeriods(String companyId) async {
    final rows = await (_db.select(_db.accountingPeriods)
          ..where((t) => t.companyId.equals(companyId) & t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.desc(t.startDate)]))
        .get();
    return rows.map(_fromRow).toList();
  }

  /// Ensures [date] is not inside a closed/locked period or on/before `booksLockedBefore`.
  Future<void> assertDateEditable(String companyId, DateTime date) async {
    final normalized = DateTime(date.year, date.month, date.day);

    final company = await (_db.select(_db.companies)
          ..where((t) => t.id.equals(companyId)))
        .getSingleOrNull();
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

    final periods = await (_db.select(_db.accountingPeriods)
          ..where((t) => t.companyId.equals(companyId) & t.isDeleted.equals(false)))
        .get();

    for (final row in periods) {
      final period = _fromRow(row);
      if (period.containsDate(date) && period.status.blocksPosting) {
        throw ClosedPeriodException(
          'Accounting period "${period.name}" is ${period.status.name} and cannot be modified.',
          transactionDate: date,
          periodName: period.name,
        );
      }
    }
  }

  Future<AccountingPeriod> createPeriod({
    required String companyId,
    required String name,
    required DateTime startDate,
    required DateTime endDate,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.editCompanySettings);

    final cleanName = name.trim();
    if (cleanName.isEmpty) {
      throw ArgumentError('Period name cannot be empty.');
    }
    final start = DateTime(startDate.year, startDate.month, startDate.day);
    final end = DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59);
    if (end.isBefore(start)) {
      throw ArgumentError('Period end date must be on or after start date.');
    }

    final now = DateTime.now();
    final id = _uuid.v4();
    await _db.transaction(() async {
      await _db.into(_db.accountingPeriods).insert(
            AccountingPeriodsCompanion.insert(
              id: id,
              companyId: companyId,
              name: cleanName,
              startDate: start,
              endDate: end,
              status: const Value('open'),
              createdBy: Value(actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(now),
              updatedAt: Value(now),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      await _auditService.recordLog(
        companyId: companyId,
        userId: actorUserId,
        entityType: 'accounting_period',
        entityId: id,
        action: AuditAction.insert,
        newState: {
          'name': cleanName,
          'startDate': start.toIso8601String(),
          'endDate': end.toIso8601String(),
          'status': 'open',
        },
      );
    });

    return AccountingPeriod(
      id: id,
      companyId: companyId,
      name: cleanName,
      startDate: start,
      endDate: end,
      status: AccountingPeriodStatus.open,
      createdBy: actorUserId,
      modifiedBy: actorUserId,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Generates an annual financial year period (e.g. FY 2026-27) if missing.
  Future<AccountingPeriod> generateFiscalYearPeriod({
    required String companyId,
    required int startYear,
    required int financialYearStartMonth,
    required Role actorRole,
    required String actorUserId,
  }) async {
    final startMonth = financialYearStartMonth.clamp(1, 12);
    final start = DateTime(startYear, startMonth, 1);
    final end = startMonth == 1
        ? DateTime(startYear, 12, 31)
        : DateTime(startYear + 1, startMonth, 0);
    final name = startMonth == 1
        ? 'FY $startYear'
        : 'FY $startYear-${((startYear + 1) % 100).toString().padLeft(2, '0')}';

    return createPeriod(
      companyId: companyId,
      name: name,
      startDate: start,
      endDate: end,
      actorRole: actorRole,
      actorUserId: actorUserId,
    );
  }

  Future<AccountingPeriod> updatePeriodStatus({
    required String periodId,
    required AccountingPeriodStatus newStatus,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.editCompanySettings);

    final row = await (_db.select(_db.accountingPeriods)
          ..where((t) => t.id.equals(periodId) & t.isDeleted.equals(false)))
        .getSingleOrNull();
    if (row == null) {
      throw StateError('Accounting period not found.');
    }
    final currentStatus = AccountingPeriodStatus.fromName(row.status);
    if (currentStatus == AccountingPeriodStatus.locked &&
        newStatus != AccountingPeriodStatus.locked) {
      throw StateError('Locked accounting periods cannot be reopened.');
    }

    final now = DateTime.now();
    final isClosingOrLocking = newStatus != AccountingPeriodStatus.open;

    await _db.transaction(() async {
      await (_db.update(_db.accountingPeriods)
            ..where((t) => t.id.equals(periodId)))
          .write(
        AccountingPeriodsCompanion(
          status: Value(newStatus.name),
          closedBy: Value(isClosingOrLocking ? actorUserId : null),
          closedAt: Value(isClosingOrLocking ? now : null),
          modifiedBy: Value(actorUserId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );
      await _auditService.recordLog(
        companyId: row.companyId,
        userId: actorUserId,
        entityType: 'accounting_period',
        entityId: periodId,
        action: AuditAction.update,
        oldState: {'status': row.status},
        newState: {'status': newStatus.name},
      );
    });

    return _fromRow(row).copyWith(
      status: newStatus,
      closedBy: isClosingOrLocking ? actorUserId : null,
      closedAt: isClosingOrLocking ? now : null,
      modifiedBy: actorUserId,
      updatedAt: now,
    );
  }

  Future<void> setBooksLockedBefore({
    required String companyId,
    required DateTime? lockDate,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.editCompanySettings);
    final now = DateTime.now();
    final normalized = lockDate != null
        ? DateTime(lockDate.year, lockDate.month, lockDate.day)
        : null;

    await _db.transaction(() async {
      final existing = await (_db.select(_db.companies)
            ..where((t) => t.id.equals(companyId)))
          .getSingleOrNull();
      if (existing == null) {
        throw StateError('Company not found.');
      }

      await (_db.update(_db.companies)..where((t) => t.id.equals(companyId)))
          .write(
        CompaniesCompanion(
          booksLockedBefore: Value(normalized),
          modifiedBy: Value(actorUserId),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      await _auditService.recordLog(
        companyId: companyId,
        userId: actorUserId,
        entityType: 'company',
        entityId: companyId,
        action: AuditAction.update,
        oldState: {
          'booksLockedBefore': existing.booksLockedBefore?.toIso8601String(),
        },
        newState: {
          'booksLockedBefore': normalized?.toIso8601String(),
        },
      );
    });
  }

  AccountingPeriod _fromRow(AccountingPeriodTableData r) => AccountingPeriod(
        id: r.id,
        companyId: r.companyId,
        name: r.name,
        startDate: r.startDate,
        endDate: r.endDate,
        status: AccountingPeriodStatus.fromName(r.status),
        closedBy: r.closedBy,
        closedAt: r.closedAt,
        createdBy: r.createdBy,
        modifiedBy: r.modifiedBy,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
        isDeleted: r.isDeleted,
      );
}
