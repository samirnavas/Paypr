import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:paypr/data/accounting/voucher_posting_engine.dart';
import 'package:paypr/data/local/audit_service.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/drift_voucher_repository.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/models/voucher_model.dart';
import 'package:paypr/presentation/ledger/ledger_workspace_views.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/ledger_providers.dart';

void main() {
  const companyId = 'cmp_tx_ui';
  late AppDatabase db;
  late AuditService auditService;
  late VoucherPostingEngine engine;
  late DriftVoucherRepository voucherRepo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    auditService = AuditService(db);
    engine = VoucherPostingEngine(db, auditService);
    voucherRepo = DriftVoucherRepository(
      db: db,
      postingEngine: engine,
      auditService: auditService,
      currentCompanyId: companyId,
    );

    await db
        .into(db.companies)
        .insert(
          CompaniesCompanion.insert(
            id: companyId,
            name: 'Tx UI Co',
            legalName: 'Tx UI Co',
            mode: const Value('ledger'),
            currencyCode: const Value('INR'),
          ),
        );
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            id: companyId,
            name: 'Tx UI Co',
            profileType: const Value('ledger'),
            ownerId: const Value('usr_default'),
          ),
        );
    await engine.seedAccountsFor(
      Company(
        id: companyId,
        name: 'Tx UI Co',
        legalName: 'Tx UI Co',
        mode: CompanyMode.ledger,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    await db
        .into(db.parties)
        .insert(
          PartiesCompanion.insert(
            id: 'party_1',
            companyId: const Value(companyId),
            name: 'Acme Trader',
            phoneNumber: '9999999999',
            type: PartyType.customer,
            lastUpdated: DateTime(2026, 6, 1),
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets(
    'LedgerTransactionsView unifies rows, deduplicates, filters All/Money Movement/Obligations, and opens detail sheet',
    (tester) async {
      final now = DateTime(2026, 6, 1);
      final cashId = '${companyId}_${DefaultAccounts.cashId}';

      // 1. Credit obligation (To Receive)
      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'vch_inv_ui',
          companyId: companyId,
          voucherNumber: 'INV-101',
          type: VoucherType.sales,
          date: now,
          dueDate: now.add(const Duration(days: 15)),
          partyId: 'party_1',
          partyName: 'Acme Trader',
          status: VoucherStatus.posted,
          paymentMode: PaymentMode.credit,
          subtotalInCents: 100000,
          totalAmountInCents: 100000,
          createdAt: now,
          updatedAt: now,
        ),
      );

      // 2. Partial settlement (Received)
      await voucherRepo.createVoucher(
        VoucherModel(
          id: 'vch_rcpt_ui',
          companyId: companyId,
          voucherNumber: 'RCPT-101',
          type: VoucherType.receipt,
          date: now.add(const Duration(days: 1)),
          partyId: 'party_1',
          partyName: 'Acme Trader',
          status: VoucherStatus.posted,
          paymentMode: PaymentMode.cash,
          walletAccountId: cashId,
          subtotalInCents: 40000,
          totalAmountInCents: 40000,
          allocations: [
            VoucherAllocationModel(
              id: 'alloc_ui_1',
              companyId: companyId,
              paymentVoucherId: 'vch_rcpt_ui',
              targetVoucherId: 'vch_inv_ui',
              partyId: 'party_1',
              amountInCents: 40000,
              createdAt: now,
              updatedAt: now,
            ),
          ],
          createdAt: now,
          updatedAt: now,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeCompanyIdProvider.overrideWith((ref) => companyId),
            activeCompanyProvider.overrideWith(
              (ref) => Company(
                id: companyId,
                name: 'Tx UI Co',
                legalName: 'Tx UI Co',
                mode: CompanyMode.ledger,
                currencyCode: 'INR',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LedgerTransactionsView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both unified rows appear once each (deduplicated) with entity-first titles
      expect(find.text('Acme Trader'), findsNWidgets(2));
      expect(find.textContaining('· To Receive'), findsOneWidget);
      expect(find.textContaining('· Received'), findsOneWidget);

      // Filter to Pending only
      await tester.tap(find.text('Pending'));
      await tester.pumpAndSettle();
      expect(find.textContaining('· To Receive'), findsOneWidget);
      expect(find.textContaining('· Received'), findsNothing);

      // Filter to Money Movement only
      await tester.tap(find.text('Money Movement'));
      await tester.pumpAndSettle();
      expect(find.textContaining('· Received'), findsOneWidget);
      expect(find.textContaining('· To Receive'), findsNothing);

      // Back to All and tap the To Receive obligation to open adaptive detail sheet
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('To Receive').last);
      await tester.pumpAndSettle();

      expect(find.text('Transaction details'), findsOneWidget);
      expect(find.text('Journal lines'), findsOneWidget);
      expect(find.text('Accounts Receivable (Sundry Debtors)'), findsOneWidget);
      expect(find.text('Sales Revenue'), findsOneWidget);
      expect(find.text('Settlement status'), findsOneWidget);
      expect(find.text('Linked payments'), findsOneWidget);
      expect(find.textContaining('RCPT-101'), findsOneWidget);
      expect(find.textContaining('Receive Payment'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
