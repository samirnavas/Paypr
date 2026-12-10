import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/network/sync_codec.dart';
import '../../core/utils/currency_formatter.dart';
import '../models/audit_log_model.dart';
import '../models/rbac_model.dart';
import '../security/access_control_service.dart';
import 'audit_service.dart';
import 'database.dart';

class BackupValidationResult {
  final bool isValid;
  final List<String> errors;
  final List<String> warnings;
  final int workspaceCount;
  final Map<String, int> entityCounts;

  const BackupValidationResult({
    required this.isValid,
    required this.errors,
    required this.warnings,
    required this.workspaceCount,
    required this.entityCounts,
  });
}

class BackupRestoreResult {
  final List<String> restoredWorkspaceIds;
  final int restoredEntityCount;
  final int restoredAttachmentCount;

  const BackupRestoreResult({
    required this.restoredWorkspaceIds,
    required this.restoredEntityCount,
    required this.restoredAttachmentCount,
  });
}

/// Validates and restores workspace-scoped JSON backups (`format_version: 1`).
class WorkspaceBackupService {
  final AppDatabase _db;
  final AuditService _auditService;

  WorkspaceBackupService(this._db, [AuditService? auditService])
      : _auditService = auditService ?? AuditService(_db);

  static const _ledgerOnlyTables = [
    'accounts',
    'parties',
    'inventory_items',
    'vouchers',
    'journals',
    'journal_lines',
    'ledger_entries',
    'stock_ledger',
    'accounting_periods',
    'bank_statements',
    'bank_statement_lines',
  ];

  static const _expenseOnlyTables = [
    'expense_wallets',
    'expense_categories',
    'expense_transactions',
    'expense_budgets',
    'expense_recurring_rules',
    'expense_attachments',
  ];

