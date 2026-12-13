import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/widgets/draggable_modal_sheet.dart';
import 'package:paypr/data/models/transaction_model.dart';
import 'package:paypr/presentation/home/add_party_dialog.dart';
import 'package:paypr/presentation/ledger/add_entry_bottom_sheet.dart';

void main() {
  group('AddPartyDialog & AddEntryBottomSheet Feature Tests', () {
    testWidgets(
      'AddPartyDialog renders Import from Contacts button and form fields',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: Scaffold(body: AddPartyDialog())),
          ),
        );

        expect(find.byIcon(Icons.contacts_rounded), findsOneWidget);
        expect(find.text('Contact / Business Name'), findsOneWidget);
        expect(find.text('Phone number (optional)'), findsOneWidget);
        expect(find.text('Save & Open Ledger'), findsOneWidget);
      },
    );

    testWidgets(
      'AddPartyDialog uses compact bottom-right side sheet for reachability when unfolded',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => AddPartyDialog.show(context),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.byType(ModalDragHandle), findsNothing);
        final sheetRect = tester.getRect(find.byType(BottomSheet));
        expect(sheetRect.right, 1000);
        expect(sheetRect.bottom, 1600);
        expect(sheetRect.height, lessThan(800));
        expect(sheetRect.top, greaterThan(800));
      },
    );

    testWidgets(
      'AddEntryBottomSheet renders custom keypad, quick presets, and attach bill button',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: AddEntryBottomSheet(
                  partyId: 'party_1',
                  partyName: 'Sharma Traders',
                  initialType: EntryType.gave,
                ),
              ),
            ),
          ),
        );

        // Verify custom keypad and quick preset chips
        expect(find.text('+₹100'), findsOneWidget);
        expect(find.text('+₹500'), findsOneWidget);
        expect(find.text('+₹1000'), findsOneWidget);
        expect(find.text('+₹5000'), findsOneWidget);
        expect(find.text('Attach Bill'), findsOneWidget);
        expect(find.text('Save You Gave Entry'), findsOneWidget);

        // Test tapping preset chip
        await tester.tap(find.text('+₹500'));
        await tester.pump();
        expect(find.text('500'), findsOneWidget);

        // Test tapping keypad decimal point and digit
        await tester.ensureVisible(find.text('.'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('.'));
        await tester.pump();
        expect(find.text('500.'), findsOneWidget);

        await tester.tap(find.text('5'));
        await tester.pump();
        expect(find.text('500.5'), findsOneWidget);
      },
    );
  });
}
