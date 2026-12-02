import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/widgets/paypr_logo.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/auth/app_root_gate.dart';
import 'package:paypr/presentation/auth/first_use_setup_screen.dart';
import 'package:paypr/presentation/auth/profile_onboarding_screen.dart';
import 'package:paypr/presentation/auth/profile_selector_screen.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/ledger_creation_provider.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:paypr/presentation/providers/profile_session_state.dart';
import 'package:paypr/presentation/providers/workspace_appearance.dart';
import 'package:paypr/presentation/widgets/active_profile_indicator_pill.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Account & Profile UI Integration Tests', () {
    testWidgets('AppRootGate displays PayprWelcomeScreen when unauthenticated',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const UnauthenticatedSessionState(),
              ),
            ),
          ],
          child: const MaterialApp(
            home: AppRootGate(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PayprWelcomeScreen), findsOneWidget);
    });

    testWidgets('AppRootGate displays loading screen when LoadingProfilesSessionState',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const LoadingProfilesSessionState(
                  'usr_test',
                  syncingWorkspaceName: 'Personal',
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: AppRootGate(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(PayprLogo), findsOneWidget);
      expect(find.text('Fetching your data…'), findsOneWidget);
    });

    testWidgets('AppRootGate routes to FirstUseSetupScreen when onboarding is required',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const OnboardingRequiredSessionState('usr_new'),
              ),
            ),
          ],
          child: const MaterialApp(
            home: AppRootGate(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FirstUseSetupScreen), findsOneWidget);
    });

    testWidgets('AppRootGate routes to ProfileSelectorScreen when multiple profiles exist',
        (tester) async {
      final profiles = [
        WorkspaceProfileHeader(
          id: 'prf_exp_01',
          name: 'Personal Expenses',
          legalName: 'Personal Expenses',
          type: ProfileType.expense,
          role: ProfileRole.owner,
          currencyCode: 'INR',
          updatedAt: DateTime.now(),
        ),
        WorkspaceProfileHeader(
          id: 'prf_led_01',
          name: 'Acme Traders',
          legalName: 'Acme Traders LLP',
          type: ProfileType.ledger,
          role: ProfileRole.admin,
          currencyCode: 'INR',
          gstin: '29ABCDE1234F1Z5',
          updatedAt: DateTime.now(),
        ),
      ];

      SharedPreferences.setMockInitialValues({
        workspaceAppearanceKey('usr_test', 'prf_exp_01'): ['primary', 'home'],
        workspaceAppearanceKey('usr_test', 'prf_led_01'): ['secondary', 'bank'],
      });
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                ProfileSelectionRequiredSessionState(
                  userId: 'usr_test',
                  profiles: profiles,
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: AppRootGate(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ProfileSelectorScreen), findsOneWidget);
      expect(find.text('Personal Expenses'), findsOneWidget);
      expect(find.text('Acme Traders'), findsOneWidget);
      expect(find.byIcon(Icons.home_outlined), findsOneWidget);
      expect(find.byIcon(Icons.account_balance_outlined), findsOneWidget);
      expect(find.text('EXPENSE'), findsOneWidget);
      expect(find.text('LEDGER'), findsOneWidget);
      expect(find.text('Role: Owner'), findsOneWidget);
      expect(find.text('Role: Administrator'), findsOneWidget);
      expect(find.text('+ Create New Workspace'), findsOneWidget);
    });

    testWidgets('Ledger creation can be enabled and disabled during development',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: ProfileOnboardingScreen(userId: 'usr_test'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Starts in Expense mode by default
      expect(find.text('Personal & Expense'), findsOneWidget);
      expect(find.text('Workspace name'), findsOneWidget);
      expect(find.text('INR · Indian rupee (₹)'), findsOneWidget);
      expect(find.text('GSTIN (optional)'), findsNothing);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ProfileOnboardingScreen)),
      );
      final flag = container.read(ledgerCreationEnabledProvider.notifier);
      await flag.setEnabled(false);
      await tester.pumpAndSettle();

      final disabledLedger = find.widgetWithText(
        FilledButton,
        'Ledger coming soon',
      );
      expect(tester.widget<FilledButton>(disabledLedger).onPressed, isNull);

      expect(find.text('Workspace name'), findsOneWidget);
      expect(find.text('Business details'), findsNothing);

      final iconPicker = find.byTooltip('Change profile icon');
      await tester.ensureVisible(iconPicker);
      await tester.tap(iconPicker);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.home_outlined), findsOneWidget);
      final colorPicker = find.byTooltip('Tertiary workspace color');
      await tester.ensureVisible(colorPicker);
      await tester.tap(colorPicker);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      await flag.setEnabled(true);
      await tester.pumpAndSettle();
      final ledger = find.text('Ledger');
      await tester.ensureVisible(ledger);
      await tester.tap(ledger);
      await tester.pumpAndSettle();
      expect(find.text('Business details'), findsOneWidget);
    });

    testWidgets('ActiveProfileIndicatorPill shows active workspace name and domain badge',
        (tester) async {
      final activeProfile = WorkspaceProfileHeader(
        id: 'prf_led_01',
        name: 'Apex Enterprises',
        legalName: 'Apex Enterprises',
        type: ProfileType.ledger,
        role: ProfileRole.owner,
        currencyCode: 'INR',
        updatedAt: DateTime.now(),
      );

      SharedPreferences.setMockInitialValues({
        workspaceAppearanceKey('usr_test', activeProfile.id): [
          'tertiary',
          '🌱',
        ],
      });
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                ActiveProfileReadySessionState(
                  userId: 'usr_test',
                  activeProfile: activeProfile,
                  availableProfiles: [activeProfile],
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Center(
                child: ActiveProfileIndicatorPill(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Apex Enterprises'), findsOneWidget);
      expect(find.byIcon(Icons.savings_outlined), findsOneWidget);
      expect(find.text('BUSINESS'), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
    });

    testWidgets('AppRootGate renders error view with Revoked Access message when unauthorized',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const SessionErrorState(
                  'Access Revoked: Your access to this workspace has been removed.',
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: AppRootGate(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Access Revoked'), findsWidgets);
      expect(find.text('Choose Another Workspace'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Log Out'), findsOneWidget);
    });
  });
}

class _MockProfileSessionController extends ProfileSessionController {
  final ProfileSessionState initialState;

  _MockProfileSessionController(this.initialState);

  @override
  ProfileSessionState build() => initialState;
}
