import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paypr/core/network/drift_workspace_replica.dart';
import 'package:paypr/core/network/sync_engine.dart';
import 'package:paypr/core/network/workspace_sync_engine.dart';
import 'package:paypr/core/widgets/adaptive_button.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/mock/mock_auth_repository.dart';
import 'package:paypr/data/repositories/supabase_auth_repository.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/auth/app_root_gate.dart';
import 'package:paypr/presentation/auth/phone_input_screen.dart';
import 'package:paypr/presentation/auth/first_use_setup_screen.dart';
import 'package:paypr/presentation/auth/profile_selector_screen.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:paypr/presentation/providers/profile_session_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  const testUserUuid = '550e8400-e29b-41d4-a716-446655440000';
  const testJwt =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI1NTBlODQwMC1lMjliLTQxZDQtYTcxNi00NDY2NTU0NDAwMDAiLCJpYXQiOjE1MTYyMzkwMjJ9.mock_signature';

  group('Signup Flow and Authentication Identity Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
      '1. Signup screen does NOT have Business Ledger / Expense Tracker selector',
      (tester) async {
        final mockAuth = MockAuthRepository(
          isAuthenticated: false,
          userId: null,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [authRepositoryProvider.overrideWithValue(mockAuth)],
            child: const MaterialApp(
              home: PhoneInputScreen(initialMode: AuthMode.signUp),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify Sign Up / Login switcher exists and Phone OTP is removed
        expect(find.text('Sign Up'), findsWidgets);
        expect(find.text('Sign In'), findsWidgets);
        expect(find.text('Phone OTP'), findsNothing);
        expect(find.text('+91'), findsNothing);

        // Ensure we are in Sign Up mode (Create Account)
        expect(find.text('Create Account'), findsOneWidget);
        expect(find.text('Paypr'), findsOneWidget);
        expect(find.text('Secure Cloud Accounting & Sync'), findsOneWidget);
        expect(find.text('Already have an account? Login'), findsNothing);
        expect(
          find.widgetWithText(OutlinedButton, 'Continue with Google'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(
            TextButton,
            'Continue as guest for offline access',
          ),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Show password'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(
                find.descendant(
                  of: find.byKey(const Key('auth_password_field')),
                  matching: find.byType(TextField),
                ),
              )
              .obscureText,
          isFalse,
        );

        // Verify personal details inputs exist
        expect(find.byKey(const Key('signup_name_field')), findsOneWidget);
        expect(find.byKey(const Key('auth_email_field')), findsOneWidget);
        expect(find.byKey(const Key('auth_password_field')), findsOneWidget);

        // Verify that profile type selector does NOT exist on the signup screen
        expect(find.text('Profile Type:'), findsNothing);
        expect(find.text('Business Ledger'), findsNothing);
        expect(find.text('Expense Tracker'), findsNothing);
      },
    );

    test('2. Successful authentication exposes real Supabase UUID (not email/phone/usr_default)',
        () async {
      final mockAuth = MockAuthRepository(
        isAuthenticated: false,
        userId: testUserUuid,
      );

      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(mockAuth),
        ],
      );
      addTearDown(container.dispose);

      final authNotifier = container.read(authControllerProvider.notifier);

      final result = await authNotifier.signUpWithEmailAndPassword(
        email: 'user@example.com',
        password: 'securePassword123',
        name: 'Jane Doe',
      );

      expect(result.isSuccess, isTrue);
      expect(result.requiresEmailConfirmation, isFalse);

      final authState = container.read(authControllerProvider);
      expect(authState.isAuthenticated, isTrue);

      // UUID verification
      expect(authState.userId, isNotNull);
      expect(authState.userId, equals(testUserUuid));
      expect(uuidRegex.hasMatch(authState.userId!), isTrue);

      // Ensure email/phone are never used as user ID
      expect(authState.userId, isNot(equals('user@example.com')));
      expect(authState.userId, isNot(equals('usr_default')));
      expect(authState.userId, isNot(startsWith('usr_supa_')));
      expect(authState.email, equals('user@example.com'));
      expect(authState.userName, equals('Jane Doe'));
    });

    testWidgets(
      '3. Signup requiring email confirmation does NOT mark user as authenticated',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final mockAuth = MockAuthRepository(
          isAuthenticated: false,
          requiresEmailConfirmationOnSignUp: true,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [authRepositoryProvider.overrideWithValue(mockAuth)],
            child: const MaterialApp(
              home: PhoneInputScreen(initialMode: AuthMode.signUp),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Screen starts in Sign Up mode by default
        expect(find.text('Create Account'), findsOneWidget);

        // Sign-up must reject weak passwords and mismatched confirmation.
        await tester.enterText(
          find.byKey(const Key('signup_name_field')),
          'John Smith',
        );
        await tester.enterText(
          find.byKey(const Key('auth_email_field')),
          'john@example.com',
        );
        final password = find.byKey(const Key('auth_password_field'));
        final confirmation = find.byKey(
          const Key('signup_confirm_password_field'),
        );
        final createAccount = find.widgetWithText(
          AdaptiveButton,
          'Create Account',
        );
        expect(find.text('At least 8 characters'), findsOneWidget);
        expect(confirmation, findsOneWidget);

        Future<void> submit() async {
          await tester.ensureVisible(createAccount);
          await tester.tap(createAccount);
          await tester.pumpAndSettle();
        }

        await tester.enterText(password, 'Short12');
        await submit();
        expect(
          find.text('Password must be at least 8 characters'),
          findsOneWidget,
        );

        await tester.enterText(password, 'passphrase');
        await submit();
        expect(
          find.text('Password must include an uppercase letter'),
          findsOneWidget,
        );

        await tester.enterText(password, 'Passphrase');
        await tester.enterText(confirmation, 'different password');
        await submit();
        expect(find.text('Passwords do not match'), findsOneWidget);

        await tester.enterText(confirmation, 'Passphrase');
        await submit();
        expect(find.text('Verify Your Email'), findsOneWidget);
        expect(find.text('john@example.com'), findsOneWidget);
        expect(find.textContaining('Resend code in '), findsOneWidget);
        expect(mockAuth.isAuthenticated, isFalse);
        expect(mockAuth.currentSessionToken, isNull);

        await tester.enterText(
          find.byKey(const Key('verification_code_field')),
          '111111',
        );
        await tester.tap(find.text('Verify'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('invalid, expired, or already used'),
          findsOneWidget,
        );
        expect(mockAuth.isAuthenticated, isFalse);

        await tester.tap(find.text('Change email address'));
        await tester.pumpAndSettle();
        expect(find.text('Create Account'), findsOneWidget);
      },
    );

    testWidgets(
      '3b. Sign Up / Login switcher toggles between Create Account and Login views',
      (tester) async {
        final mockAuth = MockAuthRepository(
          isAuthenticated: false,
          userId: null,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [authRepositoryProvider.overrideWithValue(mockAuth)],
            child: const MaterialApp(home: PhoneInputScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Initially in Sign In mode
        expect(find.widgetWithText(AdaptiveButton, 'Sign In'), findsOneWidget);
        expect(find.byKey(const Key('signup_name_field')), findsNothing);

        // Switch to Sign Up tab via segmented control
        await tester.tap(find.text('Sign Up').first);
        await tester.pumpAndSettle();

        // In Sign Up mode: Full Name field and Create Account button present
        expect(find.text('Create Account'), findsOneWidget);
        expect(find.byKey(const Key('signup_name_field')), findsOneWidget);

        // Switch back to Login tab via segmented control
        await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
        await tester.pumpAndSettle();

        // In Login mode: no Full Name field, Login button present
        expect(find.byKey(const Key('signup_name_field')), findsNothing);
        expect(
          find.byKey(const Key('signup_confirm_password_field')),
          findsNothing,
        );
        expect(find.byKey(const Key('auth_email_field')), findsOneWidget);
        expect(find.byKey(const Key('auth_password_field')), findsOneWidget);
        expect(find.text('At least 8 characters'), findsNothing);
        expect(find.widgetWithText(AdaptiveButton, 'Sign In'), findsOneWidget);
        final forgotPassword = find.widgetWithText(
          TextButton,
          'Forgot password?',
        );
        expect(forgotPassword, findsOneWidget);
        expect(find.byIcon(Icons.login_rounded), findsOneWidget);
        expect(
          find.text('Continue as guest for offline access'),
          findsOneWidget,
        );
        final password = find.byKey(const Key('auth_password_field'));
        expect(
          tester.getTopRight(forgotPassword).dx,
          tester.getTopRight(password).dx,
        );
        expect(
          tester.getTopLeft(forgotPassword).dy,
          tester.getBottomLeft(password).dy,
        );
        await tester.ensureVisible(forgotPassword);
        await tester.tap(forgotPassword);
        await tester.pumpAndSettle();
        expect(find.text('Forgot password'), findsOneWidget);
        expect(find.text('Send code'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Switch back to Sign Up using the connected group
        await tester.tap(find.widgetWithText(FilledButton, 'Sign Up'));
        await tester.pumpAndSettle();

        // Back in Sign Up mode
        expect(find.text('Create Account'), findsOneWidget);
        expect(find.byKey(const Key('signup_name_field')), findsOneWidget);
        expect(
          find.widgetWithText(AdaptiveButton, 'Create Account'),
          findsOneWidget,
        );
        expect(forgotPassword, findsNothing);
        expect(
          find.text('Continue as guest for offline access'),
          findsOneWidget,
        );
      },
    );

    test('4. No fake JWT or synthetic authenticated state allowed', () async {
      final prefs = await SharedPreferences.getInstance();

      // Seed with synthetic / fake legacy credentials
      await prefs.setString('supabase_auth_user_id', 'usr_supa_bad_email_at_com');
      await prefs.setString('supabase_auth_session_token', 'jwt_fake_token_123456');

      final repo = SupabaseAuthRepository(prefs: prefs);

      // Must NOT treat fake JWT or synthetic user ID as authenticated
      expect(repo.isAuthenticated, isFalse);
      expect(repo.currentUserId, isNull);
      expect(repo.currentSessionToken, isNull);

      // Must purge fake credentials from prefs
      expect(prefs.getString('supabase_auth_user_id'), isNull);
      expect(prefs.getString('supabase_auth_session_token'), isNull);

      // Valid Supabase credentials, on the other hand, preserve legitimate offline access
      await prefs.setString('supabase_auth_user_id', testUserUuid);
      await prefs.setString('supabase_auth_session_token', testJwt);

      final validRepo = SupabaseAuthRepository(prefs: prefs);
      expect(validRepo.isAuthenticated, isTrue);
      expect(validRepo.currentUserId, equals(testUserUuid));
      expect(validRepo.currentSessionToken, equals(testJwt));
    });

    test('5. Login with zero, one, and multiple profiles lifecycle', () async {
      final db = AppDatabase(NativeDatabase.memory(), testUserUuid);
      final syncEngine = SyncEngine(db: db);
      final profileRepo = DriftProfileRepository(db: db, syncEngine: syncEngine);

      final mockAuth = MockAuthRepository(
        isAuthenticated: true,
        userId: testUserUuid,
      );

      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(mockAuth),
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(syncEngine),
          profileRepositoryProvider.overrideWithValue(profileRepo),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });

      final controller = container.read(profileSessionProvider.notifier);

      // (a) ZERO PROFILES: Account has no profiles -> transitions to OnboardingRequiredSessionState
      await controller.loadProfilesForUser(testUserUuid, isLogin: true);
      final stateZero = container.read<ProfileSessionState>(profileSessionProvider);

      expect(stateZero, isA<OnboardingRequiredSessionState>());
      expect((stateZero as OnboardingRequiredSessionState).userId, equals(testUserUuid));

      // Ensure no company was created silently in DB
      final initialProfiles = await profileRepo.getAccessibleProfiles(testUserUuid);
      expect(initialProfiles, isEmpty);

      // (b) ONE PROFILE: Create first profile
      final p1 = await profileRepo.createProfile(
        name: 'Personal Finances',
        type: ProfileType.expense,
        accountId: testUserUuid,
      );
      expect(p1.id, isNotEmpty);
      expect(p1.type, equals(ProfileType.expense));

      await controller.loadProfilesForUser(testUserUuid, isLogin: true);
      final stateOne = container.read<ProfileSessionState>(profileSessionProvider);

      expect(stateOne, isA<ActiveProfileReadySessionState>());
      final singleState = stateOne as ActiveProfileReadySessionState;
      expect(singleState.activeProfile.id, equals(p1.id));
      expect(singleState.availableProfiles.length, equals(1));

      // (c) MULTIPLE PROFILES: Create second profile
      final p2 = await profileRepo.createProfile(
        name: 'Acme Traders',
        type: ProfileType.ledger,
        accountId: testUserUuid,
      );
      expect(p2.id, isNotEmpty);
      expect(p2.type, equals(ProfileType.ledger));

      await controller.loadProfilesForUser(testUserUuid, isLogin: true);
      final stateMulti = container.read<ProfileSessionState>(profileSessionProvider);

      // Since last_active_profile wasn't cached, shows ProfileSelectionRequiredSessionState
      expect(stateMulti, isA<ProfileSelectionRequiredSessionState>());
      final multiState = stateMulti as ProfileSelectionRequiredSessionState;
      expect(multiState.profiles.length, equals(2));
      expect(multiState.profiles.any((p) => p.id == p1.id), isTrue);
      expect(multiState.profiles.any((p) => p.id == p2.id), isTrue);
    });

    test('An uncached workspace stays loading until its first sync completes', () async {
      final db = AppDatabase(NativeDatabase.memory(), testUserUuid);
      final gateway = _PausedWorkspaceGateway(testUserUuid);
      final syncEngine = SyncEngine(
        db: db,
        activeUserId: testUserUuid,
        workspaceSync: WorkspaceSyncEngine(
          db: db,
          gateway: gateway,
          replica: DriftWorkspaceReplica(db),
        ),
      );
      final profile = WorkspaceProfileHeader(
        id: '550e8400-e29b-41d4-a716-446655440001',
        name: 'Personal Finances',
        legalName: 'Personal Finances',
        type: ProfileType.expense,
        role: ProfileRole.owner,
        updatedAt: DateTime.now(),
      );
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(
            MockAuthRepository(isAuthenticated: true, userId: testUserUuid),
          ),
          appDatabaseProvider.overrideWithValue(db),
          syncEngineProvider.overrideWithValue(syncEngine),
          profileRepositoryProvider.overrideWithValue(
            _ExistingWorkspaceRepo(db: db, syncEngine: syncEngine, profile: profile),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        syncEngine.dispose();
        await db.close();
      });

      final controller = container.read(profileSessionProvider.notifier);
      final load = controller.loadProfilesForUser(testUserUuid, isLogin: true);
      expect(await gateway.started.future, profile.id);
      expect(
        container.read(profileSessionProvider),
        isA<LoadingProfilesSessionState>()
            .having((state) => state.syncingWorkspaceName, 'workspace', profile.name),
      );

      gateway.finish.complete();
      await load;
      expect(container.read(profileSessionProvider), isA<ActiveProfileReadySessionState>());
      expect(await syncEngine.workspaceSync!.checkpoint(profile.id), BigInt.zero);
    });

    testWidgets('Cached session restoration has no sync progress bar', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const LoadingProfilesSessionState(testUserUuid),
              ),
            ),
          ],
          child: const MaterialApp(home: AppRootGate()),
        ),
      );
      expect(find.text('Fetching your data…'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('Initial workspace download shows a progress bar', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const LoadingProfilesSessionState(
                  testUserUuid,
                  syncingWorkspaceName: 'Personal Finances',
                ),
              ),
            ),
          ],
          child: const MaterialApp(home: AppRootGate()),
        ),
      );
      expect(find.text('Fetching your data…'), findsOneWidget);
      expect(find.textContaining('Personal Finances'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      ).value, isNull);
    });

    testWidgets('6. AppRootGate renders Onboarding when zero profiles exist',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                const OnboardingRequiredSessionState(testUserUuid),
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

    testWidgets('7. AppRootGate renders ProfileSelectorScreen when multiple profiles exist',
        (tester) async {
      final profiles = [
        WorkspaceProfileHeader(
          id: 'prf_1',
          name: 'Personal Wallet',
          legalName: 'Personal Wallet',
          type: ProfileType.expense,
          role: ProfileRole.owner,
          updatedAt: DateTime.now(),
        ),
        WorkspaceProfileHeader(
          id: 'prf_2',
          name: 'Enterprise Co',
          legalName: 'Enterprise Co Ltd',
          type: ProfileType.ledger,
          role: ProfileRole.owner,
          updatedAt: DateTime.now(),
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileSessionProvider.overrideWith(
              () => _MockProfileSessionController(
                ProfileSelectionRequiredSessionState(
                  userId: testUserUuid,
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
      expect(find.text('Personal Wallet'), findsOneWidget);
      expect(find.text('Enterprise Co'), findsOneWidget);
    });
  });
}

class _MockProfileSessionController extends ProfileSessionController {
  final ProfileSessionState initialState;
  _MockProfileSessionController(this.initialState);

  @override
  ProfileSessionState build() => initialState;
}

class _ExistingWorkspaceRepo extends DriftProfileRepository {
  _ExistingWorkspaceRepo({required super.db, required super.syncEngine, required this.profile});

  final WorkspaceProfileHeader profile;

  @override
  Future<List<WorkspaceProfileHeader>> getAccessibleProfiles(String id) async => [];

  @override
  Future<List<WorkspaceProfileHeader>> syncAndLoadRemoteWorkspaces(String id) async =>
      [profile];
}

class _PausedWorkspaceGateway implements WorkspaceCommandGateway {
  _PausedWorkspaceGateway(this.userId);

  final String userId;
  final started = Completer<String>();
  final finish = Completer<void>();

  @override
  WorkspaceSyncSession get session => (userId: userId, generation: 'test');

  @override
  Future<SyncJson> pull(String workspace, String after) async =>
      {'status': 'ok', 'head': '0', 'batches': []};

  @override
  Future<SyncJson> snapshot(String workspace) async {
    started.complete(workspace);
    await finish.future;
    return {
      'protocol': 1,
      'head': '0',
      'workspace': {
        'id': workspace,
        'owner_user_id': userId,
        'workspace_type': 'expense',
        'lifecycle_state': 'active',
        'name': 'Personal Finances',
        'currency_code': 'INR',
        'created_at': '2026-11-01T00:00:00Z',
        'updated_at': '2026-11-01T00:00:00Z',
        'revision': 1,
      },
      'tables': <String, dynamic>{},
    };
  }

  @override
  Future<SyncJson> submit(String workspace, String id, String kind, SyncJson data) =>
      throw UnsupportedError('This test only downloads a workspace.');
}
