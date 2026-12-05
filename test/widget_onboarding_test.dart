import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/home/widget_onboarding_gate.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:paypr/presentation/providers/profile_session_state.dart';
import 'package:paypr/presentation/providers/widget_onboarding_provider.dart';
import 'package:paypr/presentation/settings/widget_setup_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('com.paypr.app/widget_setup');
const _user = 'widget-onboarding-test';
const _workspace = 'first-workspace';
final _company = Company(
  id: _workspace,
  name: 'Personal',
  legalName: 'Personal',
  mode: CompanyMode.expenseTracker,
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
);

class _ReadySession extends ProfileSessionController {
  @override
  ProfileSessionState build() {
    final profile = WorkspaceProfileHeader(
      id: _workspace,
      name: _company.name,
      legalName: _company.name,
      type: ProfileType.expense,
      role: ProfileRole.owner,
      updatedAt: _company.updatedAt,
    );
    return ActiveProfileReadySessionState(
      userId: _user,
      activeProfile: profile,
      availableProfiles: [profile],
    );
  }
}

void main() {
  testWidgets('waits for another dialog to finish closing before prompting', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final activity = StreamController<bool>();
    addTearDown(activity.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'isInstalled' ? false : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeCompanyProvider.overrideWithValue(_company),
          sharedPreferencesProvider.overrideWithValue(prefs),
          profileSessionProvider.overrideWith(_ReadySession.new),
          widgetOnboardingProvider(
            _user,
          ).overrideWith((ref) => activity.stream),
        ],
        child: MaterialApp(
          navigatorObservers: [widgetOnboardingRouteObserver],
          home: Scaffold(
            body: WidgetOnboardingGate(
              dashboardVisible: true,
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Transaction entry'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Close entry'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('Open entry'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open entry'));
    await tester.pumpAndSettle();
    activity.add(true);
    await tester.pumpAndSettle();
    expect(find.text('Add home screen widget'), findsNothing);
    await tester.tap(find.text('Close entry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Add home screen widget'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Add home screen widget'), findsOneWidget);
    final dismiss = find.text('Maybe later');
    await tester.ensureVisible(dismiss);
    await tester.pumpAndSettle();
    await tester.tap(dismiss);
    await tester.pumpAndSettle();
    expect(
      prefs.getString(widgetOnboardingPreferenceKey(_user)),
      widgetOnboardingHandled,
    );
    expect(find.text('Add home screen widget'), findsNothing);
  });

  for (final (platform, method, accepted) in [
    (TargetPlatform.android, 'requestPin', false),
    (TargetPlatform.android, 'requestPin', true),
    (TargetPlatform.iOS, 'showInstructions', true),
  ]) {
    testWidgets('$platform setup handles $method returning $accepted', (
      tester,
    ) async {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
        call,
      ) async {
        calls.add(call.method);
        return call.method == method ? accepted : null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _channel,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showWidgetSetupDialog(context, _company),
                child: const Text('Widget setup'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Widget setup'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final preview = find.ancestor(
        of: find.text('• Food & Dining\n• Groceries\n• Travel'),
        matching: find.byType(AspectRatio),
      );
      expect(preview, findsOneWidget);
      expect(tester.getSize(preview).aspectRatio, closeTo(340 / 164, .01));
      final add = find.text('Add home screen widget');
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(calls, ['preview', method]);
      expect(
        find.textContaining('Open Widgets and find Paypr'),
        accepted ? findsNothing : findsOneWidget,
      );
      expect(find.text('Widget installed'), findsNothing);
    });
  }

  testWidgets('Android widget setup sheet can be swiped down', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showWidgetSetupDialog(context, _company),
              child: const Text('Widget setup'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Widget setup'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    await tester.flingFrom(
      tester.getRect(sheet).topCenter + const Offset(0, 16),
      const Offset(0, 260),
      1000,
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });
}
