import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_ledger_repository.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/rbac_model.dart';

void main() {
  group('Account Management Refinement', () {
    late AppDatabase db;
    late DriftLedgerRepository repo;
    const companyId = 'cmp_acct_refine';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final engine = VoucherPostingEngine(db, AuditService(db));
      repo = DriftLedgerRepository(
        db: db,
        postingEngine: engine,
        autoSync: false,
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
  });
}
