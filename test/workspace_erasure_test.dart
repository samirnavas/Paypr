import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paypr/core/network/drift_workspace_replica.dart';
import 'package:paypr/core/network/workspace_sync_engine.dart';
import 'package:paypr/core/services/expense_receipt_store.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/workspace_erasure.dart';
import 'package:paypr/data/models/company_model.dart';
import 'package:paypr/domain/models/workspace_profile_header.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/company_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:paypr/presentation/providers/profile_session_state.dart';
import 'package:paypr/presentation/settings/delete_account_tile.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _owner = '10000000-0000-4000-8000-000000000001';
const _personal = '20000000-0000-4000-8000-000000000001';
const _ledger = '20000000-0000-4000-8000-000000000002';

WorkspaceProfileHeader _header(String id, String name, ProfileType type) =>
    WorkspaceProfileHeader(
      id: id,
      name: name,
      legalName: name,
      type: type,
      role: ProfileRole.owner,
      updatedAt: DateTime.utc(2026),
    );

final _expense = _header(_personal, 'Personal', ProfileType.expense);
final _business = _header(_ledger, 'Studio', ProfileType.ledger);

Map<String, Object> _sessionResponse() {
  final tokenBody = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'sub': _owner,
        'exp':
            DateTime.now()
                .add(const Duration(hours: 2))
                .millisecondsSinceEpoch ~/
            1000,
      }),
    ),
  );
  return {
    'access_token': 'e30.$tokenBody.fixture',
    'refresh_token': 'fixture',
    'expires_in': 7200,
    'token_type': 'bearer',
    'user': {
      'id': _owner,
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
    },
  };
}

class _Session extends ProfileSessionController {
  _Session(this.initial);
  final ProfileSessionState initial;

