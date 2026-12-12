import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/network/sync_engine.dart';
import 'package:paypr/core/theme/android_theme.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/mock/mock_auth_repository.dart';
import 'package:paypr/data/models/account_model.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/auth/app_root_gate.dart';
import 'package:paypr/presentation/auth/first_use_setup_screen.dart';
import 'package:paypr/presentation/auth/phone_input_screen.dart';
import 'package:paypr/presentation/home/home_shell.dart';
import 'package:paypr/presentation/home/widget_onboarding_gate.dart';
import 'package:paypr/presentation/ledger/ledger_home_view.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/budget_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/expense_providers.dart';
import 'package:paypr/presentation/providers/profile_provider.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _user = '01aa0000-0000-4000-8000-000000000001';
const _otherUser = '01aa0000-0000-4000-8000-000000000002';
const _captureKey = Key('onboarding_capture');
final _previewFont = Platform.environment['LEDGER_ONBOARDING_FONT'];
bool _loadedPreviewFont = false;

class _TestAuth extends AuthController {
  _TestAuth(this.authenticated);
  final bool authenticated;

  @override
  AuthState build() => authenticated
      ? const AuthState(
          userId: _user,
          isAuthenticated: true,
          userName: 'LedgerPulse Tester',
        )
      : const AuthState();
}

class _GuestLoginRepository extends MockAuthRepository {
  _GuestLoginRepository() : super(isAuthenticated: false, userId: _user);

  @override
  Future<bool> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    if (password == 'wrong-password') return false;
    return super.signInWithEmailAndPassword(email: email, password: password);
  }
}

class _LocalSync extends SyncEngine {
  _LocalSync({required super.db});

  @override
  void triggerBackgroundSync({
    String? companyId,
    Duration debounceDelay = Duration.zero,
  }) {}

  @override
  Future<SyncResult> syncAll({String? companyId}) async =>
      SyncResult(status: SyncEngineStatus.error, errorMessage: 'Offline test');
}

class _SetupRepo extends DriftProfileRepository {
  _SetupRepo({required super.db, required super.syncEngine});
  bool offline = false;
  bool failWorkspaceOnce = false;
  int remoteLoads = 0;

  @override
  Future<List<WorkspaceProfileHeader>> getAccessibleProfiles(String accountId) {
    if (failWorkspaceOnce) {
      failWorkspaceOnce = false;
      throw StateError('Local storage temporarily unavailable');
    }
    return super.getAccessibleProfiles(accountId);
  }

