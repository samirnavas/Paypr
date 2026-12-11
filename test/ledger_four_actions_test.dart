import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/local/ledger_entry_balance.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/presentation/ledger/voucher_composer_screen.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/ledger_providers.dart';

void main() {
  const companyId = 'cmp_four_actions';
  late AppDatabase db;
  late AuditService auditService;
  late VoucherPostingEngine engine;
  late DriftVoucherRepository voucherRepo;

  Future<void> seedCompanyAndEntity() async {
    await db
        .into(db.companies)
        .insert(
          CompaniesCompanion.insert(
            id: companyId,
            name: 'Four Actions Co',
            legalName: 'Four Actions Co',
            mode: const Value('ledger'),
            currencyCode: const Value('INR'),
          ),
        );
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            id: companyId,
            name: 'Four Actions Co',
            profileType: const Value('ledger'),
            ownerId: const Value('usr_default'),
          ),
        );
    await engine.ensureCompanyAccounts(companyId, fillLedgerDefaults: true);
    await db
        .into(db.parties)
        .insert(
          PartiesCompanion.insert(
            id: 'ent_1',
            companyId: const Value(companyId),
            name: 'Acme Traders',
            phoneNumber: '9999999999',
            type: PartyType.customer,
            lastUpdated: DateTime(2026, 1, 1),
          ),
        );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    auditService = AuditService(db);
    engine = VoucherPostingEngine(db, auditService);
    voucherRepo = DriftVoucherRepository(
      db: db,
      auditService: auditService,
      postingEngine: engine,
      currentCompanyId: companyId,
      currentUserId: 'usr_default',
    );
    await seedCompanyAndEntity();
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'To Receive & To Pay record obligations without moving cash/bank and preserve dual-role positions',
    () async {
      final cashId = '${companyId}_${DefaultAccounts.cashId}';
      final salesId = '${companyId}_${DefaultAccounts.salesId}';
      final purchaseId = '${companyId}_${DefaultAccounts.purchasesCogsId}';

      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'v_to_receive_1',
          companyId: companyId,
          voucherNumber: 'INV-0001',
          type: VoucherType.sales,
          date: DateTime(2026, 3, 1),
          dueDate: DateTime(2026, 3, 31),
          partyId: 'ent_1',
          partyName: 'Acme Traders',
          paymentMode: PaymentMode.credit,
          subtotalInCents: 10000,
          totalAmountInCents: 10000,
          createdAt: DateTime(2026, 3, 1),
          updatedAt: DateTime(2026, 3, 1),
        ),
      );

      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'v_to_pay_1',
          companyId: companyId,
          voucherNumber: 'BILL-0001',
          type: VoucherType.purchase,
          date: DateTime(2026, 3, 2),
          dueDate: DateTime(2026, 4, 1),
          partyId: 'ent_1',
          partyName: 'Acme Traders',
          paymentMode: PaymentMode.credit,
          subtotalInCents: 4000,
          totalAmountInCents: 4000,
          createdAt: DateTime(2026, 3, 2),
          updatedAt: DateTime(2026, 3, 2),
        ),
      );

      final balances = await readLedgerAccountBalances(db, companyId);
      expect(balances[cashId] ?? 0, 0);
      expect(balances[salesId], 10000);
      expect(balances[purchaseId], 4000);

      final positions = await readLedgerTradePositions(db, companyId);
      expect(positions['ent_1']?.receivables, 10000);
      expect(positions['ent_1']?.payables, 4000);

      // Partial settlement via Received does not recognize duplicate income
      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'v_received_1',
          companyId: companyId,
          voucherNumber: 'REC-0001',
          type: VoucherType.receipt,
          date: DateTime(2026, 3, 5),
          partyId: 'ent_1',
          partyName: 'Acme Traders',
          paymentMode: PaymentMode.cash,
          walletAccountId: cashId,
          totalAmountInCents: 6000,
          allocations: [
            VoucherAllocationModel(
              id: 'v_received_1_v_to_receive_1',
              companyId: companyId,
              paymentVoucherId: 'v_received_1',
              targetVoucherId: 'v_to_receive_1',
              partyId: 'ent_1',
              amountInCents: 6000,
              createdAt: DateTime(2026, 3, 5),
              updatedAt: DateTime(2026, 3, 5),
            ),
          ],
          createdAt: DateTime(2026, 3, 5),
          updatedAt: DateTime(2026, 3, 5),
        ),
      );

      final afterReceiveBalances = await readLedgerAccountBalances(db, companyId);
      expect(afterReceiveBalances[cashId], 6000);
      expect(afterReceiveBalances[salesId], 10000); // No duplicate income

      final afterReceivePositions = await readLedgerTradePositions(
        db,
        companyId,
      );
      expect(afterReceivePositions['ent_1']?.receivables, 4000);
      expect(afterReceivePositions['ent_1']?.payables, 4000);

      // Direct income via Received (no entity)
      final otherIncomeId = '${companyId}_${DefaultAccounts.otherIncomeId}';
      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'v_received_direct',
          companyId: companyId,
          voucherNumber: 'REC-0002',
          type: VoucherType.receipt,
          date: DateTime(2026, 3, 6),
          paymentMode: PaymentMode.cash,
          walletAccountId: cashId,
          categoryAccountId: otherIncomeId,
          totalAmountInCents: 1500,
          createdAt: DateTime(2026, 3, 6),
          updatedAt: DateTime(2026, 3, 6),
        ),
      );

      // Partial settlement via Paid does not recognize duplicate expense
      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'v_paid_1',
          companyId: companyId,
          voucherNumber: 'PAY-0001',
          type: VoucherType.payment,
          date: DateTime(2026, 3, 7),
          partyId: 'ent_1',
          partyName: 'Acme Traders',
          paymentMode: PaymentMode.cash,
          walletAccountId: cashId,
          totalAmountInCents: 2500,
          allocations: [
            VoucherAllocationModel(
              id: 'v_paid_1_v_to_pay_1',
              companyId: companyId,
              paymentVoucherId: 'v_paid_1',
              targetVoucherId: 'v_to_pay_1',
              partyId: 'ent_1',
              amountInCents: 2500,
              createdAt: DateTime(2026, 3, 7),
              updatedAt: DateTime(2026, 3, 7),
            ),
          ],
          createdAt: DateTime(2026, 3, 7),
          updatedAt: DateTime(2026, 3, 7),
        ),
      );

      final finalBalances = await readLedgerAccountBalances(db, companyId);
      expect(finalBalances[cashId], 6000 + 1500 - 2500);
      expect(finalBalances[purchaseId], 4000); // No duplicate expense

      final finalPositions = await readLedgerTradePositions(db, companyId);
      expect(finalPositions['ent_1']?.receivables, 4000);
      expect(finalPositions['ent_1']?.payables, 1500);
    },
  );

  testWidgets(
    'VoucherComposerScreen adapts fields for To Receive vs Received',
    (tester) async {
      final company = Company(
        id: companyId,
        name: 'Four Actions Co',
        legalName: 'Four Actions Co',
        mode: CompanyMode.ledger,
        currencyCode: 'INR',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeCompanyProvider.overrideWithValue(company),
            activeCompanyIdProvider.overrideWithValue(companyId),
          ],
          child: const MaterialApp(
            home: VoucherComposerScreen(
              key: ValueKey('to_receive'),
              initialType: VoucherType.sales,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('To Receive'), findsOneWidget);
      expect(find.text('Due date'), findsOneWidget);
      expect(find.text('Cash / Bank Account'), findsNothing);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeCompanyProvider.overrideWithValue(company),
            activeCompanyIdProvider.overrideWithValue(companyId),
          ],
          child: const MaterialApp(
            home: VoucherComposerScreen(
              key: ValueKey('received'),
              initialType: VoucherType.receipt,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Received'), findsOneWidget);
      expect(find.text('Due date'), findsNothing);
      expect(find.text('Cash / Bank Account'), findsOneWidget);
    },
  );
}