  @override
  ProfileSessionState build() => initial;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory directory;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Completer<({String name, Uint8List bytes})> download;
  var cancelDownload = false;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory(), _owner);
    cancelDownload = false;
    directory = await Directory.systemTemp.createTemp('paypr-erasure-');
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
    await directory.delete(recursive: true);
  });

  Future<Uri?> saveExport(String fileName, Uint8List bytes) async {
    final file = File('${directory.path}/$fileName');
    if (!cancelDownload) file.writeAsBytesSync(bytes);
    download.complete((name: fileName, bytes: bytes));
    return cancelDownload ? null : file.uri;
  }

  Future<Map<String, dynamic>> downloadExport(
    WidgetTester tester,
    String label,
    String fileName,
  ) async {
    final button = find.text(label);
    await tester.scrollUntilVisible(
      button,
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    final result = await tester.runAsync(() async {
      download = Completer<({String name, Uint8List bytes})>();
      await tester.tap(button);
      final request = await download.future.timeout(const Duration(seconds: 4));
      expect(request.name, fileName);
      return jsonDecode(utf8.decode(request.bytes)) as Map<String, dynamic>;
    });
    await tester.pumpAndSettle();
    return result!;
  }

  testWidgets(
    'Workspace export keeps financial records when a receipt is missing',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1200);
      addTearDown(tester.view.reset);
      final validPath = '${directory.path}/available.jpg';
      final missingPath = '${directory.path}/missing.jpg';
      await tester.runAsync(() async {
        await File(validPath).writeAsBytes([1, 2, 3]);
        await db
            .into(db.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: _personal,
                name: 'Personal',
                ownerId: const Value(_owner),
              ),
            );
        await db
            .into(db.expenseWallets)
            .insert(
              ExpenseWalletsCompanion.insert(
                id: 'wallet',
                profileId: _personal,
                name: 'Cash',
              ),
            );
        for (final (id, path) in [
          ('available', validPath),
          ('missing', missingPath),
        ]) {
          await db
              .into(db.expenseTransactions)
              .insert(
                ExpenseTransactionsCompanion.insert(
                  id: id,
                  profileId: _personal,
                  walletId: 'wallet',
                  transactionType: 'expense',
                  amountInCents: 1234,
                  transactionDate: DateTime.utc(2026),
                  receiptPhotoUrl: Value(path),
                ),
              );
        }
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workspaceExportDownloadProvider.overrideWithValue(saveExport),
            appDatabaseProvider.overrideWithValue(db),
            activeUserIdProvider.overrideWithValue(_owner),
            isGuestSessionProvider.overrideWithValue(true),
            profileSessionProvider.overrideWith(
              () => _Session(
                ActiveProfileReadySessionState(
                  userId: _owner,
                  activeProfile: _expense,
                  availableProfiles: [_expense],
                ),
              ),
            ),
          ],
          child: MaterialApp(
            home: DeletionPage(
              workspace: Company(
                id: _personal,
                name: 'Personal',
                legalName: 'Personal',
                ownerId: _owner,
                mode: CompanyMode.expenseTracker,
                createdAt: DateTime.utc(2026),
                updatedAt: DateTime.utc(2026),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final result = await downloadExport(
        tester,
        'Download workspace data',
        'paypr_Personal.json',
      );
      final workspace = (result['workspaces'] as List).single as Map;
      expect(workspace['device_records']['expense_transactions'], hasLength(2));
      expect(workspace['attachments_base64'], {validPath: 'AQID'});
      expect(workspace['unavailable_attachments'], [missingPath]);
      final saved = File('${directory.path}/paypr_Personal.json');
      expect(jsonDecode(saved.readAsStringSync()), result);
      expect(find.textContaining('Workspace data saved.'), findsOneWidget);

      saved.deleteSync();
      cancelDownload = true;
      await downloadExport(
        tester,
        'Download workspace data',
        'paypr_Personal.json',
      );
      expect(saved.existsSync(), isFalse);
      expect(find.text('Download canceled.'), findsOneWidget);
    },
  );

  test(
    'Cloud deletion can resume after the storage request goes offline',
    () async {
      final object = 'workspaces/$_personal/receipt';
      var offline = true;
      var objectExists = true;
      var finalized = 0;
      final client = SupabaseClient(
        'https://example.test',
        'fixture',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          final endpoint = request.url.pathSegments.last;
          Object payload;
          if (endpoint == 'token') {
            payload = _sessionResponse();
          } else if (endpoint == 'ledgerpulse_erase') {
            final params = jsonDecode(request.body) as Map<String, dynamic>;
            expect(params['p_workspace'], _personal);
            expect(params['p_account'], _owner);
            if (params['p_finish'] == true) {
              expect(objectExists, isFalse);
              finalized++;
              payload = {'completed': true};
            } else {
              payload = {
                'completed': false,
                'objects': [if (objectExists) object],
              };
            }
          } else {
            expect(request.method, 'DELETE');
            expect(jsonDecode(request.body), {
              'prefixes': [object],
            });
            if (offline) throw http.ClientException('Offline');
            objectExists = false;
            payload = <Object>[];
          }
          return http.Response(
            jsonEncode(payload),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      await client.auth.signInWithPassword(
        email: 'fixture@example.test',
        password: 'fixture',
      );
      Future<void> delete() =>
          eraseCloudData(client, _owner, 'Personal', workspaceId: _personal);
      await expectLater(delete(), throwsA(isA<Exception>()));
      expect(finalized, 0);
      expect(objectExists, isTrue);
      offline = false;
      await delete();
      expect(finalized, 1);
    },
  );

  test(
    'Guest deletion erases scoped rows and cached files, switches, then shows creation',
    () async {
      for (final profile in [_expense, _business]) {
        await db
            .into(db.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: profile.id,
                name: profile.name,
                ownerId: const Value(_owner),
                profileType: Value(
                  profile.type == ProfileType.expense ? 'expense' : 'ledger',
                ),
              ),
            );
      }
      await db
          .into(db.companies)
          .insert(
            CompaniesCompanion.insert(
              id: _ledger,
              profileId: const Value(_ledger),
              ownerId: const Value(_owner),
              name: 'Studio',
              legalName: 'Studio',
            ),
          );
      final files = await Directory(
        '${directory.path}/expense_receipts',
      ).create();
      final receipt = File(
        '${files.path}/${_owner}_workspaces_${_personal}_file.jpg',
      );
      final keep = File(
        '${files.path}/${_owner}_workspaces_${_ledger}_file.jpg',
      );
      await receipt.writeAsString('remove');
      await keep.writeAsString('keep');
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          activeUserIdProvider.overrideWithValue(_owner),
          isGuestSessionProvider.overrideWithValue(true),
          profileSessionProvider.overrideWith(
            () => _Session(
              ActiveProfileReadySessionState(
                userId: _owner,
                activeProfile: _expense,
                availableProfiles: [_expense, _business],
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(companyControllerProvider.notifier);
      expect(
        await controller.deleteCompany(_personal, confirmation: 'personal'),
        isFalse,
      );
      expect(await receipt.exists(), isTrue);
      expect(
        await controller.deleteCompany(_personal, confirmation: 'Personal'),
        isTrue,
      );
      expect(await receipt.exists(), isFalse);
      expect(await keep.exists(), isTrue);
      expect(await isWorkspaceErased(db, _personal), isTrue);
      expect((await db.select(db.profiles).get()).map((row) => row.id), [
        _ledger,
      ]);
      expect(
        (container.read(profileSessionProvider)
                as ActiveProfileReadySessionState)
            .activeProfile
            .id,
        _ledger,
      );
      await DriftWorkspaceReplica(db).applyBatch(_personal, [
        WorkspaceChange(
          'workspaces',
          {'id': _personal},
          {
            'id': _personal,
            'owner_user_id': _owner,
            'workspace_type': 'expense',
          },
        ),
      ]);
      expect((await db.select(db.profiles).get()).map((row) => row.id), [
        _ledger,
      ]);
      expect(
        await controller.deleteCompany(_ledger, confirmation: 'Studio'),
        isTrue,
      );
      expect(
        container.read(profileSessionProvider),
        isA<NoAccessibleWorkspaceSessionState>(),
      );
    },
  );

  testWidgets(
    'Workspace confirmation is case-sensitive and shared viewers cannot delete',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1500);
      addTearDown(tester.view.reset);
      final company = Company(
        id: _personal,
        name: 'Personal',
        legalName: 'Personal',
        ownerId: _owner,
        mode: CompanyMode.expenseTracker,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );
      Future<void> show(ProfileRole role) async {
        final header = _header(_personal, 'Personal', ProfileType.expense);
        final state = WorkspaceProfileHeader(
          id: header.id,
          name: header.name,
          legalName: header.legalName,
          type: header.type,
          role: role,
          updatedAt: header.updatedAt,
        );
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(role),
            overrides: [
              activeUserIdProvider.overrideWithValue(_owner),
              isGuestSessionProvider.overrideWithValue(true),
              profileSessionProvider.overrideWith(
                () => _Session(
                  ActiveProfileReadySessionState(
                    userId: _owner,
                    activeProfile: state,
                    availableProfiles: [state],
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(platform: defaultTargetPlatform),
              home: DeletionPage(workspace: company),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(ProfileRole.owner);
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      final button = find.widgetWithText(
        ios ? CupertinoButton : FilledButton,
        'Delete workspace permanently',
      );
      final field = find.byType(ios ? CupertinoTextField : TextField);
      final scrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      VoidCallback? onPressed() => ios
          ? tester.widget<CupertinoButton>(button).onPressed
          : tester.widget<FilledButton>(button).onPressed;
      await tester.scrollUntilVisible(field, 200, scrollable: scrollable);
      await tester.enterText(field, 'personal');
      await tester.pump();
      expect(onPressed(), isNull);
      await tester.enterText(field, 'Personal');
      await tester.pump();
      expect(onPressed(), isNotNull);

      await show(ProfileRole.viewer);
      final leaveNotice = find.textContaining('Leaving a shared workspace');
      await tester.scrollUntilVisible(leaveNotice, 200, scrollable: scrollable);
      expect(button, findsNothing);
      expect(leaveNotice, findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Account review lists all workspaces and requires acknowledgement plus phrase',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1600);
      addTearDown(tester.view.reset);
      final seen = <Map<String, dynamic>>[];
      late SupabaseClient client;
      await tester.runAsync(() async {
        client = SupabaseClient(
          'https://example.test',
          'fixture',
          httpClient: MockClient((request) async {
            final endpoint = request.url.pathSegments.last;
            final Object payload;
            var status = 200;
            if (endpoint == 'token') {
              payload = _sessionResponse();
            } else if (endpoint == 'ledgerpulse_deletion_workspaces' ||
                endpoint == 'ledgerpulse_export_workspace') {
              status = 404;
              payload = {
                'code': 'PGRST202',
                'message': 'Function does not exist',
              };
            } else if (endpoint == 'workspaces') {
              expect(
                request.url.queryParameters['owner_user_id'],
                'eq.$_owner',
              );
              payload = [
                {
                  'id': _personal,
                  'name': 'Personal',
                  'workspace_type': 'expense',
                  'lifecycle_state': 'active',
                },
                {
                  'id': _ledger,
                  'name': 'Studio',
                  'workspace_type': 'ledger',
                  'lifecycle_state': 'archived',
                },
              ];
            } else if (endpoint == 'ledgerpulse_snapshot') {
              final id = (jsonDecode(request.body) as Map)['p_workspace'];
              payload = {
                'workspace': {'id': id, 'owner_user_id': _owner},
                'tables': {'expense_transactions': <Object>[]},
              };
            } else if (endpoint == 'ledgerpulse-private') {
              payload = <Object>[];
            } else {
              expect(endpoint, 'ledgerpulse_erase');
              seen.add(jsonDecode(request.body) as Map<String, dynamic>);
              status = 403;
              payload = {'code': '42501', 'message': 'authentication required'};
            }
            return http.Response(
              jsonEncode(payload),
              status,
              headers: {'content-type': 'application/json'},
              request: request,
            );
          }),
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        );
        await client.auth.signInWithPassword(
          email: 'fixture@example.test',
          password: 'fixture',
        );
        await db.select(db.profiles).get();
      });
      addTearDown(client.dispose);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workspaceExportDownloadProvider.overrideWithValue(saveExport),
              appDatabaseProvider.overrideWithValue(db),
              activeUserIdProvider.overrideWithValue(_owner),
              supabaseClientProvider.overrideWithValue(client),
              profileSessionProvider.overrideWith(
                () => _Session(const NoAccessibleWorkspaceSessionState(_owner)),
              ),
            ],
            child: const MaterialApp(home: DeletionPage()),
          ),
        );
        final review = tester.widget<FutureBuilder<dynamic>>(
          find.byWidgetPredicate((widget) => widget is FutureBuilder<dynamic>),
        );
        await review.future;
      });
      await tester.pumpAndSettle();
      final list = find.byType(ListView);
      await tester.scrollUntilVisible(
        find.text('Owned workspaces (2)'),
        180,
        scrollable: find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first,
      );
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Studio'), findsOneWidget);
      final bundle = await downloadExport(
        tester,
        'Download all workspace data',
        'paypr-workspaces.json',
      );
      final workspaces = (bundle['workspaces'] as List).cast<Map>();
      expect(workspaces.map((workspace) => workspace['id']), [
        _personal,
        _ledger,
      ]);
      expect(
        workspaces.every((workspace) => workspace['cloud_snapshot'] != null),
        isTrue,
      );
      final field = find.byType(TextField);
      await tester.scrollUntilVisible(
        field,
        240,
        scrollable: find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first,
      );
      await tester.enterText(field, 'DELETE MY ACCOUNT');
      await tester.pumpAndSettle();
      final button = find.widgetWithText(
        FilledButton,
        'Delete account permanently',
      );
      await tester.ensureVisible(button);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.ensureVisible(button);
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(seen.single['p_workspace'], isNull);
      expect(seen.single['p_expected_workspaces'], [_personal, _ledger]);
      expect(
        find.text(
          'Your session could not be verified. Sign in again and retry.',
        ),
        findsOneWidget,
      );
    },
  );
}
