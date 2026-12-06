import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_expense_repository.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/data/reporting/report_export_service.dart';

void main() {
  test(
    'desktop paging and amount sorting stay within the active workspace',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final date = DateTime(2026, 12, 1, 12);
      final workspace = Company(
        id: 'main',
        name: 'Personal',
        legalName: 'Personal',
        mode: CompanyMode.expenseTracker,
        createdAt: date,
        updatedAt: date,
      );
      for (final id in ['main', 'private']) {
        await db
            .into(db.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: id,
                ownerId: const Value('owner'),
                name: id,
              ),
            );
        await db
            .into(db.expenseWallets)
            .insert(
              ExpenseWalletsCompanion.insert(
                id: 'cash-$id',
                profileId: id,
                name: 'Cash',
              ),
            );
      }
      for (final (id, scope, type, amount, deleted) in [
        ('first', 'main', 'expense', 115, false),
        ('second', 'main', 'expense', 285, false),
        ('third', 'main', 'expense', 320, false),
        ('income', 'main', 'income', 1000, false),
        ('tombstone', 'main', 'expense', 1100, true),
        ('other', 'private', 'expense', 2000, false),
      ]) {
        await db
            .into(db.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: id,
                profileId: scope,
                transactionType: type,
                amountInCents: amount,
                walletId: 'cash-$scope',
                transactionDate: date,
                note: Value('Café $id'),
                isDeleted: Value(deleted),
              ),
            );
      }
      final repository = DriftExpenseRepository(
        db: db,
        company: workspace,
        currentCompanyId: workspace.id,
      );
      addTearDown(repository.dispose);

      final highest = await repository.getTransactions(
        type: VoucherType.expense,
        sort: ExpenseTransactionSort.highestAmount,
        limit: 2,
      );
      expect(highest.map((row) => row.id), ['third', 'second']);
      final next = await repository.getTransactions(
        type: VoucherType.expense,
        textQuery: 'CAFÉ',
        sort: ExpenseTransactionSort.highestAmount,
        offset: 2,
        limit: 2,
      );
      expect(next.single.id, 'first');
      expect(next.single.totalAmountInCents, 115);

      final rows = await repository.getTransactions();
      expect(rows.length, 4);
      final totals = await repository.getMonthSummary(date);
      expect((totals.income, totals.expense, totals.net), (1000, 720, 280));
      final csv = ReportExportService.buildTransactionsCsv(
        company: workspace,
        transactions: rows,
      );
      expect(csv, contains('"Net Savings","2.80"'));
    },
  );
}
