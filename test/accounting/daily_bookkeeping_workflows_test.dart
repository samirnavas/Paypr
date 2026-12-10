import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_ledger_repository.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/rbac_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/data/security/access_control_service.dart';
import 'package:paypr/domain/exceptions/ledger_exceptions.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/ledger_providers.dart';
import 'package:paypr/presentation/providers/reporting_providers.dart';
import 'package:paypr/presentation/providers/voucher_providers.dart';

void main() {
  late AppDatabase db;
  late VoucherPostingEngine engine;
  late DriftVoucherRepository repo;
  late DriftLedgerRepository ledgerRepo;

  const companyId = 'cmp_bookkeeping';
  const userId = 'usr_admin';
  const customerId = 'party_cust_1';
  const supplierId = 'party_supp_1';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final audit = AuditService(db);
    engine = VoucherPostingEngine(db, audit);
    repo = DriftVoucherRepository(
      db: db,
      postingEngine: engine,
      auditService: audit,
      currentCompanyId: companyId,
      currentUserId: userId,
      currentRole: Role.admin,
    );
    ledgerRepo = DriftLedgerRepository(
      db: db,
      postingEngine: engine,
      autoSync: false,
      currentCompanyId: companyId,
      currentUserId: userId,
      currentRole: Role.admin,
    );

    final now = DateTime(2026, 6, 1);
    await db.into(db.companies).insert(
          CompaniesCompanion.insert(
            id: companyId,
            name: 'Bookkeeping Co',
            legalName: 'Bookkeeping Co',
            mode: const Value('ledger'),
            createdAt: Value(now),
          ),
        );
    await engine.seedAccountsFor(
      Company(
        id: companyId,
        name: 'Bookkeeping Co',
        legalName: 'Bookkeeping Co',
        mode: CompanyMode.ledger,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.into(db.parties).insert(
          PartiesCompanion.insert(
            id: customerId,
            companyId: const Value(companyId),
            name: 'Acme Customer',
            phoneNumber: '9990001111',
            type: PartyType.customer,
            lastUpdated: now,
          ),
        );
    await db.into(db.parties).insert(
          PartiesCompanion.insert(
            id: supplierId,
            companyId: const Value(companyId),
            name: 'Beta Supplier',
            phoneNumber: '9990002222',
            type: PartyType.supplier,
            lastUpdated: now,
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  test('auto-numbering, payment/receipt with custom bank account & attachment', () async {
    final accounts = await ledgerRepo.getAccounts();
    final cashId = accounts.firstWhere((a) => a.name.toLowerCase().contains('cash')).id;
    final bankId = accounts.firstWhere((a) => a.name.toLowerCase().contains('bank')).id;

    final invNum = await repo.generateNextVoucherNumber(VoucherType.sales);
    expect(invNum, 'INV-0001');

    final invoice = VoucherModel(
      id: 'inv_1',
      companyId: companyId,
      voucherNumber: invNum,
      type: VoucherType.sales,
      date: DateTime(2026, 6, 5),
      dueDate: DateTime(2026, 7, 5),
      partyId: customerId,
      partyName: 'Acme Customer',
      paymentMode: PaymentMode.credit,
      subtotalInCents: 10000,
      totalAmountInCents: 10000,
      referenceNumber: 'REF-100',
      receiptPhotoUrl: 'file:///tmp/inv_1.jpg',
      createdAt: DateTime(2026, 6, 5),
      updatedAt: DateTime(2026, 6, 5),
    );
    await repo.createVoucher(invoice);

    final recNum = await repo.generateNextVoucherNumber(VoucherType.receipt);
    expect(recNum, 'REC-0001');

    // Partial receipt of 40.00 into Bank account
    final partialReceipt = VoucherModel(
      id: 'rec_1',
      companyId: companyId,
      voucherNumber: recNum,
      type: VoucherType.receipt,
      date: DateTime(2026, 6, 10),
      partyId: customerId,
      partyName: 'Acme Customer',
      paymentMode: PaymentMode.bank,
      walletAccountId: bankId,
      totalAmountInCents: 4000,
      referenceNumber: 'UTR-4000',
      receiptPhotoUrl: 'file:///tmp/rec_1.jpg',
      allocations: [
        VoucherAllocationModel(
          id: 'alloc_1',
          companyId: companyId,
          paymentVoucherId: 'rec_1',
          targetVoucherId: 'inv_1',
          partyId: customerId,
          amountInCents: 4000,
          createdAt: DateTime(2026, 6, 10),
          updatedAt: DateTime(2026, 6, 10),
        ),
      ],
      createdAt: DateTime(2026, 6, 10),
      updatedAt: DateTime(2026, 6, 10),
    );
    await repo.createVoucher(partialReceipt);

    var summaries = await repo.getVoucherSettlementSummaries(partyId: customerId);
    expect(summaries['inv_1']!.allocatedInCents, 4000);
    expect(summaries['inv_1']!.outstandingInCents, 6000);
    expect(summaries['inv_1']!.isPartiallySettled, isTrue);

    // Overpayment receipt of 80.00 (60.00 settles inv_1, 20.00 remains unallocated advance)
    final recNum2 = await repo.generateNextVoucherNumber(VoucherType.receipt);
    expect(recNum2, 'REC-0002');
    await repo.createVoucher(
      VoucherModel(
        id: 'rec_2',
        companyId: companyId,
        voucherNumber: recNum2,
        type: VoucherType.receipt,
        date: DateTime(2026, 6, 12),
        partyId: customerId,
        partyName: 'Acme Customer',
        paymentMode: PaymentMode.cash,
        walletAccountId: cashId,
        totalAmountInCents: 8000,
        allocations: [
          VoucherAllocationModel(
            id: 'alloc_2',
            companyId: companyId,
            paymentVoucherId: 'rec_2',
            targetVoucherId: 'inv_1',
            partyId: customerId,
            amountInCents: 6000,
            createdAt: DateTime(2026, 6, 12),
            updatedAt: DateTime(2026, 6, 12),
          ),
        ],
        createdAt: DateTime(2026, 6, 12),
        updatedAt: DateTime(2026, 6, 12),
      ),
    );

    summaries = await repo.getVoucherSettlementSummaries(partyId: customerId);
    expect(summaries['inv_1']!.isFullySettled, isTrue);
    expect(summaries['inv_1']!.outstandingInCents, 0);
    expect(summaries['rec_2']!.unallocatedInCents, 2000);
    expect(summaries['rec_2']!.hasUnallocatedAdvance, isTrue);

    // Voiding rec_2 re-opens inv_1 outstanding balance to 60.00
    await repo.voidVoucher('rec_2');
    summaries = await repo.getVoucherSettlementSummaries(partyId: customerId);
    expect(summaries['inv_1']!.outstandingInCents, 6000);
  });

  test('contra transfer, multi-line manual journal & account ledger opening/running/closing', () async {
    final accounts = await ledgerRepo.getAccounts();
    final cashId = accounts.firstWhere((a) => a.name.toLowerCase().contains('cash')).id;
    final bankId = accounts.firstWhere((a) => a.name.toLowerCase().contains('bank')).id;

    // Reject same-account contra
    await expectLater(
      repo.createVoucher(
        VoucherModel(
          id: 'con_bad',
          companyId: companyId,
          voucherNumber: 'CON-0001',
          type: VoucherType.contra,
          date: DateTime(2026, 6, 2),
          paymentMode: PaymentMode.bank,
          walletAccountId: cashId,
          toWalletAccountId: cashId,
          totalAmountInCents: 5000,
          createdAt: DateTime(2026, 6, 2),
          updatedAt: DateTime(2026, 6, 2),
        ),
      ),
      throwsA(isA<VoucherValidationException>()),
    );

    // Valid contra Cash -> Bank 50.00 on June 2
    await repo.createVoucher(
      VoucherModel(
        id: 'con_1',
        companyId: companyId,
        voucherNumber: 'CON-0001',
        type: VoucherType.contra,
        date: DateTime(2026, 6, 2),
        paymentMode: PaymentMode.bank,
        walletAccountId: cashId,
        toWalletAccountId: bankId,
        totalAmountInCents: 5000,
        narration: 'Cash deposit',
        createdAt: DateTime(2026, 6, 2),
        updatedAt: DateTime(2026, 6, 2),
      ),
    );

    // Multi-line manual journal on June 10: Dr Bank 30.00, Cr Sales/Cash etc.
    final now = DateTime(2026, 6, 10);
    await ledgerRepo.postJournalEntry(
      JournalModel(
        id: 'jnl_manual_1',
        companyId: companyId,
        journalNumber: 'JNL-20260610-0001',
        date: now,
        narration: 'Bank interest & fee',
        totalAmountInCents: 3000,
        lines: [
          JournalLineModel(
            id: 'jnl_manual_1_l1',
            companyId: companyId,
            journalId: 'jnl_manual_1',
            accountId: bankId,
            debitInCents: 3000,
            createdAt: now,
            updatedAt: now,
          ),
          JournalLineModel(
            id: 'jnl_manual_1_l2',
            companyId: companyId,
            journalId: 'jnl_manual_1',
            accountId: cashId,
            creditInCents: 3000,
            createdAt: now,
            updatedAt: now,
          ),
        ],
        createdAt: now,
        updatedAt: now,
      ),
    );

    // Account ledger for Bank filtered from June 5..June 15 should have Opening = 5000, Closing = 8000
    final report = await repo.getAccountLedger(
      accountId: bankId,
      start: DateTime(2026, 6, 5),
      end: DateTime(2026, 6, 15),
    );
    expect(report.openingBalanceInCents, 5000);
    expect(report.closingBalanceInCents, 8000);
    expect(report.entries.length, 1);
    expect(report.entries.first.runningBalanceInCents, 8000);
  });

  test('duplicate reference warning, RBAC, draft cancel, and auditable replaceVoucher', () async {
    final bill = VoucherModel(
      id: 'pur_1',
      companyId: companyId,
      voucherNumber: 'PUR-0001',
      type: VoucherType.purchase,
      date: DateTime(2026, 6, 3),
      dueDate: DateTime(2026, 6, 20),
      partyId: supplierId,
      partyName: 'Beta Supplier',
      paymentMode: PaymentMode.credit,
      totalAmountInCents: 7500,
      referenceNumber: 'BILL-7788',
      createdAt: DateTime(2026, 6, 3),
      updatedAt: DateTime(2026, 6, 3),
    );
    await repo.createVoucher(bill);

    final dups = await repo.findDuplicateReferenceVouchers(' bill-7788 ');
    expect(dups.length, 1);
    expect(dups.first.id, 'pur_1');

    // Draft cancellation
    await repo.createVoucher(
      bill.copyWith(
        id: 'pur_draft',
        voucherNumber: 'PUR-0002',
        status: VoucherStatus.draft,
        referenceNumber: null,
      ),
    );
    await repo.cancelVoucher('pur_draft');
    final cancelled = await repo.getVoucherById('pur_draft');
    expect(cancelled.status, VoucherStatus.cancelled);

    // RBAC: salesStaff cannot edit/replace/void
    repo.setContext(role: Role.salesStaff);
    await expectLater(
      repo.replaceVoucher(
        originalVoucherId: 'pur_1',
        replacement: bill.copyWith(id: 'pur_1_new', voucherNumber: 'PUR-0003', totalAmountInCents: 8000),
      ),
      throwsA(isA<RbacException>()),
    );

    // Admin replaces posted purchase bill -> original voided, replacement posted
    repo.setContext(role: Role.admin);
    final replaced = await repo.replaceVoucher(
      originalVoucherId: 'pur_1',
      replacement: bill.copyWith(
        id: 'pur_1_new',
        voucherNumber: 'PUR-0003',
        totalAmountInCents: 8000,
      ),
    );
    final originalAfter = await repo.getVoucherById('pur_1');
    expect(originalAfter.status, VoucherStatus.voided);
    expect(replaced.status, VoucherStatus.posted);
    expect(replaced.sourceVoucherId, 'pur_1');
    expect(replaced.totalAmountInCents, 8000);
  });

  test('all Ledger reports generate from posted facts with date & account filters', () async {
    final accounts = await ledgerRepo.getAccounts();
    final cashId = accounts.firstWhere((a) => a.name.toLowerCase().contains('cash')).id;
    final now = DateTime(2026, 6, 10);

    await repo.createVoucher(
      VoucherModel(
        id: 'inv_rpt_1',
        companyId: companyId,
        voucherNumber: 'INV-0001',
        type: VoucherType.sales,
        date: DateTime(2026, 6, 1),
        dueDate: DateTime(2026, 6, 15),
        partyId: customerId,
        partyName: 'Acme Customer',
        paymentMode: PaymentMode.credit,
        subtotalInCents: 12000,
        totalAmountInCents: 12000,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await repo.createVoucher(
      VoucherModel(
        id: 'rec_rpt_1',
        companyId: companyId,
        voucherNumber: 'REC-0001',
        type: VoucherType.receipt,
        date: DateTime(2026, 6, 5),
        partyId: customerId,
        partyName: 'Acme Customer',
        paymentMode: PaymentMode.cash,
        walletAccountId: cashId,
        totalAmountInCents: 5000,
        sourceVoucherId: 'inv_rpt_1',
        createdAt: now,
        updatedAt: now,
      ),
    );

    final company = Company(
      id: companyId,
      name: 'Bookkeeping Co',
      legalName: 'Bookkeeping Co',
      mode: CompanyMode.ledger,
      createdAt: now,
      updatedAt: now,
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        activeCompanyProvider.overrideWithValue(company),
        driftLedgerRepositoryProvider.overrideWithValue(ledgerRepo),
        voucherRepositoryProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(container.dispose);

    const reportIds = [
      'rpt_balance_sheet',
      'rpt_pnl',
      'rpt_trial_balance',
      'rpt_cash_flow',
      'rpt_general_ledger',
      'rpt_cash_bank_book',
      'rpt_day_book',
      'rpt_journal_register',
      'rpt_receipt_register',
      'rpt_payment_register',
      'rpt_income_expense',
      'rpt_account_group_summary',
      'rpt_receivables_aging',
      'rpt_payables_aging',
      'rpt_outstanding_bills',
      'rpt_transaction_audit',
    ];

    for (final id in reportIds) {
      final data = await container.read(dynamicReportDataProvider(id).future);
      expect(data.metadata.id, id);
    }

    final outstanding =
        await container.read(dynamicReportDataProvider('rpt_outstanding_bills').future);
    expect(outstanding.rows.length, 1);
    expect(outstanding.rows.first.get('voucher'), 'INV-0001');

    // Account filter on General Ledger
    container.read(reportAccountIdProvider.notifier).setAccount(cashId);
    final filteredGl =
        await container.read(dynamicReportDataProvider('rpt_general_ledger').future);
    expect(filteredGl.rows.isNotEmpty, isTrue);
  });
}