  BackupValidationResult validateBackupJson(
    String rawJson, {
    String? expectedWorkspaceId,
    String? expectedWorkspaceType,
  }) {
    final errors = <String>[];
    final warnings = <String>[];
    final counts = <String, int>{};

    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (e) {
      return BackupValidationResult(
        isValid: false,
        errors: ['Invalid JSON syntax: $e'],
        warnings: const [],
        workspaceCount: 0,
        entityCounts: const {},
      );
    }

    if (decoded is! Map<String, dynamic>) {
      return const BackupValidationResult(
        isValid: false,
        errors: ['Backup root must be a JSON object.'],
        warnings: [],
        workspaceCount: 0,
        entityCounts: {},
      );
    }

    if (decoded['format_version'] != 1) {
      errors.add('Unsupported backup format_version: ${decoded['format_version']}.');
    }

    final workspaces = decoded['workspaces'];
    if (workspaces is! List || workspaces.isEmpty) {
      errors.add('Backup contains no workspaces.');
      return BackupValidationResult(
        isValid: false,
        errors: errors,
        warnings: warnings,
        workspaceCount: 0,
        entityCounts: counts,
      );
    }

    for (int i = 0; i < workspaces.length; i++) {
      final ws = workspaces[i];
      if (ws is! Map<String, dynamic>) {
        errors.add('Workspace entry #$i is not an object.');
        continue;
      }

      final wsId = ws['id']?.toString() ?? '';
      final wsName = ws['name']?.toString() ?? '';
      final wsType = ws['type']?.toString() ?? '';

      if (wsId.isEmpty || wsName.isEmpty) {
        errors.add('Workspace #$i is missing required id or name.');
      }
      if (expectedWorkspaceId != null && wsId != expectedWorkspaceId) {
        errors.add(
          'Workspace scope mismatch: expected "$expectedWorkspaceId", got "$wsId".',
        );
      }
      if (wsType != 'expense' && wsType != 'ledger') {
        errors.add('Workspace "$wsId" has invalid type "$wsType".');
      }
      if (expectedWorkspaceType != null && wsType != expectedWorkspaceType) {
        errors.add(
          'Workspace type mismatch for "$wsId": expected "$expectedWorkspaceType", got "$wsType".',
        );
      }

      final records = ws['device_records'];
      if (records is! Map<String, dynamic>) {
        errors.add('Workspace "$wsId" is missing device_records.');
        continue;
      }

      // Tally entity counts
      for (final entry in records.entries) {
        if (entry.value is List) {
          final list = entry.value as List;
          counts[entry.key] = (counts[entry.key] ?? 0) + list.length;
        }
      }

      // Domain boundary validation
      if (wsType == 'expense') {
        for (final table in _ledgerOnlyTables) {
          final list = records[table];
          if (list is List && list.isNotEmpty) {
            errors.add(
              'Domain boundary violation: expense workspace "$wsId" contains ${list.length} "$table" record(s).',
            );
          }
        }
      } else if (wsType == 'ledger') {
        for (final table in _expenseOnlyTables) {
          final list = records[table];
          if (list is List && list.isNotEmpty) {
            errors.add(
              'Domain boundary violation: ledger workspace "$wsId" contains ${list.length} "$table" record(s).',
            );
          }
        }
      }

      // Validate currency code on companies/profiles
      final companies = (records['companies'] as List?) ?? const [];
      for (final c in companies) {
        if (c is Map<String, dynamic>) {
          final code = (c['currency_code'] ?? c['currencyCode'])?.toString();
          if (code != null && !CurrencyFormatter.workspaceCurrencies.containsKey(code)) {
            warnings.add('Workspace "$wsId" uses non-standard currency "$code".');
          }
        }
      }

      // Validate double-entry balance and referential integrity for ledger
      final journals = (records['journals'] as List?) ?? const [];
      final journalLines = (records['journal_lines'] as List?) ?? const [];
      final accounts = (records['accounts'] as List?) ?? const [];

      final journalIds = <String>{
        for (final j in journals)
          if (j is Map && j['id'] != null) j['id'].toString(),
      };
      final accountIds = <String>{
        for (final a in accounts)
          if (a is Map && a['id'] != null) a['id'].toString(),
      };

      final debitByJournal = <String, int>{};
      final creditByJournal = <String, int>{};
      for (final l in journalLines) {
        if (l is! Map) continue;
        final jId = (l['journal_id'] ?? l['journalId'])?.toString() ?? '';
        final aId = (l['account_id'] ?? l['accountId'])?.toString() ?? '';
        final isDeleted = l['is_deleted'] == true || l['is_deleted'] == 1;
        if (isDeleted) continue;

        if (journalIds.isNotEmpty && !journalIds.contains(jId)) {
          errors.add('Orphaned journal line references missing journal "$jId".');
        }
        if (accountIds.isNotEmpty && !accountIds.contains(aId)) {
          errors.add('Orphaned journal line references missing account "$aId".');
        }
        debitByJournal[jId] = (debitByJournal[jId] ?? 0) +
            ((l['debit_in_cents'] ?? l['debitInCents'] ?? 0) as num).toInt();
        creditByJournal[jId] = (creditByJournal[jId] ?? 0) +
            ((l['credit_in_cents'] ?? l['creditInCents'] ?? 0) as num).toInt();
      }

      for (final j in journals) {
        if (j is! Map) continue;
        final jId = j['id']?.toString() ?? '';
        final status = j['status']?.toString() ?? 'posted';
        final isDeleted = j['is_deleted'] == true || j['is_deleted'] == 1;
        if (isDeleted || status != 'posted') continue;
        final dr = debitByJournal[jId] ?? 0;
        final cr = creditByJournal[jId] ?? 0;
        if (dr != cr) {
          errors.add(
            'Unbalanced journal "$jId": debit ($dr) != credit ($cr).',
          );
        }
      }
    }

    return BackupValidationResult(
      isValid: errors.isEmpty,
      errors: errors,
      warnings: warnings,
      workspaceCount: workspaces.length,
      entityCounts: counts,
    );
  }

