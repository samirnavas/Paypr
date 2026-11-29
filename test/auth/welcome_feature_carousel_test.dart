import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/theme/android_theme.dart';
import 'package:paypr/core/widgets/paypr_logo.dart';
import 'package:paypr/presentation/auth/first_use_setup_screen.dart';
import 'package:paypr/presentation/auth/welcome_feature_carousel.dart';

void main() {
  testWidgets('swipes through all previews and wraps in both directions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dynamicScheme = ColorScheme.fromSeed(seedColor: Colors.teal);
    await tester.pumpWidget(
      MaterialApp(
        theme: AndroidTheme.getTheme(dynamicColorScheme: dynamicScheme),
        home: const PayprWelcomeScreen(),
      ),
    );

    final carousel = find.byType(WelcomeFeatureCarousel);
    final logo = find.byType(PayprLogo);
    final brandName = find.text('Paypr');
    final description = find.textContaining('Track expenses, see');
    final headline = find.text('Make sense of your money.');
    final start = find.text('Get started');
    final startButton = find.widgetWithText(FilledButton, 'Get started');
    final gapAbove =
        tester.getTopLeft(carousel).dy - tester.getBottomLeft(description).dy;
    final gapBelow =
        tester.getTopLeft(startButton).dy - tester.getBottomLeft(carousel).dy;
    expect(gapAbove, greaterThanOrEqualTo(20));
    expect(gapBelow, greaterThanOrEqualTo(20));
    expect((gapAbove - gapBelow).abs(), lessThanOrEqualTo(2));
    expect(tester.getTopLeft(logo).dy, closeTo(24, 1));
    expect(tester.getTopLeft(logo).dx, closeTo(tester.getTopLeft(headline).dx, 1));
    expect(
      tester.getCenter(brandName).dy,
      closeTo(tester.getCenter(logo).dy, 2),
    );
    expect(logo.hitTestable(), findsOneWidget);

    final svg = tester.widget<SvgPicture>(
      find.descendant(of: logo, matching: find.byType(SvgPicture)),
    );
    final loader = svg.bytesLoader as SvgAssetLoader;
    expect(
      loader.colorMapper?.substitute(
        null,
        'path',
        'fill',
        const Color(0xFF61EE66),
      ),
      dynamicScheme.primary,
    );

    final stationaryElements = [logo, brandName, headline, start];
    final originalPositions = stationaryElements
        .map(tester.getTopLeft)
        .toList();

    expect(find.text('Total Spent This Month').hitTestable(), findsOneWidget);
    for (final (offset, summary) in [
      (144.0, 'Upcoming transactions'),
      (-144.0, 'Total Spent This Month'),
      (-144.0, 'Total balance'),
      (-144.0, 'Left to spend'),
      (-144.0, 'Upcoming transactions'),
      (-144.0, 'Total Spent This Month'),
    ]) {
      await tester.dragFrom(
        tester.getTopLeft(carousel) + const Offset(170, 92),
        Offset(offset, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text(summary).hitTestable(), findsOneWidget);
      expect(stationaryElements.map(tester.getTopLeft), originalPositions);
    }
  });

  testWidgets('pagination works with reduced motion and large iOS text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          platform: TargetPlatform.iOS,
          brightness: Brightness.dark,
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(2.4),
          ),
          child: child!,
        ),
        home: const PayprWelcomeScreen(),
      ),
    );

    final automation = find.bySemanticsLabel('Automation, 4 of 4');
    await tester.ensureVisible(automation);
    await tester.pumpAndSettle();
    await tester.tap(automation);
    await tester.pump();
    expect(find.bySemanticsLabel('Feature 4 of 4'), findsOneWidget);
    expect(find.bySemanticsLabel('Feature 1 of 4'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.bySemanticsLabel('Feature 1 of 4'), findsOneWidget);

    final start = find.text('Get started');
    await tester.ensureVisible(start);
    await tester.pumpAndSettle();
    expect(start.hitTestable(), findsOneWidget);
  });
}
