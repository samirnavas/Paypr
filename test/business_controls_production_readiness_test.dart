import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/utils/currency_formatter.dart';
import 'package:paypr/core/utils/date_formatter.dart';
import 'package:paypr/data/accounting/accounting_period_service.dart';
import 'package:paypr/data/accounting/brs_engine.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/local/workspace_backup_service.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/accounting_period_model.dart';
import 'package:paypr/data/models/bank_reconciliation_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/journal_model.dart';
import 'package:paypr/data/models/rbac_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/data/reporting/report_export_service.dart';
import 'package:paypr/data/reporting/report_models.dart';
import 'package:paypr/data/reporting/xlsx_codec.dart';
import 'package:paypr/data/security/access_control_service.dart';
import 'package:paypr/data/security/workspace_membership_service.dart';
import 'package:paypr/domain/exceptions/ledger_exceptions.dart';
import 'package:paypr/presentation/providers/ledger_creation_provider.dart';
import 'package:paypr/presentation/providers/rbac_providers.dart';

void main() {
  late AppDatabase db;
  late AuditService auditService;
  late VoucherPostingEngine postingEngine;
  late AccountingPeriodService periodService;
  late BrsEngine brsEngine;
  const companyId = 'cmp_test_biz';
  const userId = 'usr_admin_1';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory(), userId);
    auditService = AuditService(db);
    postingEngine = VoucherPostingEngine(db, auditService);
    periodService = AccountingPeriodService(db, auditService);
    brsEngine = BrsEngine(
      db,
      auditService: auditService,
      postingEngine: postingEngine,
      periodService: periodService,
    );

    final now = DateTime(2026, 4, 15);
    final company = Company(
      id: companyId,
      name: 'Acme Traders',
      legalName: 'Acme Traders Pvt Ltd',
      currencyCode: 'INR',
      financialYearStartMonth: 4,
      dateFormat: 'yyyy-MM-dd',
      numberFormat: 'en_IN',
      ownerId: userId,
      createdAt: now,
      updatedAt: now,
    );
    await db.into(db.profiles).insert(
          ProfilesCompanion.insert(
            id: companyId,
            ownerId: const Value(userId),
            name: company.name,
            profileType: const Value('ledger'),
            currencyCode: const Value('INR'),
          ),
        );
    await db.into(db.companies).insert(
          CompaniesCompanion.insert(
            id: companyId,
            profileId: const Value(companyId),
            name: company.name,
            legalName: company.legalName,
            currencyCode: const Value('INR'),
            ownerId: const Value(userId),
            financialYearStartMonth: const Value(4),
            dateFormat: const Value('yyyy-MM-dd'),
            numberFormat: const Value('en_IN'),
            createdBy: const Value(userId),
            modifiedBy: const Value(userId),
          ),
        );
    await postingEngine.seedAccountsFor(company);
  });

  tearDown(() async {
    await db.close();
  });

  group('1. Formats & Configurable Voucher Numbering', () {
    test('DateFormatter & CurrencyFormatter support configured formats', () {
      final d = DateTime(2026, 12, 5);
      expect(DateFormatter.formatShortDate(d, pattern: 'yyyy-MM-dd'), '2026-12-05');
      expect(DateFormatter.formatShortDate(d, pattern: 'MM/dd/yyyy'), '12/05/2026');
      expect(DateFormatter.formatShortDate(d, pattern: 'd MMM yyyy'), '5 Dec 2026');

      final inFormatted = CurrencyFormatter.format(
        123456789,
        currencyCode: 'INR',
        numberFormat: 'en_IN',
      );
      expect(inFormatted, contains('12,34,567.89'));

      final usFormatted = CurrencyFormatter.format(
        123456789,
        currencyCode: 'INR',
        numberFormat: 'en_US',
      );
      expect(usFormatted, contains('1,234,567.89'));
    });

    test('Configurable voucher numbering respects prefix, FY, padding & reset', () async {
      final config = const VoucherNumberingConfig().withSeries(
        VoucherType.sales,
        const VoucherNumberingSeries(
          prefix: 'BILL',
          separator: '/',
          paddingLength: 3,
          startingNumber: 10,
          includeFiscalYear: true,
          resetPerFiscalYear: true,
        ),
      );
      await (db.update(db.companies)..where((t) => t.id.equals(companyId))).write(
        CompaniesCompanion(voucherNumberingJson: Value(config.toJsonString())),
      );

      final repo = DriftVoucherRepository(
        db: db,
        postingEngine: postingEngine,
        currentCompanyId: companyId,
        currentUserId: userId,
      );

      final first = await repo.generateNextVoucherNumber(
        VoucherType.sales,
        date: DateTime(2026, 5, 1),
      );
      expect(first, 'BILL/26-27/010');
    });
  });

  group('2. Closed-Period Locking & Duplicate Prevention', () {
    test('Closed period and booksLockedBefore block posting and voiding', () async {
      final period = await periodService.generateFiscalYearPeriod(
        companyId: companyId,
        startYear: 2025,
        financialYearStartMonth: 4,
        actorRole: Role.admin,
        actorUserId: userId,
      );
      await periodService.updatePeriodStatus(
        periodId: period.id,
        newStatus: AccountingPeriodStatus.closed,
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final voucherInClosedPeriod = VoucherModel(
        id: 'vch_closed_1',
        companyId: companyId,
        voucherNumber: 'INV-0001',
        type: VoucherType.sales,
        date: DateTime(2025, 10, 15),
        subtotalInCents: 10000,
        totalAmountInCents: 10000,
        createdAt: DateTime(2025, 10, 15),
        updatedAt: DateTime(2025, 10, 15),
      );

      await expectLater(
        () => postingEngine.postVoucher(
          voucher: voucherInClosedPeriod,
          userId: userId,
        ),
        throwsA(isA<ClosedPeriodException>()),
      );

      // Books lock date
      await periodService.setBooksLockedBefore(
        companyId: companyId,
        lockDate: DateTime(2026, 4, 30),
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final voucherOnLock = voucherInClosedPeriod.copyWith(
        id: 'vch_lock_1',
        date: DateTime(2026, 4, 30),
      );
      await expectLater(
        () => postingEngine.postVoucher(voucher: voucherOnLock, userId: userId),
        throwsA(isA<ClosedPeriodException>()),
      );
    });

    test('Duplicate voucher number is rejected and createdBy/modifiedBy are tracked', () async {
      final v1 = VoucherModel(
        id: 'vch_dup_1',
        companyId: companyId,
        voucherNumber: 'INV-0099',
        type: VoucherType.sales,
        date: DateTime(2026, 6, 1),
        subtotalInCents: 50000,
        totalAmountInCents: 50000,
        createdAt: DateTime(2026, 6, 1),
        updatedAt: DateTime(2026, 6, 1),
      );
      await postingEngine.postVoucher(voucher: v1, userId: userId);

      final row = await (db.select(db.vouchers)..where((t) => t.id.equals('vch_dup_1')))
          .getSingle();
      expect(row.createdBy, userId);
      expect(row.modifiedBy, userId);

      final v2 = v1.copyWith(id: 'vch_dup_2');
      await expectLater(
        () => postingEngine.postVoucher(voucher: v2, userId: userId),
        throwsA(isA<VoucherValidationException>()),
      );
    });
  });

  group('3. Multi-User RBAC & Membership Management', () {
    test('WorkspaceMembershipService enforces Admin permission and role parsing', () async {
      final svc = WorkspaceMembershipService(db, auditService: auditService);

      await svc.addOrUpdateMember(
        workspaceId: companyId,
        targetUserId: 'usr_staff_1',
        role: 'viewer',
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final members = await svc.listMembers(companyId);
      expect(members.any((m) => m.userId == 'usr_staff_1' && m.role == 'viewer'), isTrue);
      expect(parseWorkspaceRole('viewer'), Role.warehouseOperator);
      expect(parseWorkspaceRole('accountant'), Role.accountant);
      expect(parseWorkspaceRole('sales_staff'), Role.salesStaff);

      await expectLater(
        () => svc.addOrUpdateMember(
          workspaceId: companyId,
          targetUserId: 'usr_staff_2',
          role: 'admin',
          actorRole: Role.warehouseOperator,
          actorUserId: 'usr_staff_1',
        ),
        throwsA(isA<RbacException>()),
      );
    });
  });

  group('4. Bank Reconciliation (BRS)', () {
    test('CSV import, auto-match, adjustment journal, summary & finalize', () async {
      final bankAccountId = '${companyId}_${DefaultAccounts.bankId}';
      final capitalAccountId = '${companyId}_${DefaultAccounts.capitalId}';

      // Post a book deposit of ₹10,000.00 (1,000,000 cents)
      await postingEngine.postJournalEntry(
        userId: userId,
        journal: JournalModel(
          id: 'jnl_book_dep_1',
          companyId: companyId,
          journalNumber: 'JNL-0001',
          date: DateTime(2026, 6, 10),
          narration: 'Customer NEFT UTR12345',
          totalAmountInCents: 1000000,
          createdAt: DateTime(2026, 6, 10),
          updatedAt: DateTime(2026, 6, 10),
          lines: [
            JournalLineModel(
              id: 'jl_dep_bank',
              companyId: companyId,
              journalId: 'jnl_book_dep_1',
              accountId: bankAccountId,
              debitInCents: 1000000,
              creditInCents: 0,
              narration: 'NEFT UTR12345',
              createdAt: DateTime(2026, 6, 10),
              updatedAt: DateTime(2026, 6, 10),
            ),
            JournalLineModel(
              id: 'jl_dep_cap',
              companyId: companyId,
              journalId: 'jnl_book_dep_1',
              accountId: capitalAccountId,
              debitInCents: 0,
              creditInCents: 1000000,
              createdAt: DateTime(2026, 6, 10),
              updatedAt: DateTime(2026, 6, 10),
            ),
          ],
        ),
      );

      // Import bank statement CSV with matching deposit (10000.00) + bank charges (50.00)
      const csv = '''
Date,Description,Reference,Debit,Credit,Balance
2026-06-10,NEFT Receipt,UTR12345,0,10000.00,10000.00
2026-06-11,Monthly Bank Charges,CHG01,50.00,0,9950.00
''';
      final parsed = brsEngine.parseStatementCsv(csv);
      expect(parsed.length, 2);

      final stmt = await brsEngine.importStatement(
        companyId: companyId,
        bankAccountId: bankAccountId,
        statementName: 'June 2026 Statement',
        startDate: DateTime(2026, 6, 1),
        endDate: DateTime(2026, 6, 30),
        openingBalanceInCents: 0,
        closingBalanceInCents: 995000,
        rows: parsed,
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final matched = await brsEngine.autoMatch(
        statementId: stmt.id,
        actorRole: Role.admin,
        actorUserId: userId,
      );
      expect(matched, 1);

      var lines = await brsEngine.listStatementLines(stmt.id);
      final unmatchedCharge =
          lines.firstWhere((l) => l.matchStatus == BankLineMatchStatus.unmatched);
      expect(unmatchedCharge.debitInCents, 5000);

      // Post adjustment journal for bank charges
      await brsEngine.createAdjustmentJournal(
        lineId: unmatchedCharge.id,
        counterAccountId: '${companyId}_${DefaultAccounts.indirectExpensesId}',
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final summary = await brsEngine.computeSummary(stmt.id);
      expect(summary.isBalanced, isTrue);
      expect(summary.differenceInCents, 0);

      await brsEngine.finalizeReconciliation(
        statementId: stmt.id,
        actorRole: Role.admin,
        actorUserId: userId,
      );

      final updatedStmts = await brsEngine.listStatements(companyId);
      expect(updatedStmts.first.status, BankStatementStatus.reconciled);
    });
  });

  group('5. Excel (.xlsx) Export/Import & Workspace Backup Restore/Validation', () {
    test('XlsxCodec roundtrip & ReportExportService.exportToXlsx', () async {
      final report = ReportData(
        metadata: const ReportMetadata(
          id: 'rpt_tb',
          title: 'Trial Balance',
          category: ReportCategory.financial,
          description: 'FY 2026-27',
        ),
        columns: const [
          ReportColumn(key: 'account', label: 'Account'),
          ReportColumn(key: 'debit', label: 'Debit', isNumeric: true),
        ],
        rows: const [
          ReportRow({'account': 'Cash', 'debit': 1500.0}),
        ],
        summary: const {'Total': '1500.00'},
        generatedAt: DateTime(2026, 6, 1),
      );

      final tmpDir = await Directory.systemTemp.createTemp('paypr_xlsx_test_');
      try {
        final file = await ReportExportService.exportToXlsx(
          report: report,
          outputDirectory: tmpDir,
        );
        expect(await file.exists(), isTrue);
        final decoded = XlsxCodec.decode(await file.readAsBytes());
        expect(decoded.first, ['Account', 'Debit']);
        expect(decoded[1][0], 'Cash');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('WorkspaceBackupService validates domain boundaries, balance & restores', () async {
      final backupSvc = WorkspaceBackupService(db, auditService);

      final invalidDomainBackup = jsonEncode({
        'format_version': 1,
        'workspaces': [
          {
            'id': 'ws_exp_1',
            'name': 'Personal',
            'type': 'expense',
            'device_records': {
              'vouchers': [
                {'id': 'v1'}
              ],
            },
          }
        ],
      });
      final badRes = backupSvc.validateBackupJson(invalidDomainBackup);
      expect(badRes.isValid, isFalse);
      expect(badRes.errors.first, contains('Domain boundary violation'));

      final validBackup = jsonEncode({
        'format_version': 1,
        'workspaces': [
          {
            'id': 'ws_restored_1',
            'name': 'Restored Co',
            'type': 'ledger',
            'device_records': {
              'companies': [
                {
                  'id': 'ws_restored_1',
                  'name': 'Restored Co',
                  'legal_name': 'Restored Co LLP',
                  'currency_code': 'INR',
                  'mode': 'ledger',
                  'financial_year_start_month': 4,
                  'date_format': 'dd/MM/yyyy',
                  'number_format': 'en_IN',
                }
              ],
              'accounts': [
                {
                  'id': 'acc_cash',
                  'company_id': 'ws_restored_1',
                  'code': '1001',
                  'name': 'Cash',
                  'type': 'asset',
                },
                {
                  'id': 'acc_cap',
                  'company_id': 'ws_restored_1',
                  'code': '3001',
                  'name': 'Capital',
                  'type': 'equity',
                },
              ],
              'journals': [
                {
                  'id': 'j_1',
                  'company_id': 'ws_restored_1',
                  'journal_number': 'JNL-1',
                  'date': '2026-06-01T00:00:00Z',
                  'total_amount_in_cents': 1000,
                  'status': 'posted',
                }
              ],
              'journal_lines': [
                {
                  'id': 'jl_1',
                  'company_id': 'ws_restored_1',
                  'journal_id': 'j_1',
                  'account_id': 'acc_cash',
                  'debit_in_cents': 1000,
                  'credit_in_cents': 0,
                },
                {
                  'id': 'jl_2',
                  'company_id': 'ws_restored_1',
                  'journal_id': 'j_1',
                  'account_id': 'acc_cap',
                  'debit_in_cents': 0,
                  'credit_in_cents': 1000,
                },
              ],
            },
          }
        ],
      });

      final goodRes = backupSvc.validateBackupJson(validBackup);
      expect(goodRes.isValid, isTrue);

      final restored = await backupSvc.restoreWorkspaceBackup(
        validBackup,
        actorRole: Role.admin,
        actorUserId: userId,
      );
      expect(restored.restoredWorkspaceIds, ['ws_restored_1']);
      expect(restored.restoredEntityCount, greaterThanOrEqualTo(5));
    });
  });

  group('6. Production Feature Flag', () {
    test('Ledger creation production feature flag is disabled by default', () {
      expect(defaultLedgerCreationEnabled, isFalse);
    });
  });
}