  Future<BackupRestoreResult> restoreWorkspaceBackup(
    String rawJson, {
    required Role actorRole,
    required String actorUserId,
    String? targetWorkspaceId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.editCompanySettings);

    final validation = validateBackupJson(
      rawJson,
      expectedWorkspaceId: targetWorkspaceId,
    );
    if (!validation.isValid) {
      throw FormatException(
        'Backup validation failed:\n${validation.errors.join('\n')}',
      );
    }

    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final workspaces = decoded['workspaces'] as List<dynamic>;
    final restoredIds = <String>[];
    int totalEntities = 0;
    int totalAttachments = 0;

    await _db.transaction(() async {
      for (final rawWs in workspaces) {
        final ws = rawWs as Map<String, dynamic>;
        final wsId = ws['id'].toString();
        final wsName = ws['name'].toString();
        final wsType = ws['type'].toString();
        final records = ws['device_records'] as Map<String, dynamic>;

        // 1. Restore Profile & Company headers
        final profiles = (records['profiles'] as List?) ?? const [];
        if (profiles.isNotEmpty) {
          for (final p in profiles.cast<Map<String, dynamic>>()) {
            await _db.into(_db.profiles).insertOnConflictUpdate(
                  ProfilesCompanion.insert(
                    id: p['id'].toString(),
                    ownerId: Value(actorUserId == 'usr_default' ? null : actorUserId),
                    name: (p['name'] ?? wsName).toString(),
                    profileType: Value((p['profile_type'] ?? wsType).toString()),
                    currencyCode: Value((p['currency_code'] ?? 'INR').toString()),
                    isActive: Value(_bool(p['is_active'], defaultVal: true)),
                    createdAt: Value(decodeTime(p['created_at'])),
                    updatedAt: Value(DateTime.now()),
                    isDeleted: Value(_bool(p['is_deleted'])),
                    syncStatus: const Value(SyncRecordStatus.pending),
                  ),
                );
            totalEntities++;
          }
        } else {
          await _db.into(_db.profiles).insertOnConflictUpdate(
                ProfilesCompanion.insert(
                  id: wsId,
                  ownerId: Value(actorUserId == 'usr_default' ? null : actorUserId),
                  name: wsName,
                  profileType: Value(wsType),
                  syncStatus: const Value(SyncRecordStatus.pending),
                ),
              );
        }

        final companies = (records['companies'] as List?) ?? const [];
        for (final c in companies.cast<Map<String, dynamic>>()) {
          await _db.into(_db.companies).insertOnConflictUpdate(
                CompaniesCompanion.insert(
                  id: c['id'].toString(),
                  profileId: Value((c['profile_id'] ?? wsId).toString()),
                  name: (c['name'] ?? wsName).toString(),
                  legalName: (c['legal_name'] ?? c['name'] ?? wsName).toString(),
                  gstin: Value(c['gstin'] as String?),
                  stateCode: Value(c['state_code'] as String?),
                  dealerType: Value((c['dealer_type'] ?? 'regular').toString()),
                  currencyCode: Value((c['currency_code'] ?? 'INR').toString()),
                  address: Value(c['address'] as String?),
                  email: Value(c['email'] as String?),
                  phoneNumber: Value(c['phone_number'] as String?),
                  bankName: Value(c['bank_name'] as String?),
                  bankAccountNumber: Value(c['bank_account_number'] as String?),
                  bankIfsc: Value(c['bank_ifsc'] as String?),
                  upiId: Value(c['upi_id'] as String?),
                  mode: Value((c['mode'] ?? wsType).toString()),
                  ownerId: Value(actorUserId == 'usr_default' ? null : actorUserId),
                  financialYearStartMonth: Value(
                    ((c['financial_year_start_month'] as num?)?.toInt() ?? 4).clamp(1, 12),
                  ),
                  dateFormat: Value((c['date_format'] ?? 'dd/MM/yyyy').toString()),
                  numberFormat: Value((c['number_format'] ?? 'auto').toString()),
                  voucherNumberingJson: Value(c['voucher_numbering_json'] as String?),
                  createdBy: Value(c['created_by'] as String? ?? actorUserId),
                  modifiedBy: Value(actorUserId),
                  createdAt: Value(decodeTime(c['created_at'])),
                  updatedAt: Value(DateTime.now()),
                  isDeleted: Value(_bool(c['is_deleted'])),
                  syncStatus: const Value(SyncRecordStatus.pending),
                ),
              );
          totalEntities++;
        }

        if (wsType == 'ledger') {
          totalEntities += await _restoreLedgerRecords(records, actorUserId);
        } else {
          totalEntities += await _restoreExpenseRecords(records, actorUserId);
        }

        // Count embedded receipt attachments (restored on demand / sync)
        final attachments = ws['attachments_base64'];
        if (attachments is Map<String, dynamic>) {
          for (final entry in attachments.entries) {
            final b64 = entry.value?.toString();
            if (b64 != null && b64.isNotEmpty) {
              try {
                base64Decode(b64);
                totalAttachments++;
              } catch (_) {}
            }
          }
        }

        await _auditService.recordLog(
          companyId: wsId,
          userId: actorUserId,
          entityType: 'workspace_backup',
          entityId: wsId,
          action: AuditAction.insert,
          newState: {
            'restoredEntityCount': totalEntities,
            'restoredAttachmentCount': totalAttachments,
          },
        );
        restoredIds.add(wsId);
      }
    });

    return BackupRestoreResult(
      restoredWorkspaceIds: restoredIds,
      restoredEntityCount: totalEntities,
      restoredAttachmentCount: totalAttachments,
    );
  }

