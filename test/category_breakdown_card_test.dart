import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/presentation/expense/widgets/category_breakdown_card.dart';

void main() {
  testWidgets('Shows a proportional bar and expands the ranked categories', (
    tester,
  ) async {
    const totals = {
      'Vehicle': 800,
      'Food': 23000,
      'Utilities': 58000,
      'Other expenses': 200,
      'Tea': 13000,
      'Petrol': 5000,
      'Unused': 0,
    };
    final date = DateTime(2026, 11);
    var overviewTaps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: CategoryBreakdownCard(
                categoryTotalsInCents: totals,
                categories: [
                  for (final name in totals.keys)
                    AccountModel(
                      id: name,
                      companyId: 'personal',
                      code: name,
                      name: name,
                      type: AccountType.expense,
                      createdAt: date,
                      updatedAt: date,
                    ),
                ],
                currencyCode: 'INR',
                onOverviewTap: () => overviewTaps++,
              ),
            ),
          ),
        ),
      ),
    );

    final bar = find.bySemanticsLabel('Share of spending');
    final segments = find.descendant(
      of: bar,
      matching: find.byType(ColoredBox),
    );
    expect(segments, findsNWidgets(4));
    final colors = Theme.of(tester.element(bar)).colorScheme;
    expect(
      tester.widgetList<ColoredBox>(segments).map((segment) => segment.color),
      [
        colors.primary,
        colors.tertiary,
        colors.secondary,
        colors.inverseSurface,
      ],
    );
    final usableWidth = tester.getSize(bar).width - 6;
    for (final (index, share) in [0.58, 0.23, 0.13, 0.06].indexed) {
      final segment = segments.at(index);
      expect(tester.getSize(segment).height, 20);
      expect(tester.getSize(segment).width, closeTo(usableWidth * share, 0.01));
      expect(
        find.descendant(
          of: segment,
          matching: find.text('${(share * 100).round()}%'),
        ),
        findsOneWidget,
      );
      final segmentColor = tester.widget<ColoredBox>(segment).color;
      final matchingBadge = find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).shape == BoxShape.circle &&
            (widget.decoration! as BoxDecoration).color == segmentColor,
      );
      expect(matchingBadge, index < 3 ? findsOneWidget : findsNothing);
      if (index > 0) {
        expect(
          tester.getTopLeft(segment).dx -
              tester.getTopRight(segments.at(index - 1)).dx,
          closeTo(2, 0.01),
        );
      }
    }
    expect(find.text('₹ 1,000'), findsNothing);
    expect(find.text('Petrol'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Utilities')).dy,
      lessThan(tester.getTopLeft(find.text('Food')).dy),
    );

    await tester.tap(find.text('Category Breakdown'));
    await tester.tap(bar);
    expect(overviewTaps, 2);

    await tester.tap(find.text('Show more'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns,
      0.25,
    );
    expect(overviewTaps, 2);
    expect(find.text('Petrol'), findsOneWidget);
    expect(find.text('Vehicle'), findsOneWidget);
    expect(find.text('Other expenses'), findsOneWidget);
    expect(find.text('Unused'), findsNothing);

    await tester.tap(find.text('Show less'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns,
      0,
    );
    expect(find.text('Petrol'), findsNothing);
  });
}
