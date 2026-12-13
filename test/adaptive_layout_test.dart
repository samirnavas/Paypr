import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/widgets/adaptive_layout.dart';
import 'package:paypr/core/widgets/adaptive_sheet.dart';
import 'package:paypr/core/widgets/adaptive_workspace_body.dart';

const _field = ValueKey('draft');
const _list = PageStorageKey('adaptive-list');

void main() {
  test('classifies logical width at the requested breakpoints', () {
    expect(AdaptiveLayout.classify(599.9), AdaptiveWidth.compact);
    expect(AdaptiveLayout.classify(600), AdaptiveWidth.medium);
    expect(AdaptiveLayout.classify(839.9), AdaptiveWidth.medium);
    expect(AdaptiveLayout.classify(840), AdaptiveWidth.expanded);
  });

  testWidgets('unfolding and resizing keep the route, selection, and scroll', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 820);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) => AdaptiveViewport(child: child!),
        home: const Scaffold(body: Text('Root')),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const _Workspace()),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    await tester.tap(find.text('Item 3'));
    await tester.drag(find.byKey(_list), const Offset(0, -330));
    await tester.pumpAndSettle();
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    final offset = scroll.pixels;

    tester.view.physicalSize = const Size(780, 440);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Detail 3'), findsNothing);
    expect(scroll.pixels, offset);

    tester.view.physicalSize = const Size(980, 760);
    await tester.pumpAndSettle();
    expect(find.text('Detail 3'), findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);

    const hinge = Rect.fromLTWH(480, 0, 20, 760);
    tester.view.displayFeatures = const [
      ui.DisplayFeature(
        bounds: hinge,
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(_list)).overlaps(hinge), isFalse);
    expect(find.byType(NavigationRail), findsNothing);
    expect(scroll.pixels, offset);

    tester.view.resetDisplayFeatures();
    tester.view.physicalSize = const Size(1440, 840);
    await tester.pumpAndSettle();
    expect(find.text('Detail 3'), findsOneWidget);
    expect(scroll.pixels, offset);
    expect(tester.takeException(), isNull);
  });

  testWidgets('half-open horizontal fold keeps content above the obstruction', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(850, 1000);
    tester.view.displayFeatures = const [
      ui.DisplayFeature(
        bounds: Rect.fromLTWH(0, 540, 850, 0),
        type: ui.DisplayFeatureType.fold,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => AdaptiveViewport(child: child!),
        home: const Scaffold(body: SizedBox.expand(key: ValueKey('safe-pane'))),
      ),
    );
    expect(tester.getRect(find.byKey(const ValueKey('safe-pane'))).bottom, 540);
  });

  testWidgets(
    'side sheet keeps a draft and focus through keyboard and resize',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 800);
      addTearDown(tester.view.reset);
      var attempts = 0;
      var discard = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAdaptiveSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  resizable: true,
                  isDismissible: false,
                  edge: AdaptiveSheetEdge.right,
                  confirmDismiss: () async {
                    attempts++;
                    return discard;
                  },
                  builder: (_) => const Padding(
                    padding: EdgeInsets.all(16),
                    child: TextField(key: _field),
                  ),
                ),
                child: const Text('Open draft'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open draft'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(12, 12));
      await tester.pumpAndSettle();
      expect(attempts, 0);
      await tester.enterText(find.byKey(_field), 'Unsaved draft');
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editable),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(find.text('Unsaved draft'), findsOneWidget);
      final panel = find.byType(BottomSheet);
      final bounds = tester.getRect(panel);
      expect(bounds.right, 1280);
      expect(bounds.bottom, 560);
      final dragHandle = find.bySemanticsLabel('Drag to dismiss panel');
      expect(tester.getRect(dragHandle).bottom, bounds.bottom);

      await tester.dragFrom(Offset(bounds.left + 5, 100), const Offset(-90, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(panel).width, greaterThan(bounds.width));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(find.byKey(_field), findsOneWidget);

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      discard = true;
      await tester.dragFrom(tester.getCenter(dragHandle), const Offset(180, 0));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.byKey(_field), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the light rail shows the page background', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(850, 880);
    addTearDown(tester.view.reset);
    const pageColor = Color(0xFFF2F0FA);
    const darkRailColor = Color(0xFF202124);

    Widget app(Brightness brightness) => MaterialApp(
      theme: ThemeData(
        brightness: brightness,
        scaffoldBackgroundColor: pageColor,
        navigationRailTheme: const NavigationRailThemeData(
          backgroundColor: darkRailColor,
        ),
      ),
      home: const _Workspace(),
    );

    await tester.pumpWidget(app(Brightness.light));
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).backgroundColor,
      Colors.transparent,
    );

    await tester.pumpWidget(app(Brightness.dark));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).backgroundColor,
      isNull,
    );
  });

  testWidgets('wide iOS uses Cupertino sidebar controls', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(950, 620);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          platform: TargetPlatform.iOS,
          brightness: Brightness.dark,
        ),
        home: const _Workspace(),
      ),
    );
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(CupertinoButton), findsNWidgets(2));
    await tester.tap(find.byTooltip('Transactions'));
    await tester.pumpAndSettle();
    expect(find.text('Detail 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _Workspace extends StatefulWidget {
  const _Workspace();

  @override
  State<_Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<_Workspace> {
  int selected = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: AdaptiveWorkspaceBody(
      destinations: const [
        NavigationDestination(icon: Icon(Icons.home), label: 'Home'),
        NavigationDestination(icon: Icon(Icons.receipt), label: 'Transactions'),
      ],
      iosItems: const [
        BottomNavigationBarItem(icon: Icon(CupertinoIcons.home), label: 'Home'),
        BottomNavigationBarItem(
          icon: Icon(CupertinoIcons.list_bullet),
          label: 'Transactions',
        ),
      ],
      selectedIndex: selected == 1 ? 1 : 0,
      onSelected: (value) => setState(() => selected = value),
      content: AdaptiveListDetail(
        list: ListView.builder(
          key: _list,
          itemExtent: 56,
          itemCount: 60,
          itemBuilder: (_, index) => ListTile(
            title: Text('Item $index'),
            onTap: () => setState(() => selected = index),
          ),
        ),
        detail: Center(child: Text('Detail $selected')),
      ),
    ),
  );
}