  Future<int> _restoreLedgerRecords(
    Map<String, dynamic> records,
    String actorUserId,
  ) async {
    int count = 0;
    for (final a in ((records['accounts'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.accounts).insertOnConflictUpdate(
            AccountsCompanion.insert(
              id: a['id'].toString(),
              companyId: Value((a['company_id'] ?? 'cmp_default').toString()),
              code: (a['code'] ?? '').toString(),
              name: (a['name'] ?? '').toString(),
              type: (a['type'] ?? 'asset').toString(),
              kind: Value((a['kind'] ?? 'system').toString()),
              isSystem: Value(_bool(a['is_system'])),
              isActive: Value(_bool(a['is_active'], defaultVal: true)),
              currentBalanceInCents:
                  Value((a['current_balance_in_cents'] as num?)?.toInt() ?? 0),
              createdBy: Value(a['created_by'] as String? ?? actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(decodeTime(a['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(a['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }

    for (final v in ((records['vouchers'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.vouchers).insertOnConflictUpdate(
            VouchersCompanion.insert(
              id: v['id'].toString(),
              companyId: Value((v['company_id'] ?? 'cmp_default').toString()),
              voucherNumber: (v['voucher_number'] ?? '').toString(),
              type: (v['type'] ?? 'sales').toString(),
              date: decodeTime(v['date']),
              partyId: Value(v['party_id'] as String?),
              partyName: Value(v['party_name'] as String?),
              status: Value((v['status'] ?? 'posted').toString()),
              paymentMode: Value((v['payment_mode'] ?? 'cash').toString()),
              subtotalInCents: Value((v['subtotal_in_cents'] as num?)?.toInt() ?? 0),
              taxInCents: Value((v['tax_in_cents'] as num?)?.toInt() ?? 0),
              discountInCents: Value((v['discount_in_cents'] as num?)?.toInt() ?? 0),
              totalAmountInCents:
                  Value((v['total_amount_in_cents'] as num?)?.toInt() ?? 0),
              narration: Value(v['narration'] as String?),
              itemsJson: Value(v['items_json'] as String?),
              createdBy: Value(v['created_by'] as String? ?? actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(decodeTime(v['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(v['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }

    for (final j in ((records['journals'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.journals).insertOnConflictUpdate(
            JournalsCompanion.insert(
              id: j['id'].toString(),
              companyId: Value((j['company_id'] ?? 'cmp_default').toString()),
              journalNumber: (j['journal_number'] ?? '').toString(),
              voucherId: Value(j['voucher_id'] as String?),
              date: decodeTime(j['date']),
              narration: Value(j['narration'] as String?),
              totalAmountInCents:
                  Value((j['total_amount_in_cents'] as num?)?.toInt() ?? 0),
              status: Value((j['status'] ?? 'posted').toString()),
              createdBy: Value(j['created_by'] as String? ?? actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(decodeTime(j['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(j['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }

    for (final l in ((records['journal_lines'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.journalLines).insertOnConflictUpdate(
            JournalLinesCompanion.insert(
              id: l['id'].toString(),
              companyId: Value((l['company_id'] ?? 'cmp_default').toString()),
              journalId: l['journal_id'].toString(),
              accountId: l['account_id'].toString(),
              partyId: Value(l['party_id'] as String?),
              debitInCents: Value((l['debit_in_cents'] as num?)?.toInt() ?? 0),
              creditInCents: Value((l['credit_in_cents'] as num?)?.toInt() ?? 0),
              narration: Value(l['narration'] as String?),
              createdAt: Value(decodeTime(l['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(l['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }
    return count;
  }

  Future<int> _restoreExpenseRecords(
    Map<String, dynamic> records,
    String actorUserId,
  ) async {
    int count = 0;
    for (final w in ((records['expense_wallets'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.expenseWallets).insertOnConflictUpdate(
            ExpenseWalletsCompanion.insert(
              id: w['id'].toString(),
              profileId: w['profile_id'].toString(),
              name: (w['name'] ?? 'Wallet').toString(),
              walletType: Value((w['wallet_type'] ?? 'cash').toString()),
              startingBalanceInCents:
                  Value((w['starting_balance_in_cents'] as num?)?.toInt() ?? 0),
              currentBalanceInCents:
                  Value((w['current_balance_in_cents'] as num?)?.toInt() ?? 0),
              createdAt: Value(decodeTime(w['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(w['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }
    for (final c in ((records['expense_categories'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.expenseCategories).insertOnConflictUpdate(
            ExpenseCategoriesCompanion.insert(
              id: c['id'].toString(),
              profileId: c['profile_id'].toString(),
              name: (c['name'] ?? 'Category').toString(),
              categoryType: Value((c['category_type'] ?? 'expense').toString()),
              isSystem: Value(_bool(c['is_system'])),
              createdAt: Value(decodeTime(c['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(c['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }
    for (final t in ((records['expense_transactions'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      await _db.into(_db.expenseTransactions).insertOnConflictUpdate(
            ExpenseTransactionsCompanion.insert(
              id: t['id'].toString(),
              profileId: t['profile_id'].toString(),
              transactionType: (t['transaction_type'] ?? 'expense').toString(),
              amountInCents: (t['amount_in_cents'] as num).toInt(),
              walletId: t['wallet_id'].toString(),
              toWalletId: Value(t['to_wallet_id'] as String?),
              categoryId: Value(t['category_id'] as String?),
              transactionDate: decodeTime(t['transaction_date']),
              note: Value(t['note'] as String?),
              referenceNumber: Value(t['reference_number'] as String?),
              receiptPhotoUrl: Value(t['receipt_photo_url'] as String?),
              createdBy: Value(t['created_by'] as String? ?? actorUserId),
              modifiedBy: Value(actorUserId),
              createdAt: Value(decodeTime(t['created_at'])),
              updatedAt: Value(DateTime.now()),
              isDeleted: Value(_bool(t['is_deleted'])),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      count++;
    }
    return count;
  }

  bool _bool(dynamic value, {bool defaultVal = false}) {
    if (value == null) return defaultVal;
    if (value is bool) return value;
    if (value is num) return value != 0;
    return value.toString().toLowerCase() == 'true';
  }
}
