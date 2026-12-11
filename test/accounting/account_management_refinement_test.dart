import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_ledger_repository.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/rbac_model.dart';
import 'package:paypr/data/models/voucher_model.dart';

void main() {
  group('Account Management Refinement', () {
    late AppDatabase db;
    late VoucherPostingEngine engine;
    late DriftLedgerRepository repo;
    late DriftVoucherRepository voucherRepo;
    const companyId = 'cmp_acct_refine';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final audit = AuditService(db);
      engine = VoucherPostingEngine(db, audit);
      repo = DriftLedgerRepository(
        db: db,
        postingEngine: engine,
        autoSync: false,
        currentCompanyId: companyId,
        currentUserId: 'usr_owner',
        currentRole: Role.admin,
      );
      voucherRepo = DriftVoucherRepository(
        db: db,
        postingEngine: engine,
        auditService: audit,
        currentCompanyId: companyId,
        currentUserId: 'usr_owner',
        currentRole: Role.admin,
      );
      await repo.createCompany(
        Company(
          id: companyId,
          name: 'Refine Ledger Co',
          legalName: 'Refine Ledger Co',
          currencyCode: 'INR',
          mode: CompanyMode.ledger,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('seeds only essential accounting control accounts', () async {
      final accounts = await repo.getAccounts();
      expect(accounts.length, equals(9));
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.cashId}'),
        isTrue,
      );
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.arId}'),
        isTrue,
      );
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.apId}'),
        isTrue,
      );
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.inventoryId}'),
        isFalse,
      );
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.inputGstId}'),
        isFalse,
      );
      expect(
        accounts.any((a) => a.id == '${companyId}_${DefaultAccounts.otherIncomeId}'),
        isFalse,
      );
      expect(
        accounts.any(
          (a) => a.id == '${companyId}_${DefaultAccounts.indirectExpensesId}',
        ),
        isFalse,
      );
    });

    test('suggestNextCode avoids collisions within category range', () async {
      final accounts = await repo.getAccounts();
      final nextBank = DefaultAccounts.suggestNextCode(
        AccountType.asset,
        accounts,
        subType: DefaultAccounts.subTypesFor(AccountType.asset)[1],
      );
      expect(nextBank, equals('1020'));
      final nextExpense = DefaultAccounts.suggestNextCode(
        AccountType.expense,
        accounts,
        subType: DefaultAccounts.subTypesFor(AccountType.expense)[1],
      );
      expect(nextExpense, equals('5200'));
    });

    test(
      'postAccountOpeningBalance posts balanced entry and deleteAccount protects history',
      () async {
        final now = DateTime.now();
        final customExpense = AccountModel(
          id: 'acc_rent_test',
          companyId: companyId,
          code: '5210',
          name: 'Office Rent',
          type: AccountType.expense,
          kind: 'standard',
          isSystem: false,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        );
        await repo.addAccount(customExpense);

        await repo.postAccountOpeningBalance(
          accountId: customExpense.id,
          amountInCents: 25000,
          date: now,
        );

        final updated = await repo.getAccountById(customExpense.id);
        expect(updated.currentBalanceInCents, equals(25000));

        // Cannot delete system account
        await expectLater(
          () => repo.deleteAccount('${companyId}_${DefaultAccounts.cashId}'),
          throwsStateError,
        );

        // Cannot delete account with journal history
        await expectLater(
          () => repo.deleteAccount(customExpense.id),
          throwsStateError,
        );

        // Can archive account while preserving history
        await repo.updateAccount(updated.copyWith(isActive: false));
        final archived = await repo.getAccountById(customExpense.id);
        expect(archived.isActive, isFalse);
        expect(archived.currentBalanceInCents, equals(25000));

        // Unused non-system account can be deleted
        final unused = AccountModel(
          id: 'acc_unused_test',
          companyId: companyId,
          code: '5290',
          name: 'Temp Expense',
          type: AccountType.expense,
          kind: 'standard',
          isSystem: false,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        );
        await repo.addAccount(unused);
        await repo.deleteAccount(unused.id);
        await expectLater(
          () => repo.getAccountById(unused.id),
          throwsA(anything),
        );
      },
    );

    test('validates account code ranges per AccountType', () async {
      final now = DateTime.now();
      await expectLater(
        () => repo.addAccount(
          AccountModel(
            id: 'acc_bad_range',
            companyId: companyId,
            code: '2050',
            name: 'Invalid Asset Code',
            type: AccountType.asset,
            kind: 'standard',
            isSystem: false,
            isActive: true,
            createdAt: now,
            updatedAt: now,
          ),
        ),
        throwsArgumentError,
      );
    });

    test(
      'supports explicit credit/debit opening balances and idempotencyKey',
      () async {
        final now = DateTime.now();
        final bank2 = AccountModel(
          id: 'acc_od_bank',
          companyId: companyId,
          code: '1020',
          name: 'Overdraft Bank',
          type: AccountType.asset,
          kind: 'wallet',
          isSystem: false,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        );
        await repo.addAccount(bank2);

        // Credit opening balance on an Asset (e.g. bank overdraft)
        await repo.postAccountOpeningBalance(
          accountId: bank2.id,
          amountInCents: 15000,
          date: now,
          isDebit: false,
          idempotencyKey: 'initial_setup',
        );
        // Retry with same idempotencyKey must not duplicate
        await repo.postAccountOpeningBalance(
          accountId: bank2.id,
          amountInCents: 15000,
          date: now,
          isDebit: false,
          idempotencyKey: 'initial_setup',
        );

        final loaded = await repo.getAccountById(bank2.id);
        expect(loaded.currentBalanceInCents, equals(-15000));
      },
    );

    test(
      'cash/bank ledger excludes credit obligations while tracking partial settlement',
      () async {
        final now = DateTime.now();
        const customerId = 'party_cust_obl';
        await repo.addParty(
          Party(
            id: customerId,
            name: 'Acme Client',
            phoneNumber: '9999999999',
            type: PartyType.customer,
            netBalanceInCents: 0,
            lastUpdated: now,
          ),
        );

        final invoice = VoucherModel(
          id: 'vch_inv_1',
          companyId: companyId,
          voucherNumber: 'INV-1',
          type: VoucherType.sales,
          date: now,
          dueDate: now.add(const Duration(days: 15)),
          partyId: customerId,
          partyName: 'Acme Client',
          status: VoucherStatus.posted,
          paymentMode: PaymentMode.credit,
          subtotalInCents: 100000,
          totalAmountInCents: 100000,
          createdAt: now,
          updatedAt: now,
        );
        await voucherRepo.createVoucher(invoice);

        // Cash account ledger must have 0 movements for credit To Receive
        final cashId = '${companyId}_${DefaultAccounts.cashId}';
        final cashLedgerBefore = await engine.getAccountLedger(
          companyId: companyId,
          accountId: cashId,
        );
        expect(cashLedgerBefore.entries, isEmpty);

        // Partial settlement of 400.00
        final receipt = VoucherModel(
          id: 'vch_rcpt_1',
          companyId: companyId,
          voucherNumber: 'RCPT-1',
          type: VoucherType.receipt,
          date: now,
          partyId: customerId,
          partyName: 'Acme Client',
          status: VoucherStatus.posted,
          paymentMode: PaymentMode.cash,
          walletAccountId: cashId,
          subtotalInCents: 40000,
          totalAmountInCents: 40000,
          allocations: [
            VoucherAllocationModel(
              id: 'alloc_1',
              companyId: companyId,
              paymentVoucherId: 'vch_rcpt_1',
              targetVoucherId: 'vch_inv_1',
              partyId: customerId,
              amountInCents: 40000,
              createdAt: now,
              updatedAt: now,
            ),
          ],
          createdAt: now,
          updatedAt: now,
        );
        await voucherRepo.createVoucher(receipt);

        final cashLedgerAfter = await engine.getAccountLedger(
          companyId: companyId,
          accountId: cashId,
        );
        expect(cashLedgerAfter.entries.length, equals(1));
        expect(cashLedgerAfter.closingBalanceInCents, equals(40000));

        final summaries = await voucherRepo.getVoucherSettlementSummaries();
        expect(summaries['vch_inv_1']?.totalInCents, equals(100000));
        expect(summaries['vch_inv_1']?.allocatedInCents, equals(40000));
        expect(summaries['vch_inv_1']?.outstandingInCents, equals(60000));
      },
    );
  });
}