  @override
  Future<List<WorkspaceProfileHeader>> syncAndLoadRemoteWorkspaces(
    String accountId,
  ) async {
    remoteLoads++;
    if (offline) throw const SocketException('Network is unreachable');
    return getAccessibleProfiles(accountId);
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  final directory = Platform.environment['LEDGER_ONBOARDING_SCREENSHOTS'];
  if (directory == null) return;
  final dashboardPrefix = Platform.environment['LEDGER_DASHBOARD_CAPTURE'];
  if (dashboardPrefix != null && !name.startsWith('${dashboardPrefix}_home_')) {
    return;
  }
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final file = File('$directory/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  const widgetSetupChannel = MethodChannel('com.paypr.app/widget_setup');
  late bool widgetInstalled;
  late AppDatabase db;
  late SharedPreferences prefs;
  late _LocalSync sync;
  late _SetupRepo repo;

  setUp(() async {
    widgetInstalled = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(widgetSetupChannel, (call) async {
          return call.method == 'isInstalled' ? widgetInstalled : null;
        });
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase(NativeDatabase.memory());
    sync = _LocalSync(db: db);
    repo = _SetupRepo(db: db, syncEngine: sync);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(widgetSetupChannel, null);
    sync.dispose();
    await db.close();
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    bool authenticated = true,
    Brightness brightness = Brightness.light,
    TargetPlatform platform = TargetPlatform.android,
    double textScale = 1,
    Future<({bool hasActivity, bool hasExpense})>? historyOverride,
    bool waitForHistory = true,
    bool allowGuest = false,
  }) async {
    final previewFont = _previewFont;
    if (previewFont != null && !_loadedPreviewFont) {
      await tester.runAsync(() async {
        final roboto = File(
          previewFont,
        ).readAsBytes().then(ByteData.sublistView);
        final loader = FontLoader('OnboardingPreview')..addFont(roboto);
        final materialIcons =
            Platform.environment['LEDGER_MATERIAL_ICONS_FONT'];
        final symbols =
            FontLoader(
              'packages/material_symbols_icons/MaterialSymbolsOutlined',
            )..addFont(
              rootBundle.load(
                'packages/material_symbols_icons/lib/fonts/MaterialSymbolsOutlined.ttf',
              ),
            );
        await Future.wait([
          loader.load(),
          (FontLoader('Roboto')..addFont(roboto)).load(),
          symbols.load(),
          if (materialIcons != null)
            (FontLoader('MaterialIcons')..addFont(
                  File(materialIcons).readAsBytes().then(ByteData.sublistView),
                ))
                .load(),
        ]);
      });
      _loadedPreviewFont = true;
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final base = brightness == Brightness.light
        ? AndroidTheme.getLight()
        : AndroidTheme.getDark();
    final theme = base.copyWith(
      platform: platform,
      textTheme: base.textTheme.apply(
        fontFamily: previewFont == null ? null : 'OnboardingPreview',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _TestAuth(authenticated)),
          if (!allowGuest)
            activeUserIdProvider.overrideWithValue(
              authenticated ? _user : 'usr_default',
            ),
          appDatabaseProvider.overrideWithValue(db),
          sharedPreferencesProvider.overrideWithValue(prefs),
          if (!allowGuest) syncEngineProvider.overrideWithValue(sync),
          profileRepositoryProvider.overrideWithValue(repo),
          if (historyOverride != null)
            dashboardTransactionHistoryProvider.overrideWith(
              (ref) => historyOverride,
            ),
        ],
        child: RepaintBoundary(
          key: _captureKey,
          child: MaterialApp(
            navigatorObservers: [widgetOnboardingRouteObserver],
            theme: theme,
            debugShowCheckedModeBanner: false,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const AppRootGate(),
          ),
        ),
      ),
    );
    if (waitForHistory) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
  }

  void viewport(WidgetTester tester, {Size? size}) {
    tester.view.physicalSize =
        size ??
        (_previewFont == null ? const Size(650, 1000) : const Size(430, 880));
    tester.view.devicePixelRatio = 1;
    tester.binding.platformDispatcher.localeTestValue = const Locale(
      'en',
      'GB',
    );
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).last;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  void testSetupWidgets(String description, WidgetTesterCallback test) {
    testWidgets(description, (tester) async {
      try {
        await test(tester);
      } finally {
        // Let Drift finish cancelling its streams before the test clock stops.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });
  }

  test(
    'guest session survives failed authentication and binds to the signed-in account',
    () async {
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          authRepositoryProvider.overrideWithValue(_GuestLoginRepository()),
        ],
      );
      addTearDown(container.dispose);
      final guest = container.read(guestSessionProvider.notifier);
      final auth = container.read(authControllerProvider.notifier);
      await guest.start();
      final id = container.read(activeUserIdProvider);
      expect(
        await auth.signInWithEmailAndPassword(
          email: 'existing@example.test',
          password: 'wrong-password',
        ),
        isFalse,
      );
      expect(container.read(isGuestSessionProvider), isTrue);
      expect(container.read(activeUserIdProvider), id);
      expect(
        await auth.signInWithEmailAndPassword(
          email: 'existing@example.test',
          password: 'right-password',
        ),
        isTrue,
      );
      expect(container.read(isGuestSessionProvider), isFalse);
      expect(container.read(activeUserIdProvider), _user);
      await guest.bind(id, _user);
      await expectLater(guest.bind(id, _otherUser), throwsStateError);
      final restarted = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(restarted.dispose);
      expect(restarted.read(guestSessionProvider), (id: id, accountId: _user));
    },
  );

  testSetupWidgets(
    'Guest completes first use and returns to the same wallet after restart',
    (tester) async {
      widgetInstalled = false;
      viewport(tester);
      await pumpApp(tester, authenticated: false, allowGuest: true);
      await tap(tester, 'Get started');
      await tap(tester, 'Continue as guest for offline access');
      expect(find.text('Make it yours.'), findsOneWidget);
      await tap(tester, 'Business Ledger');
      expect(find.text('Sign in for Business Ledger'), findsOneWidget);
      expect(find.text('Create workspace'), findsNothing);
      await tap(tester, 'Expense Tracker');

      final container = ProviderScope.containerOf(
        tester.element(find.byType(FirstUseSetupScreen)),
      );
      final guestId = container.read(activeUserIdProvider);
      expect(guestId, isNot('usr_default'));
      expect(container.read(authControllerProvider).isAuthenticated, isFalse);
      expect(container.read(syncEngineProvider).localOnly, isTrue);
      await tap(tester, 'Create workspace');
      await pumpApp(tester, authenticated: false, allowGuest: true);
      expect(find.text('Your first wallet.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Opening balance (GBP)'),
        '20',
      );
      await tap(tester, 'Create wallet');
      await tester.enterText(
        find.byKey(const Key('quick_add_amount_field')),
        '5.25',
      );
      final category = (await db.select(db.expenseCategories).get()).firstWhere(
        (row) => row.categoryType == 'expense',
      );
      final chip = find.byKey(Key('cat_chip_${category.id}'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.text('Add home screen widget'), findsNothing);
      await tap(tester, 'Save Expense');
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Add home screen widget'), findsOneWidget);
      await tap(tester, 'Maybe later');
      await pumpApp(tester, authenticated: false, allowGuest: true);

      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Add home screen widget'), findsNothing);
      final restarted = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
      );
      expect(restarted.read(activeUserIdProvider), guestId);
      expect((await db.select(db.userProfiles).get()).single.id, guestId);
      expect(
        (await db.select(db.expenseTransactions).get()).single.amountInCents,
        525,
      );
      expect(
        (await db.select(db.expenseWallets).get()).single.currentBalanceInCents,
        1475,
      );
      expect(repo.remoteLoads, 0);
    },
  );

  for (final brightness in Brightness.values) {
    testSetupWidgets(
      'First-use journey saves a real expense in ${brightness.name} mode',
      (tester) async {
        viewport(tester);
        await pumpApp(tester, authenticated: false, brightness: brightness);
        expect(find.text('Make sense of your money.'), findsOneWidget);
        expect(find.text('Paypr'), findsOneWidget);
        expect(find.text('Total Spent This Month'), findsOneWidget);
        expect(find.text('Get started'), findsOneWidget);
        expect(find.text('Sign in'), findsNothing);
        final intro = find.textContaining('Track expenses, see');
        final preview = find.ancestor(
          of: find.text('Total Spent This Month'),
          matching: find.byType(Card),
        );
        expect(
          tester.getTopLeft(preview).dy - tester.getBottomLeft(intro).dy,
          greaterThanOrEqualTo(24),
        );
        expect(find.text('Example data').hitTestable(), findsOneWidget);
        expect(
          tester.getBottomLeft(find.text('Get started')).dy,
          greaterThan(tester.view.physicalSize.height - 120),
        );
        await _capture(tester, '01_welcome_${brightness.name}');
        if (brightness == Brightness.light) {
          await tap(tester, 'Get started');
          expect(
            tester
                .widget<PhoneInputScreen>(find.byType(PhoneInputScreen))
                .initialMode,
            AuthMode.login,
          );
          expect(find.byKey(const Key('signup_name_field')), findsNothing);
          expect(find.byKey(const Key('auth_email_field')), findsOneWidget);
          await tap(tester, 'Sign Up');
          expect(find.byKey(const Key('signup_name_field')), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.text('Make sense of your money.'), findsOneWidget);
        }

        await pumpApp(tester, brightness: brightness);
        expect(find.text('Make it yours.'), findsOneWidget);
        expect(find.text('GBP · British pound (£)'), findsOneWidget);
        await _capture(tester, '02_workspace_${brightness.name}');
        final create = find.text('Create workspace');
        await tester.tap(create);
        await tester.tap(create, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(find.text('Your first wallet.'), findsOneWidget);
        expect((await repo.getAccessibleProfiles(_user)).length, 1);
        expect(await db.select(db.expenseWallets).get(), isEmpty);
        await _capture(tester, '03_wallet_${brightness.name}');

        final opening = find.widgetWithText(TextField, 'Opening balance (GBP)');
        if (brightness == Brightness.light) {
          await tester.enterText(opening, '250');
        }
        await tap(tester, 'Create wallet');
        expect(find.text('Start tracking.'), findsOneWidget);
        expect(find.text('Wallet: Cash'), findsOneWidget);
        final pendingKey = prefs.getKeys().singleWhere(
          (key) => key.startsWith('first_use_workspace_'),
        );
        final wallet = (await db.select(db.expenseWallets).get()).single;
        expect(wallet.currencyCode, 'GBP');
        expect(
          wallet.startingBalanceInCents,
          brightness == Brightness.light ? 25000 : 0,
        );
        expect(await db.select(db.expenseTransactions).get(), isEmpty);
        await _capture(tester, '04_first_expense_${brightness.name}');

        await tester.enterText(
          find.byKey(const Key('quick_add_amount_field')),
          '5.25',
        );
        final category = (await db.select(db.expenseCategories).get())
            .firstWhere((row) => row.categoryType == 'expense');
        final chip = find.byKey(Key('cat_chip_${category.id}'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('quick_add_note_field')),
          'Lunch',
        );
        await tap(tester, 'Save Expense');
        final expense = (await db.select(db.expenseTransactions).get()).single;
        expect(expense.transactionType, 'expense');
        expect(expense.walletId, wallet.id);
        expect(expense.amountInCents, 525);
        expect(expense.note, 'Lunch');
        final outbox = await db.select(db.syncOutbox).get();
        final queuedTables = outbox.map((row) => row.targetTable).join(', ');
        expect(
          outbox.any(
            (row) =>
                row.targetTable == 'exp_wallets' && row.recordId == wallet.id,
          ),
          isTrue,
          reason: queuedTables,
        );
        expect(
          outbox.any(
            (row) =>
                row.targetTable == 'exp_transactions' &&
                row.recordId == expense.id,
          ),
          isTrue,
        );
        expect(
          (await db.select(db.expenseWallets).get())
              .single
              .currentBalanceInCents,
          wallet.startingBalanceInCents - 525,
        );
        expect(find.byType(HomeShell), findsOneWidget);
        expect(
          Navigator.of(tester.element(find.byType(HomeShell))).canPop(),
          isFalse,
        );
        if (brightness == Brightness.light) {
          // Simulate termination after saving the expense but before clearing setup.
          await prefs.setString(pendingKey, expense.profileId);
          await pumpApp(tester, brightness: brightness);
          expect(find.byType(HomeShell), findsOneWidget);
          expect((await db.select(db.expenseTransactions).get()).length, 1);
        }
      },
    );
  }

  testSetupWidgets(
    'Wallet and expense setup resume offline after a fresh app instance',
    (tester) async {
      viewport(tester);
      await pumpApp(tester);
      final currency = find.byKey(const Key('first_use_currency_picker'));
      await tester.ensureVisible(currency);
      await tester.tap(currency);
      await tester.pumpAndSettle();
      expect(find.text('Select Base Currency'), findsOneWidget);
      final yen = find.widgetWithText(ListTile, 'JPY · Japanese yen (¥)');
      await tester.ensureVisible(yen);
      await tester.tap(yen);
      await tester.pumpAndSettle();
      expect(find.text('JPY · Japanese yen (¥)'), findsOneWidget);
      repo.failWorkspaceOnce = true;
      await tap(tester, 'Create workspace');
      expect(
        find.text('Could not open your workspace. Try again.'),
        findsOneWidget,
      );
      await tap(tester, 'Create workspace');
      expect(find.text('Your first wallet.'), findsOneWidget);
      repo.offline = true;
      await pumpApp(tester);
      expect(find.text('Your first wallet.'), findsOneWidget);
      await tap(tester, 'Create wallet');
      await pumpApp(tester);
      expect(find.text('Start tracking.'), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(FirstUseSetupScreen)),
        listen: false,
      );
      final expenseRepo = container.read(expenseRepositoryProvider);
      final wallet = (await expenseRepo.getWallets()).single;
      expect(
        (await db.select(db.expenseWallets).getSingle()).currencyCode,
        'JPY',
      );
      await expenseRepo.createWallet(
        name: 'Changed request',
        type: AccountType.asset,
        customId: wallet.id,
        openingBalanceInCents: 1000,
      );
      expect((await expenseRepo.getWallets()).single.name, 'Cash');
      expect((await expenseRepo.getWallets()).single.currentBalanceInCents, 0);
      await tap(tester, 'Skip for now');
      expect(find.byType(HomeShell), findsOneWidget);
      expect(await db.select(db.expenseTransactions).get(), isEmpty);
      expect(await repo.getAccessibleProfiles(_otherUser), isEmpty);
    },
  );

  testSetupWidgets(
    'Skipping the wallet opens the dashboard with no wallet or expense',
    (tester) async {
      viewport(tester);
      await pumpApp(tester);
      await tap(tester, 'Create workspace');
      await tap(tester, 'Skip for now');
      await pumpApp(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byType(FirstUseSetupScreen), findsNothing);
      expect(await db.select(db.expenseWallets).get(), isEmpty);
      expect(await db.select(db.expenseTransactions).get(), isEmpty);
      final inline = find.byKey(const Key('home_first_expense_action'));
      expect(
        find.descendant(of: inline, matching: find.text('Set up a wallet')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: inline, matching: find.text('Set up a wallet')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wallet_name_input')), findsOneWidget);
    },
  );

  testSetupWidgets(
    'Ledger keeps optional business details and can start at zero',
    (tester) async {
      viewport(tester);
      await pumpApp(tester);
      expect(find.text('Make it yours.'), findsOneWidget);
      await tap(tester, 'Business Ledger');
      await tap(tester, 'Create workspace');
      expect(find.text('Enter a business name.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Business name'),
        'Studio',
      );
      await tap(tester, 'Business details (optional)');
      final gstin = find.widgetWithText(TextFormField, 'GSTIN (optional)');
      await tester.ensureVisible(gstin);
      await tester.enterText(gstin, 'invalid');
      await tap(tester, 'Create workspace');
      expect(
        find.text('Enter a valid GSTIN or leave it blank.'),
        findsOneWidget,
      );
      expect(await db.select(db.profiles).get(), isEmpty);

      for (final (label, value) in [
        ('Legal or trade name (optional)', ' Studio Ltd '),
        ('GSTIN (optional)', '29abcde1234f1zh'),
        ('Business address (optional)', '10 Market Street'),
        ('Bank name (optional)', 'Example Bank'),
        ('Account number (optional)', '1234567890'),
        ('IFSC code (optional)', 'exbk0123456'),
      ]) {
        final field = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
      }
      await tap(tester, 'Create workspace');
      expect(find.text('Set up cash and bank.'), findsOneWidget);
      final workspace = (await repo.getAccessibleProfiles(_user)).single;
      expect(workspace.type, ProfileType.ledger);
      expect(workspace.currencyCode, 'GBP');
      final company = await db.select(db.companies).getSingle();
      expect(company.legalName, 'Studio Ltd');
      expect(company.gstin, '29ABCDE1234F1ZH');
      expect(company.address, '10 Market Street');
      expect(company.bankName, 'Example Bank');
      expect(company.bankAccountNumber, '1234567890');
      expect(company.bankIfsc, 'EXBK0123456');

      await tester.enterText(
        find.widgetWithText(TextField, 'Cash opening balance (GBP)'),
        '120',
      );
      await tap(tester, 'Skip for now');
      expect(find.byType(LedgerHomeView), findsOneWidget);
      expect(find.byType(FirstUseSetupScreen), findsNothing);
      expect(prefs.getString(firstUseWorkspacePreferenceKey(_user)), isNull);
      final accounts = await db.select(db.accounts).get();
      expect(
        accounts.map((row) => row.id),
        unorderedEquals(
          DefaultAccounts.getEssentialAccounts(
            workspace.id,
          ).map((account) => account.id),
        ),
      );
      expect(
        accounts.every((account) => account.currentBalanceInCents == 0),
        isTrue,
      );
      expect(await db.select(db.journals).get(), isEmpty);
      expect(await db.select(db.expenseWallets).get(), isEmpty);
      expect(await db.select(db.expenseCategories).get(), isEmpty);
      expect(await db.select(db.expenseTransactions).get(), isEmpty);
    },
  );

  testSetupWidgets(
    'Interrupted Ledger setup reuses its workspace and opening journal',
    (tester) async {
      widgetInstalled = false;
      viewport(tester);
      const workspaceId = '01aa0000-0000-4000-8000-000000000003';
      final pendingKey = firstUseWorkspacePreferenceKey(_user);
      final pending = encodeFirstUseWorkspace((
        id: workspaceId,
        type: ProfileType.ledger,
      ));
      await prefs.setString(pendingKey, pending);
      await pumpApp(tester);
      expect(find.text('Set up your business.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Business name'),
        'Restarted Ledger',
      );
      await tap(tester, 'Create workspace');
      expect((await repo.getAccessibleProfiles(_user)).single.id, workspaceId);
      expect(find.text('Set up cash and bank.'), findsOneWidget);

      // Another workspace becomes visible while the first-use session is interrupted.
      final expense = await repo.createProfile(
        name: 'Existing Expense',
        type: ProfileType.expense,
        accountId: _user,
      );
      final walletsBefore = await db.select(db.expenseWallets).get();
      final categoriesBefore = await db.select(db.expenseCategories).get();
      await prefs.remove(activeWorkspacePreferenceKey(_user));
      await prefs.remove('last_active_company_id_$_user');
      repo.offline = true;
      await pumpApp(tester);
      expect(find.text('Set up cash and bank.'), findsOneWidget);
      final cash = find.widgetWithText(TextField, 'Cash opening balance (GBP)');
      final bank = find.widgetWithText(TextField, 'Bank opening balance (GBP)');
      await tester.enterText(cash, '-5');
      await tap(tester, 'Post opening balances');
      expect(
        find.textContaining('Enter a balance of zero or more'),
        findsOneWidget,
      );
      expect(await db.select(db.journals).get(), isEmpty);
      await tester.enterText(cash, '20.05');
      await tester.enterText(bank, '75,50');
      await tap(tester, 'Post opening balances');
      expect(find.byType(LedgerHomeView), findsOneWidget);
      expect(prefs.getString(pendingKey), isNull);
      final journal = await db.select(db.journals).getSingle();
      expect(journal.companyId, workspaceId);
      expect(journal.status, 'posted');
      final lines = await db.select(db.journalLines).get();
      expect(
        {
          for (final line in lines)
            line.accountId: line.debitInCents - line.creditInCents,
        },
        {
          '${workspaceId}_${DefaultAccounts.cashId}': 2005,
          '${workspaceId}_${DefaultAccounts.bankId}': 7550,
          '${workspaceId}_${DefaultAccounts.capitalId}': -9555,
        },
      );

      // The posting committed before the pending preference could be cleared.
      await prefs.setString(pendingKey, pending);
      await pumpApp(tester);
      expect(find.text('Opening balances saved.'), findsOneWidget);
      expect(find.text('Post opening balances'), findsNothing);
      await tap(tester, 'Open Ledger');
      expect(await db.select(db.journals).get(), [journal]);
      expect(await db.select(db.expenseWallets).get(), walletsBefore);
      expect(await db.select(db.expenseCategories).get(), categoriesBefore);
      expect(await db.select(db.expenseTransactions).get(), isEmpty);
      expect(
        (await repo.getAccessibleProfiles(_user)).map((item) => item.id),
        unorderedEquals([workspaceId, expense.id]),
      );
      expect(await repo.getAccessibleProfiles(_otherUser), isEmpty);
    },
  );

  testSetupWidgets('An existing workspace bypasses setup', (tester) async {
    viewport(tester);
    await repo.createProfile(
      name: 'Existing expenses',
      type: ProfileType.expense,
      accountId: _user,
    );
    await pumpApp(tester);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(FirstUseSetupScreen), findsNothing);
    expect(
      (await db.select(db.expenseWallets).get()).single.name,
      'Cash in Hand',
    );
  });

  for (final brightness in Brightness.values) {
    testSetupWidgets(
      'Captures the new workspace dashboard in ${brightness.name}',
      (tester) async {
        viewport(tester, size: const Size(430, 880));
        await pumpApp(tester, brightness: brightness);
        await tap(tester, 'Create workspace');
        await tap(tester, 'Create wallet');
        await tap(tester, 'Skip for now');
        expect(find.byType(HomeShell), findsOneWidget);
        final prefix = Platform.environment['LEDGER_DASHBOARD_CAPTURE'];
        if (prefix != 'before') {
          expect(find.text('Welcome!'), findsOneWidget);
          expect(find.text('Your first expense'), findsOneWidget);
          expect(find.text('See all'), findsNothing);
          expect(find.text('Category Breakdown'), findsNothing);
          expect(find.textContaining('Daily average:'), findsNothing);
          expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
        }
        if (prefix != null) {
          await _capture(tester, '${prefix}_home_${brightness.name}');
        }
      },
    );
  }

  testSetupWidgets('Cupertino setup supports a small viewport and large text', (
    tester,
  ) async {
    viewport(tester, size: const Size(340, 620));
    await pumpApp(
      tester,
      platform: TargetPlatform.iOS,
      brightness: Brightness.dark,
      textScale: 1.6,
    );
    expect(find.byType(CupertinoTextField), findsOneWidget);
    expect(
      find.byType(CupertinoSlidingSegmentedControl<ProfileType>),
      findsOneWidget,
    );
    await tap(tester, 'Business Ledger');
    expect(find.text('Set up your business.'), findsOneWidget);
    expect(find.byType(CupertinoTextField), findsOneWidget);
    await tap(tester, 'Expense Tracker');
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Create workspace'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });

  testSetupWidgets(
    'Dashboard records the first expense offline and restores the FAB reactively',
    (tester) async {
      widgetInstalled = false;
      viewport(tester);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await pumpApp(tester);
      await tap(tester, 'Create workspace');
      await tap(tester, 'Create wallet');
      await tap(tester, 'Skip for now');
      repo.offline = true;
      await pumpApp(tester);
      expect(find.textContaining('Offline'), findsOneWidget);
      expect(find.byKey(const Key('home_first_expense')), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
      expect(find.text('Add home screen widget'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('home_first_expense_action')),
          matching: find.text('Add transaction'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('quick_add_amount_field')),
        '6.50',
      );
      final category = (await db.select(db.expenseCategories).get()).firstWhere(
        (row) => row.categoryType == 'expense',
      );
      final chip = find.byKey(Key('cat_chip_${category.id}'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tap(tester, 'Save Expense');
      expect(find.text('Add home screen widget'), findsOneWidget);
      await tap(tester, 'Maybe later');

      expect(find.byKey(const Key('home_first_expense')), findsNothing);
      expect(find.text('Category Breakdown'), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsOneWidget);
      final row = (await db.select(db.expenseTransactions).get()).single;
      expect(row.amountInCents, 650);
      expect(
        (await db.select(db.syncOutbox).get()).any(
          (entry) =>
              entry.targetTable == 'exp_transactions' &&
              entry.recordId == row.id,
        ),
        isTrue,
      );

      final home = find.byKey(const PageStorageKey('expense_tab_home')).first;
      final list = find
          .descendant(of: home, matching: find.byType(Scrollable))
          .first;
      final fab = find.byKey(const Key('expense_primary_fab'));
      await tester.scrollUntilVisible(
        find.text('Create a budget'),
        230,
        scrollable: list,
      );
      final position = tester.state<ScrollableState>(list).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('Create a budget')).bottom,
        lessThanOrEqualTo(tester.getRect(fab).top),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
        listen: false,
      );
      await container
          .read(budgetRepositoryProvider)
          .createBudget(categoryId: 'all', amountInCents: 20000);
      await tester.pumpAndSettle();
      expect(find.text('Create a budget'), findsNothing);
      await tester.tap(find.byTooltip('Dismiss Get started'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_get_started')), findsNothing);
    },
  );

  for (final transferOnly in [false, true]) {
    testSetupWidgets(
      'Dashboard distinguishes ${transferOnly ? 'transfer' : 'income'}-only activity',
      (tester) async {
        viewport(tester);
        await repo.createProfile(
          name: 'Existing',
          type: ProfileType.expense,
          accountId: _user,
        );
        await pumpApp(tester);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomeShell)),
          listen: false,
        );
        final expenses = container.read(expenseRepositoryProvider);
        final wallet = (await expenses.getWallets()).single;
        if (transferOnly) {
          final destination = await expenses.createWallet(
            name: 'Savings',
            type: AccountType.asset,
          );
          await expenses.addTransfer(
            walletAccountId: wallet.id,
            toWalletAccountId: destination.id,
            amountInCents: 530,
          );
        } else {
          final income = (await expenses.getCategories()).firstWhere(
            (category) => category.type == AccountType.income,
          );
          await expenses.addIncome(
            walletAccountId: wallet.id,
            categoryAccountId: income.id,
            amountInCents: 530,
            narration: 'Income deposit',
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('Welcome!'), findsNothing);
        expect(
          find.text(transferOnly ? 'Transfer' : 'Income deposit'),
          findsOneWidget,
        );
        expect(find.text('See all'), findsOneWidget);
        expect(find.text('Category Breakdown'), findsNothing);
        expect(find.textContaining('Daily average:'), findsNothing);
        expect(find.text('Record your first expense'), findsOneWidget);
      },
    );
  }

  testSetupWidgets(
    'Empty months and switching workspaces do not reclassify history or share dismissal',
    (tester) async {
      viewport(tester);
      final first = await repo.createProfile(
        name: 'Existing',
        type: ProfileType.expense,
        accountId: _user,
      );
      await pumpApp(tester);
      var container = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
        listen: false,
      );
      await tester.tap(find.byTooltip('Dismiss Get started'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_get_started')), findsNothing);
      await pumpApp(tester);
      expect(find.byKey(const Key('home_get_started')), findsNothing);
      container = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
        listen: false,
      );
      final expenses = container.read(expenseRepositoryProvider);
      final wallet = (await expenses.getWallets()).single;
      final category = (await expenses.getCategories()).firstWhere(
        (category) => category.type == AccountType.expense,
      );
      final now = DateTime.now();
      await expenses.addExpense(
        walletAccountId: wallet.id,
        categoryAccountId: category.id,
        amountInCents: 650,
        date: DateTime(now.year, now.month - 1, 10),
      );
      await tester.pumpAndSettle();
      expect(find.text('No transactions in this month.'), findsOneWidget);
      expect(find.text('Your first expense'), findsNothing);
      expect(find.text('See all'), findsNothing);
      expect(find.byKey(const Key('expense_primary_fab')), findsOneWidget);
      final second = await repo.createProfile(
        name: 'New workspace',
        type: ProfileType.expense,
        accountId: _user,
      );
      await container
          .read(profileSessionProvider.notifier)
          .switchProfile(second);
      await tester.pumpAndSettle();
      expect(find.text('Your first expense'), findsOneWidget);
      expect(find.byKey(const Key('home_get_started')), findsOneWidget);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
      await container
          .read(profileSessionProvider.notifier)
          .switchProfile(first);
      await tester.pumpAndSettle();
      expect(find.text('Your first expense'), findsNothing);
      expect(find.byKey(const Key('home_get_started')), findsNothing);
    },
  );

  testSetupWidgets(
    'Dashboard distinguishes unknown history from an empty workspace',
    (tester) async {
      viewport(tester);
      await repo.createProfile(
        name: 'Existing',
        type: ProfileType.expense,
        accountId: _user,
      );
      final pending = Completer<({bool hasActivity, bool hasExpense})>();
      await pumpApp(
        tester,
        historyOverride: pending.future,
        waitForHistory: false,
      );
      expect(find.text('Recent Transactions'), findsOneWidget);
      expect(find.text('Your first expense'), findsNothing);
      expect(find.text('No transactions in this month.'), findsNothing);
      expect(find.byKey(const Key('expense_primary_fab')), findsNothing);
      pending.completeError(StateError('History unavailable'));
      await tester.pumpAndSettle();
      expect(find.text('Could not load workspace activity.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Your first expense'), findsNothing);
    },
  );

  testSetupWidgets(
    'The compact Cupertino dashboard stays usable with large text',
    (tester) async {
      viewport(tester, size: const Size(340, 670));
      await repo.createProfile(
        name: 'Existing',
        type: ProfileType.expense,
        accountId: _user,
      );
      await pumpApp(
        tester,
        platform: TargetPlatform.iOS,
        brightness: Brightness.dark,
        textScale: 1.6,
      );
      expect(find.text('Your first expense'), findsOneWidget);
      expect(find.byKey(const Key('expense_ios_add_button')), findsNothing);
      expect(find.byType(CupertinoTabBar), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(CupertinoTabBar),
          matching: find.text('Reports'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Your first expense'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Your first expense'), findsOneWidget);
    },
  );
}
