import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/mock/mock_ledger_repository.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/presentation/home/party_list_tab.dart';
import 'package:paypr/presentation/providers/ledger_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Party List Edit & Delete Flow Tests', () {
    testWidgets(
      '3-dot menu or long press opens contextual menu with Edit and Delete options',
      (WidgetTester tester) async {
        final repo = MockLedgerRepository();
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ledgerRepositoryProvider.overrideWithValue(repo),
              ledgerUpdatesStreamProvider.overrideWith(
                (ref) => const Stream.empty(),
              ),
            ],
            child: const MaterialApp(home: Scaffold(body: PartyListTab())),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Verify parties are rendered
        expect(find.text('Rahul Sharma'), findsOneWidget);

        // Tap 3-dot options button for Rahul Sharma
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Verify contextual menu options
        expect(find.text('Edit Details'), findsOneWidget);
        expect(find.text('Archive Party'), findsOneWidget);
      },
    );

    testWidgets(
      'Tapping Edit Details opens AddPartyDialog in Edit Mode pre-populated',
      (WidgetTester tester) async {
        final repo = MockLedgerRepository();
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ledgerRepositoryProvider.overrideWithValue(repo),
              ledgerUpdatesStreamProvider.overrideWith(
                (ref) => const Stream.empty(),
              ),
            ],
            child: const MaterialApp(home: Scaffold(body: PartyListTab())),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Tap options and select "Edit Details"
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.text('Edit Details'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Verify AddPartyDialog is opened with Edit Entity title and prefilled fields
        expect(find.text('Edit Entity'), findsOneWidget);
        expect(find.text('Rahul Sharma'), findsWidgets);
        expect(find.text('Save Changes'), findsOneWidget);
      },
    );

    testWidgets(
      'Tapping Delete on unsettled party displays safety alert dialog with balance',
      (WidgetTester tester) async {
        final repo = MockLedgerRepository();
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ledgerRepositoryProvider.overrideWithValue(repo),
              ledgerUpdatesStreamProvider.overrideWith(
                (ref) => const Stream.empty(),
              ),
            ],
            child: const MaterialApp(home: Scaffold(body: PartyListTab())),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Rahul Sharma has active balance (₹4,500.00 = 450000 cents)
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.text('Archive Party'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Verify alert dialog prevents deletion
        expect(find.text('Cannot Archive Party'), findsOneWidget);
        expect(
          find.textContaining(
            'Cannot archive a party with an outstanding balance of ₹ 4,500.00',
          ),
          findsOneWidget,
        );
        expect(find.text('OK'), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets(
      'Swiping a zero-balance party prompts for archive confirmation',
      (WidgetTester tester) async {
        final repo = MockLedgerRepository();
        addTearDown(repo.dispose);

        // Add a settled 0-balance party using runAsync for the delayed future
        final zeroParty = Party(
          id: 'party_zero_test',
          name: 'Zero Balance Customer',
          phoneNumber: '+91 9123400000',
          type: PartyType.customer,
          netBalanceInCents: 0,
          lastUpdated: DateTime.now().add(const Duration(hours: 1)),
        );
        await tester.runAsync(() => repo.addParty(zeroParty));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ledgerRepositoryProvider.overrideWithValue(repo),
              ledgerUpdatesStreamProvider.overrideWith(
                (ref) => const Stream.empty(),
              ),
            ],
            child: const MaterialApp(home: Scaffold(body: PartyListTab())),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Zero Balance Customer'), findsOneWidget);

        final row = find.byKey(ValueKey('party_${zeroParty.id}'));
        await tester.drag(row, const Offset(-350, 0));
        await tester.pumpAndSettle();

        // Verify confirmation dialog
        expect(find.text('Archive Party?'), findsOneWidget);
        expect(
          find.textContaining('Archive Zero Balance Customer?'),
          findsOneWidget,
        );

        // Confirm deletion
        await tester.tap(find.text('Archive'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        // Verify SnackBar and party removal
        expect(find.text('Zero Balance Customer archived.'), findsOneWidget);
        expect(find.text('Zero Balance Customer'), findsNothing);

        // Advance past SnackBar timer and dismissal animation
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 400));
      },
    );
  });
}
