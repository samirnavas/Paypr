import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable, OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paypr/core/network/drift_workspace_replica.dart';
import 'package:paypr/core/network/drift_ledger_projection.dart';
import 'package:paypr/core/network/sync_engine.dart'
    show SyncEngine, SyncEngineStatus;
import 'package:paypr/core/network/workspace_sync_engine.dart';
import 'package:paypr/data/local/database.dart';
import 'package:paypr/data/local/guest_workspace_transfer.dart';
import 'package:paypr/data/local/outbox_helper.dart';
import 'package:paypr/data/mock/mock_auth_repository.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:paypr/presentation/providers/database_providers.dart';
import 'package:paypr/presentation/providers/guest_transfer_provider.dart';
import 'package:paypr/presentation/providers/profile_session_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException, SupabaseClient;
import 'package:uuid/uuid.dart';

import 'support/fake_remote_gateway.dart';

const actor = '10000000-0000-4000-8000-000000000001';
const otherActor = '10000000-0000-4000-8000-000000000002';
const workspace = '20000000-0000-4000-8000-000000000001';
const otherWorkspace = '20000000-0000-4000-8000-000000000002';
const recordId = '30000000-0000-4000-8000-000000000001';
const uuid = Uuid();

void main() {
  test('budgets and recurring rules sync to Supabase and replicate across devices', () async {
    final server = _Server();
    final first = AppDatabase(NativeDatabase.memory(), actor);
    final second = AppDatabase(NativeDatabase.memory(), actor);
    SyncEngine syncFor(AppDatabase db) {
      addTearDown(db.close);
      final sync = SyncEngine(
        db: db,
        activeUserId: actor,
        gateway: FakeGateway(),
        workspaceSync: WorkspaceSyncEngine(
          db: db,
          gateway: _Gateway(server),
          replica: DriftWorkspaceReplica(db),
        ),
      );
      addTearDown(sync.dispose);
      return sync;
    }

    final firstSync = syncFor(first);
    final secondSync = syncFor(second);
    server.submit(workspace, uuid.v4(), 'create_workspace', {
      'workspace_type': 'expense',
      'name': 'Expense',
      'currency_code': 'INR',
    });
    expect((await firstSync.syncAll(companyId: workspace)).success, isTrue);

    final walletId = uuid.v4();
    final categoryId = uuid.v4();
    final budgetId = uuid.v4();
    final ruleId = uuid.v4();
    final startLocal = DateTime(2026, 12, 1, 0, 30);
    final endLocal = DateTime(2026, 12, 31, 23, 0);
    final nextRun = DateTime.utc(2026, 12, 27, 9, 0);

    await first.into(first.expenseWallets).insert(
          ExpenseWalletsCompanion.insert(
            id: walletId,
            profileId: workspace,
            name: 'Cash',
          ),
        );
    await enqueueMutation(
      db: first,
      table: 'exp_wallets',
      recordId: walletId,
      type: 'INSERT',
      fullRowMap: {
        'id': walletId,
        'profile_id': workspace,
        'name': 'Cash',
        'wallet_type': 'cash',
        'starting_balance_in_cents': 0,
      },
    );

    await first.into(first.expenseCategories).insert(
          ExpenseCategoriesCompanion.insert(
            id: categoryId,
            profileId: workspace,
            name: 'Utilities',
            categoryType: const Value('expense'),
          ),
        );
    await enqueueMutation(
      db: first,
      table: 'exp_categories',
      recordId: categoryId,
      type: 'INSERT',
      fullRowMap: {
        'id': categoryId,
        'profile_id': workspace,
        'name': 'Utilities',
        'category_type': 'expense',
      },
    );

    await first.into(first.expenseBudgets).insert(
          ExpenseBudgetsCompanion.insert(
            id: budgetId,
            profileId: workspace,
            categoryId: Value(categoryId),
            periodType: const Value('monthly'),
            amountInCents: 250000,
            startDate: startLocal,
            endDate: Value(endLocal),
            alertThresholdPercent: const Value(75),
            rolloverEnabled: const Value(true),
          ),
        );
    await enqueueMutation(
      db: first,
      table: 'exp_budgets',
      recordId: budgetId,
      type: 'INSERT',
      fullRowMap: {
        'id': budgetId,
        'profile_id': workspace,
        'category_id': categoryId,
        'period_type': 'monthly',
        'amount_in_cents': 250000,
        'start_date': startLocal.toUtc().toIso8601String(),
        'end_date': endLocal.toUtc().toIso8601String(),
        'alert_threshold_percent': 75,
        'rollover_enabled': true,
        'is_active': true,
        'is_deleted': false,
      },
    );

    await first.into(first.expenseRecurringRules).insert(
          ExpenseRecurringRulesCompanion.insert(
            id: ruleId,
            profileId: workspace,
            templateJson: jsonEncode({
              'type': 'expense',
              'amountInCents': 50000,
              'walletAccountId': walletId,
              'categoryAccountId': categoryId,
              'narration': 'Internet bill',
            }),
            intervalType: 'daily',
            intervalCount: const Value(1),
            nextRunDate: nextRun,
            endDate: Value(endLocal),
            isActive: const Value(false),
          ),
        );
    await enqueueMutation(
      db: first,
      table: 'exp_recurring_rules',
      recordId: ruleId,
      type: 'INSERT',
      fullRowMap: {
        'id': ruleId,
        'profile_id': workspace,
        'template_json': jsonEncode({
          'type': 'expense',
          'amountInCents': 50000,
          'walletAccountId': walletId,
          'categoryAccountId': categoryId,
          'narration': 'Internet bill',
        }),
        'interval_type': 'daily',
        'interval_count': 1,
        'next_run_date': nextRun.toIso8601String(),
        'end_date': endLocal.toUtc().toIso8601String(),
        'is_active': false,
        'is_deleted': false,
      },
    );

    final pushResult = await firstSync.syncAll(companyId: workspace);
    expect(pushResult.success, isTrue);
    expect(await first.select(first.syncOutbox).get(), isEmpty);

    // Server received both budget and recurring rule with normalized fields.
    final serverBudget = server.transactions[(workspace, budgetId)]!;
    expect(serverBudget['amount_minor'], 250000);
    expect(serverBudget['start_on'], '2026-12-01');
    expect(serverBudget['end_on'], '2026-12-31');
    expect(serverBudget['alert_threshold_percent'], 75);
    expect(serverBudget['rollover_enabled'], isTrue);

    final serverRule = server.transactions[(workspace, ruleId)]!;
    expect(serverRule['transaction_type'], 'expense');
    expect(serverRule['amount_minor'], 50000);
    expect(serverRule['interval_unit'], 'day');
    expect(serverRule['is_active'], isFalse);
    expect(serverRule['next_run_at'], nextRun.toIso8601String());

    // Second device pulls both budget and paused recurring rule cleanly.
    expect((await secondSync.syncAll(companyId: workspace)).success, isTrue);
    final pulledBudget = await second.select(second.expenseBudgets).getSingle();
    expect(pulledBudget.id, budgetId);
    expect(pulledBudget.amountInCents, 250000);
    expect(pulledBudget.alertThresholdPercent, 75);
    expect(pulledBudget.rolloverEnabled, isTrue);

    final pulledRule =
        await second.select(second.expenseRecurringRules).getSingle();
    expect(pulledRule.id, ruleId);
    expect(pulledRule.isActive, isFalse);
    expect(pulledRule.nextRunDate.toUtc(), nextRun);
    expect(pulledRule.intervalType, 'daily');
  });

  test('sync retires expense bootstrap entries and shares the default wallet', () async {
    final server = _Server();
    final first = AppDatabase(NativeDatabase.memory(), actor);
    final second = AppDatabase(NativeDatabase.memory(), actor);
    final firstRemote = _Gateway(server);
    final secondRemote = _Gateway(server);
    SyncEngine syncFor(AppDatabase db, _Gateway gateway) {
      addTearDown(db.close);
      final sync = SyncEngine(
        db: db,
        activeUserId: actor,
        gateway: FakeGateway(),
        workspaceSync: WorkspaceSyncEngine(
          db: db,
          gateway: gateway,
          replica: DriftWorkspaceReplica(db),
        ),
      );
      addTearDown(sync.dispose);
      return sync;
    }

    final firstSync = syncFor(first, firstRemote);
    final secondSync = syncFor(second, secondRemote);
    server.submit(workspace, uuid.v4(), 'create_workspace', {
      'workspace_type': 'expense', 'name': 'Expense', 'currency_code': 'INR',
    });
    expect((await firstSync.syncAll(companyId: workspace)).success, isTrue);
    await enqueueMutation(
      db: first, table: 'companies', recordId: workspace, type: 'UPSERT',
      fullRowMap: {'id': workspace, 'profile_id': workspace},
    );
    final membership = uuid.v4();
    await enqueueMutation(
      db: first, table: 'shared_memberships', recordId: membership, type: 'UPSERT',
      fullRowMap: {
        'id': membership, 'profile_id': workspace, 'account_id': actor, 'role': 'owner',
      },
    );
    final counts = StreamIterator(firstSync.watchPendingCount(companyId: workspace));
    addTearDown(counts.cancel);
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 2);
    expect((await firstSync.syncAll(companyId: workspace)).success, isTrue);
    expect(await counts.moveNext(), isTrue);
    expect(counts.current, 0);
    expect(await first.select(first.syncOutbox).get(), isEmpty);

    await first.into(first.expenseWallets).insert(ExpenseWalletsCompanion.insert(
      id: recordId, profileId: workspace, name: 'Cash',
    ));
    await enqueueMutation(
      db: first, table: 'exp_wallets', recordId: recordId, type: 'UPSERT',
      fullRowMap: {
        'id': recordId, 'profile_id': workspace, 'name': 'Cash', 'wallet_type': 'cash',
        'starting_balance_in_cents': 0,
        'created_at': '2026-11-22T00:00:00Z',
        'updated_at': '2026-11-22T00:00:00Z',
      },
    );
    await first.into(first.userPreferences).insert(UserPreferencesCompanion.insert(
      key: defaultExpenseWalletKey, profileId: const Value(workspace), value: recordId,
    ));
    expect(await firstSync.getPendingCount(companyId: workspace), 2);
    expect((await firstSync.syncAll(companyId: workspace)).success, isTrue);
    expect(await firstSync.getPendingCount(companyId: workspace), 0);
    expect((await secondSync.syncAll(companyId: workspace)).success, isTrue);
    expect((await readDefaultWalletPreferences(second, workspace))[defaultExpenseWalletKey], recordId);

    await second.transaction(() => writeDefaultWalletPreference(
      second, workspace, null, pending: true,
    ));
    expect((await secondSync.syncAll(companyId: workspace)).success, isTrue);
    expect((await firstSync.syncAll(companyId: workspace)).success, isTrue);
    expect((await readDefaultWalletPreferences(first, workspace))[defaultExpenseWalletKey], isNull);
  });

  for (final signup in [false, true]) {
    test(
      'guest transfer starts after ${signup ? 'signup verification' : 'sign-in'}',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final account = AppDatabase(NativeDatabase.memory(), actor);
        addTearDown(account.close);
        final server = _Server();
        final normalized = WorkspaceSyncEngine(
          db: account,
          gateway: _Gateway(server),
          replica: DriftWorkspaceReplica(account),
        );
        final engine = SyncEngine(
          db: account,
          activeUserId: actor,
          gateway: FakeGateway(),
          workspaceSync: normalized,
        );
        addTearDown(engine.dispose);
        late AppDatabase guestDb;
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            authRepositoryProvider.overrideWithValue(
              MockAuthRepository(
                isAuthenticated: false,
                userId: actor,
                requiresEmailConfirmationOnSignUp: signup,
              ),
            ),
            appDatabaseProvider.overrideWithValue(account),
            syncEngineProvider.overrideWithValue(engine),
            guestTransferSourceProvider.overrideWithValue((_) => guestDb),
          ],
        );
        addTearDown(container.dispose);
        await container.read(guestSessionProvider.notifier).start();
        final guest = container.read(guestSessionProvider)!.id;
        guestDb = AppDatabase(NativeDatabase.memory(), guest);
        await guestDb
            .into(guestDb.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: workspace,
                name: 'Guest workspace',
                ownerId: Value(guest),
              ),
            );
        await account
            .into(account.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: otherWorkspace,
                name: 'Existing workspace',
                ownerId: const Value(actor),
              ),
            );
        expect(server.workspaces, isEmpty);
        final completed = Completer<void>();
        container.listen(guestTransferProvider, (_, next) {
          if (next != null &&
              next.total > 0 &&
              next.completed == next.total &&
              !next.failed &&
              !completed.isCompleted) {
            completed.complete();
          }
        });
        final auth = container.read(authControllerProvider.notifier);
        const email = 'existing@example.test';
        if (signup) {
          final result = await auth.signUpWithEmailAndPassword(
            email: email,
            password: 'Password',
            name: 'Example User',
          );
          expect(result.requiresEmailConfirmation, isTrue);
          expect(container.read(activeUserIdProvider), guest);
          expect(container.read(guestSessionProvider)?.accountId, isNull);
          expect(server.workspaces, isEmpty);
          await auth.verifySignupCode(email, '123456');
        } else {
          expect(
            await auth.signInWithEmailAndPassword(
              email: email,
              password: 'Password',
            ),
            isTrue,
          );
        }
        await container
            .read(profileSessionProvider.notifier)
            .loadProfilesForUser(actor, isLogin: true);
        await completed.future.timeout(const Duration(seconds: 5));
        expect(container.read(guestSessionProvider), isNull);
        expect(
          server.workspaces[workspace],
          containsPair('owner_user_id', actor),
        );
        expect(
          (await account.select(account.profiles).get()).map((row) => row.name),
          unorderedEquals(['Guest workspace', 'Existing workspace']),
        );
      },
    );
  }

  for (final interrupted in [false, true]) {
    test(
      'guest conversion preserves an existing account and retries safely ($interrupted)',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'paypr_guest_transfer_',
        );
        addTearDown(() => directory.delete(recursive: true));
        final source = AppDatabase(NativeDatabase.memory(), otherActor);
        addTearDown(source.close);
        final destinationFile = File('${directory.path}/account.sqlite');
        var destination = AppDatabase(NativeDatabase(destinationFile), actor);
        addTearDown(() => destination.close());
        final server = _Server();
        final gateway = _Gateway(server);
        WorkspaceSyncEngine engine() => WorkspaceSyncEngine(
          db: destination,
          gateway: gateway,
          replica: DriftWorkspaceReplica(destination),
        );
        var sync = engine();
        final walletId = uuid.v4();
        final transferWallet = uuid.v4();
        final category = uuid.v4();
        final categoryChild = uuid.v4();
        final transaction = uuid.v4();
        final budget = uuid.v4();
        final recurrence = uuid.v4();
        const receiptSource = 'data:image/jpeg;base64,YQ==';
        final occurred = DateTime(2026, 11, 22, 15, 30);
        final nextRun = DateTime(2026, 12, 22, 15, 30);

        await destination
            .into(destination.userProfiles)
            .insert(
              UserProfilesCompanion.insert(
                id: actor,
                name: 'Existing account',
                phoneNumber: '01234',
                email: 'existing@example.test',
              ),
            );
        await destination
            .into(destination.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: otherWorkspace,
                name: 'Personal',
                ownerId: const Value(actor),
              ),
            );
        await destination
            .into(destination.expenseWallets)
            .insert(
              ExpenseWalletsCompanion.insert(
                id: uuid.v4(),
                profileId: otherWorkspace,
                name: 'Existing cash',
                currentBalanceInCents: const Value(700),
              ),
            );
        server.submit(otherWorkspace, uuid.v4(), 'create_workspace', {
          'name': 'Personal',
          'workspace_type': 'expense',
          'currency_code': 'INR',
        });
        await source
            .into(source.userProfiles)
            .insert(
              UserProfilesCompanion.insert(
                id: otherActor,
                name: 'Guest',
                phoneNumber: '',
                email: '',
              ),
            );
        await source
            .into(source.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: workspace,
                name: 'Personal',
                ownerId: const Value(otherActor),
              ),
            );
        await source
            .into(source.expenseWallets)
            .insert(
              ExpenseWalletsCompanion.insert(
                id: walletId,
                profileId: workspace,
                name: 'Guest cash',
                startingBalanceInCents: const Value(2500),
                currentBalanceInCents: const Value(1975),
                isArchived: const Value(true),
              ),
            );
        await source
            .into(source.expenseWallets)
            .insert(
              ExpenseWalletsCompanion.insert(
                id: transferWallet,
                profileId: workspace,
                name: 'Savings',
                currentBalanceInCents: const Value(100),
              ),
            );
        await source
            .into(source.expenseCategories)
            .insert(
              ExpenseCategoriesCompanion.insert(
                id: category,
                profileId: workspace,
                name: 'Food',
              ),
            );
        await source
            .into(source.expenseCategories)
            .insert(
              ExpenseCategoriesCompanion.insert(
                id: categoryChild,
                profileId: workspace,
                name: 'Lunch',
                parentCategoryId: Value(category),
                archivedAt: Value(occurred),
              ),
            );
        await source
            .into(source.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
                id: transaction,
                profileId: workspace,
                transactionType: 'expense',
                amountInCents: 425,
                walletId: walletId,
                categoryId: Value(categoryChild),
                transactionDate: occurred,
                isCleared: const Value(false),
                payeeOrPayer: const Value('Cafe'),
              receiptPhotoUrl: const Value(receiptSource),
              ),
            );
        await source
            .into(source.expenseTransactions)
            .insert(
              ExpenseTransactionsCompanion.insert(
              id: 'tx_widget_guest_transfer',
                profileId: workspace,
                transactionType: 'transfer',
                amountInCents: 100,
                walletId: walletId,
                toWalletId: Value(transferWallet),
                transactionDate: occurred,
              ),
            );
        await source
            .into(source.expenseBudgets)
            .insert(
              ExpenseBudgetsCompanion.insert(
                id: budget,
                profileId: workspace,
                categoryId: Value(categoryChild),
                periodType: const Value('weekly'),
                amountInCents: 900,
                startDate: DateTime(2026, 11, 22),
                endDate: Value(DateTime(2026, 12, 22)),
                alertThresholdPercent: const Value(65),
              ),
            );
        await source
            .into(source.expenseRecurringRules)
            .insert(
              ExpenseRecurringRulesCompanion.insert(
                id: recurrence,
                profileId: workspace,
                templateJson: jsonEncode({
                  'type': 'expense',
                  'amountInCents': 425,
                  'walletAccountId': walletId,
                  'categoryAccountId': categoryChild,
                }),
                nextRunDate: nextRun,
                intervalType: 'monthly',
              ),
            );
        await source
            .into(source.userPreferences)
            .insert(
              UserPreferencesCompanion.insert(
                key: 'default_expense_wallet',
                profileId: const Value(workspace),
                value: walletId,
              ),
            );
        expect(
          await GuestWorkspaceTransfer(source, destination, sync).stage(),
          [workspace],
        );
        expect(
          await destination.select(destination.expenseTransactions).get(),
          hasLength(2),
        );
        expect(
          (await destination.select(destination.userProfiles).getSingle()).name,
          'Existing account',
        );
        sync.selectWorkspace(workspace);
        if (interrupted) {
          gateway.afterSubmit = () => gateway.loseNextResponse = true;
          await expectLater(
            sync.synchronize(),
            throwsA(isA<SocketException>()),
          );
          expect(server.commits[workspace], hasLength(1));
          expect(await sync.isReconciled(workspace), isFalse);
          expect(
            await source.select(source.expenseTransactions).get(),
            hasLength(2),
          );
          await destination.close();
          destination = AppDatabase(NativeDatabase(destinationFile), actor);
          sync = engine();
          expect(
            await GuestWorkspaceTransfer(source, destination, sync).stage(),
            [workspace],
          );
          sync.selectWorkspace(workspace);
        }
        expect(await sync.synchronize(), WorkspaceSyncOutcome.current);
        await sync.finishGuestTransfer(workspace, otherActor);
        final previousCount = server.commits[workspace]!.length;
        expect(
          await GuestWorkspaceTransfer(source, destination, sync).stage(),
          [workspace],
        );
        expect(await sync.synchronize(), WorkspaceSyncOutcome.current);
        expect(server.commits[workspace], hasLength(previousCount));
        expect(server.commits[otherWorkspace], hasLength(1));
        expect(
          await destination.select(destination.profiles).get(),
          hasLength(2),
        );
        final wallets = await destination
            .select(destination.expenseWallets)
            .get();
        expect(
          wallets
              .singleWhere((row) => row.id == walletId)
              .currentBalanceInCents,
          1975,
        );
        expect(
          wallets.singleWhere((row) => row.id == walletId).isArchived,
          isTrue,
        );
        expect(
          wallets
              .singleWhere((row) => row.id == transferWallet)
              .currentBalanceInCents,
          100,
        );
        expect(
          wallets
              .singleWhere((row) => row.profileId == otherWorkspace)
              .currentBalanceInCents,
          700,
        );
        final savedTransaction =
            (await destination.select(destination.expenseTransactions).get())
                .singleWhere((row) => row.id == transaction);
        expect(savedTransaction.isCleared, isFalse);
        expect(savedTransaction.payeeOrPayer, 'Cafe');
        final receiptKey = server.transactions[(workspace, transaction)]![
          'receipt_object_key'
        ] as String;
        expect(receiptKey, startsWith('workspaces/$workspace/'));
        expect(savedTransaction.receiptPhotoUrl, 'paypr-receipt:$receiptKey');
        expect(
          await guestReceiptSourceFor(destination, workspace, receiptKey),
          receiptSource,
        );
        expect(
          (await destination.select(destination.expenseBudgets).getSingle())
              .alertThresholdPercent,
          65,
        );
        expect(
          (await destination
                  .select(destination.expenseRecurringRules)
                  .getSingle())
              .nextRunDate,
          nextRun,
        );
        expect(
          (await source.select(source.profiles).getSingle()).ownerId,
          otherActor,
        );
      },
    );
  }

  test(
    'a guest transfer collision rolls back all rows and queued commands',
    () async {
      final source = AppDatabase(NativeDatabase.memory(), otherActor);
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(source.close);
      addTearDown(db.close);
      for (final id in [workspace, otherWorkspace]) {
        await source
            .into(source.profiles)
            .insert(
              ProfilesCompanion.insert(
                id: id,
                name: 'Guest',
                ownerId: const Value(otherActor),
              ),
            );
      }
      await db
          .into(db.profiles)
          .insert(
            ProfilesCompanion.insert(
              id: otherWorkspace,
              name: 'Account',
              ownerId: const Value(actor),
            ),
          );
      final engine = WorkspaceSyncEngine(
        db: db,
        gateway: _Gateway(_Server()),
        replica: DriftWorkspaceReplica(db),
      );
      await expectLater(
        GuestWorkspaceTransfer(source, db, engine).stage(),
        throwsA(anything),
      );
      expect((await db.select(db.profiles).getSingle()).name, 'Account');
      expect(
        await db.customSelect('SELECT * FROM workspace_command_outbox').get(),
        isEmpty,
      );
      expect(await source.select(source.profiles).get(), hasLength(2));
    },
  );

  for (final action in ['delete', 'archive', 'restore']) {
    test('a pending category $action survives a newer snapshot', () async {
      final archive = action == 'archive';
      final deleted = action == 'delete';
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      final server = _Server();
      final normalized = WorkspaceSyncEngine(
        db: db,
        gateway: _Gateway(server),
        replica: DriftWorkspaceReplica(db),
      );
      final sync = SyncEngine(
        db: db,
        activeUserId: actor,
        gateway: FakeGateway(),
        workspaceSync: normalized,
      );
      addTearDown(sync.dispose);
      await db.into(db.profiles).insert(ProfilesCompanion.insert(
        id: workspace, name: 'Expense', ownerId: const Value(actor),
      ));
      await db.into(db.expenseCategories).insert(ExpenseCategoriesCompanion.insert(
        id: recordId,
        profileId: workspace,
        name: 'Old name',
        revision: const Value(1),
        archivedAt: Value(archive ? DateTime.utc(2026, 11, 23) : null),
        isDeleted: Value(deleted),
      ));
      await enqueueMutation(
        db: db,
        table: 'exp_categories',
        recordId: recordId,
        type: deleted ? 'DELETE' : 'UPDATE',
        fullRowMap: {'id': recordId, 'profile_id': workspace, 'is_deleted': deleted},
      );
      server.transactions[(workspace, recordId)] = {
        'name': 'Old name',
        'category_type': 'expense',
        'revision': '1',
        'created_at': '2026-11-22T00:00:00Z',
        'updated_at': '2026-11-22T00:00:00Z',
        if (action == 'restore') 'archived_at': '2026-11-22T00:00:00Z',
      };
      server.submit(workspace, uuid.v4(), 'write_entity', {
        'table': 'expense_categories',
        'id': recordId,
        'expected_revision': 1,
        'fields': {'name': 'New cloud name'},
      });

      final result = await sync.syncAll(companyId: workspace);
      expect(result.success, isTrue);
      expect((await sync.syncAll(companyId: workspace)).success, isTrue);
      final local = await db.select(db.expenseCategories).getSingle();
      expect(local.isDeleted, deleted);
      expect(local.archivedAt != null, archive);
      expect(local.name, 'New cloud name');
      expect(local.revision, 3);
    });
  }

  test('business and bank details synchronize to their own ledger profiles', () async {
    final db = AppDatabase(NativeDatabase.memory(), actor);
    addTearDown(db.close);
    final server = _Server();
    final sync = SyncEngine(
      db: db,
      activeUserId: actor,
      gateway: FakeGateway(),
      workspaceSync: WorkspaceSyncEngine(
        db: db,
        gateway: _Gateway(server),
        replica: DriftWorkspaceReplica(db),
      ),
    );
    addTearDown(sync.dispose);
    for (final (id, name, gst, upi) in [
      (workspace, 'North Business', 'GST-NORTH', 'north@upi'),
      (otherWorkspace, 'South Business', 'GST-SOUTH', 'south@upi'),
    ]) {
      server.transactions[(id, id)] = {
        'revision': '1',
        'created_at': '2026-11-22T00:00:00Z',
        'updated_at': '2026-11-22T00:00:00Z',
      };
      await db.into(db.profiles).insert(ProfilesCompanion.insert(
        id: id, name: name, ownerId: const Value(actor),
        profileType: const Value('ledger'), revision: const Value(1),
      ));
      await db.into(db.companies).insert(CompaniesCompanion.insert(
        id: id, name: name, legalName: name, profileId: Value(id),
        ownerId: const Value(actor), revision: const Value(1),
        gstin: Value(gst), upiId: Value(upi),
      ));
      await enqueueMutation(
        db: db, table: 'companies', recordId: id, type: 'UPSERT',
        fullRowMap: {'id': id, 'profile_id': id},
      );
      expect((await sync.pushQueue(companyId: id)).success, isTrue);
      expect(server.transactions[(id, id)], containsPair('tax_registration_no', gst));
      expect(server.transactions[(id, id)], containsPair('payment_address', upi));
    }
    final companies = await (db.select(db.companies)
      ..orderBy([(row) => OrderingTerm.asc(row.id)])).get();
    expect(companies.map((row) => row.upiId), ['north@upi', 'south@upi']);
    expect(companies.map((row) => row.revision), [2, 2]);
    expect(await db.select(db.userProfiles).get(), isEmpty);
  });

  test('committed account edits upload without selecting a workspace', () async {
    final device = await _device(_Gateway(_Server()));
    addTearDown(device.db.close);
    final gateway = FakeGateway();
    final sync = SyncEngine(
      db: device.db,
      activeUserId: actor,
      gateway: gateway,
      workspaceSync: device.engine,
    );
    addTearDown(sync.dispose);
    sync.startUploadingEdits();

    final uploaded = device.db.select(device.db.userProfiles).watch().firstWhere(
      (rows) => rows.any((row) => row.syncStatus == SyncRecordStatus.synced),
    );
    await device.db.transaction(() async {
      await device.db.into(device.db.userProfiles).insert(
        UserProfilesCompanion.insert(
          id: actor,
          name: 'Updated name',
          phoneNumber: '5550100',
          email: 'updated@example.test',
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );
      await enqueueMutation(
        db: device.db,
        table: 'user_profiles',
        recordId: actor,
        type: 'UPSERT',
        fullRowMap: {
          'id': actor,
          'name': 'Updated name',
          'phoneNumber': '5550100',
          'email': 'updated@example.test',
        },
      );
      expect(gateway.getRow('user_profiles', actor), isNull);
    });

    await uploaded.timeout(const Duration(seconds: 5));
    expect(gateway.getRow('user_profiles', actor), containsPair('phone_number', '5550100'));
    expect(gateway.getRow('user_profiles', actor), containsPair('email', 'updated@example.test'));
  });

  test(
    'a committed Expense category preserves its archive status when uploaded',
    () async {
      final server = _Server();
      final device = await _device(_Gateway(server));
      addTearDown(device.db.close);
      final sync = SyncEngine(
        db: device.db,
        activeUserId: actor,
        workspaceSync: device.engine,
      );
      addTearDown(sync.dispose);
      await device.db
          .into(device.db.profiles)
          .insert(
            ProfilesCompanion.insert(
              id: workspace,
              name: 'Expense',
              ownerId: const Value(actor),
            ),
          );
      await device.db
          .into(device.db.expenseCategories)
          .insert(
            ExpenseCategoriesCompanion.insert(
              id: recordId,
              profileId: workspace,
              name: 'Food',
              archivedAt: Value(DateTime.utc(2026, 11, 22)),
            ),
          );
      await enqueueMutation(
        db: device.db,
        table: 'exp_categories',
        recordId: recordId,
        type: 'INSERT',
        fullRowMap: {
          'id': recordId,
          'profile_id': workspace,
          'name': 'Food',
          'category_type': 'expense',
        },
      );
      final pending = await device.db.select(device.db.syncOutbox).getSingle();
      final uploaded = sync.statusStream.firstWhere(
        (status) => status == SyncEngineStatus.success,
      );
      sync.startUploadingEdits();
      await uploaded.timeout(const Duration(seconds: 5));
      expect(await device.db.select(device.db.syncOutbox).get(), isEmpty);
      expect(server.receipts[(workspace, pending.id)], isNotNull);
      expect(
        server.transactions[(workspace, recordId)]?['archived_at'],
        '2026-11-22T00:00:00.000Z',
      );
      expect((await sync.syncAll(companyId: workspace)).success, isTrue);
      expect(server.commits[workspace], hasLength(1));

      await enqueueMutation(
        db: device.db,
        table: 'exp_transactions',
        recordId: uuid.v4(),
        type: 'INSERT',
        fullRowMap: {
          'profile_id': workspace,
          'receipt_photo_url': '/local/receipt.jpg',
        },
      );
      expect((await sync.syncAll(companyId: workspace)).success, isFalse);
      expect(
        (await device.db.select(device.db.syncOutbox).getSingle()).payload,
        contains('/local/receipt.jpg'),
      );
      expect(server.commits[workspace], hasLength(1));
    },
  );

  test(
    'Drift expense projection reconciles a debit-to-liability transfer and tombstone',
    () async {
      final db = AppDatabase(NativeDatabase.memory(), actor);
      addTearDown(db.close);
      final replica = DriftWorkspaceReplica(db);
      const source = '30000000-0000-4000-8000-000000000002';
      const destination = '30000000-0000-4000-8000-000000000003';
      const timestamp = '2026-01-01T00:00:00Z';

      WorkspaceChange wallet(String id, String opening, String type) => WorkspaceChange(
        'expense_wallets',
        {'id': id},
        {
          'id': id,
          'workspace_id': workspace,
          'name': id,
          'wallet_type': type,
          'opening_balance_minor': opening,
          'created_at': timestamp,
          'updated_at': timestamp,
          'revision': '1',
        },
      );
      WorkspaceChange transfer({
        bool deleted = false,
        String scope = workspace,
      }) => WorkspaceChange(
        'expense_transactions',
        {'id': recordId},
        {
          'id': recordId,
          'workspace_id': scope,
          'transaction_type': 'transfer',
          'wallet_id': source,
          'to_wallet_id': destination,
          'amount_minor': '30',
          'occurred_at': timestamp,
          'created_at': timestamp,
          'updated_at': timestamp,
          'revision': deleted ? '2' : '1',
          'deleted_at': deleted ? timestamp : null,
        },
      );
      Future<Map<String, int>> balances() async => {
        for (final row in await db.select(db.expenseWallets).get())
          row.id: row.currentBalanceInCents,
      };

      await db.transaction(
        () => replica.replaceSnapshot(workspace, [
          const WorkspaceChange(
            'workspaces',
            {'id': workspace},
            {
              'id': workspace,
              'owner_user_id': actor,
              'workspace_type': 'expense',
              'lifecycle_state': 'active',
              'name': 'Expense',
              'currency_code': 'INR',
              'created_at': timestamp,
              'updated_at': timestamp,
              'revision': '1',
            },
          ),
          wallet(source, '100', 'debit_card'),
          wallet(destination, '50', 'liability_card'),
          WorkspaceChange('expense_recurring_rules', {'id': recordId}, {
            'id': recordId,
            'workspace_id': workspace,
            'transaction_type': 'expense',
            'wallet_id': source,
            'amount_minor': '30',
            'interval_unit': 'month',
            'interval_count': 1,
            'next_occurrence_on': '2026-02-01',
            'ends_on': '2026-12-31',
            'is_active': true,
            'created_at': timestamp,
            'updated_at': timestamp,
            'revision': '1',
          }),
          transfer(),
        ]),
      );
      expect(await balances(), {source: 70, destination: 20});
      final rule = await db.select(db.expenseRecurringRules).getSingle();
      expect(rule.nextRunDate, DateTime(2026, 2, 1));
      expect(rule.endDate, DateTime(2026, 12, 31));
      await expectLater(
        db.transaction(
          () => replica.applyBatch(workspace, [
            transfer(deleted: true),
            transfer(scope: otherWorkspace),
          ]),
        ),
        throwsFormatException,
      );
      expect(
        (await db.select(db.expenseTransactions).getSingle()).isDeleted,
        isFalse,
      );
      expect(await balances(), {source: 70, destination: 20});
      await db.transaction(
        () => replica.applyBatch(workspace, [transfer(deleted: true)]),
      );
      expect(await balances(), {source: 100, destination: 50});
    },
  );

  test('database serialization failures preserve the queued intent', () async {
    final server = _Server();
    final gateway = _Gateway(server);
    final device = await _device(gateway);
    addTearDown(device.db.close);
    final operation = await _enqueue(
      device,
      _transaction(0, fields: {'amount_minor': '80'}),
    );
    gateway.failNextSubmit = const PostgrestException(
      code: '40001',
      message: 'could not serialize access due to concurrent update',
    );
    await expectLater(
      device.engine.synchronize(),
      throwsA(isA<PostgrestException>()),
    );
    expect(await device.engine.rejectionFor(workspace, operation), isNull);
    expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
    expect(server.commits[workspace], hasLength(1));
  });

  test('rejected SGD workspace creation preserves local setup and retries', () async {
    final gateway = _Gateway(_Server())..deleted = true;
    final device = await _device(gateway);
    addTearDown(device.db.close);
    final operation = await _enqueue(device, {
      'id': workspace,
      'currency_code': 'SGD',
    }, kind: 'create_workspace');
    gateway.failNextSubmit = const PostgrestException(
      code: '23514',
      message: 'workspace currency constraint',
    );

    expect(await device.engine.synchronize(), WorkspaceSyncOutcome.conflicted);
    expect(await device.engine.checkpoint(workspace), isNull);
    expect(await device.engine.rejectionFor(workspace, operation), '23514');

    gateway.deleted = false;
    expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
    expect(await device.engine.rejectionFor(workspace, operation), isNull);
    expect(await device.engine.hasPendingCreation(workspace), isFalse);
  });

  test('Supabase transport sends the normalized command contract', () async {
    final requests = <http.Request>[];
    final client = SupabaseClient(
      'https://ledgerpulse.example.invalid',
      'fixture-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          '{"sequence":"9007199254740993","replayed":false}',
          200,
          headers: {'Content-Type': 'application/json'},
          request: request,
        );
      }),
    );
    addTearDown(client.dispose);
    final gateway = SupabaseWorkspaceCommandGateway(client);
    final operation = uuid.v4();
    await gateway.submit(
      workspace,
      operation,
      'write_entity',
      _transaction(4, fields: {'amount_minor': '9007199254740993'}),
    );
    await gateway.pull(workspace, '9007199254740993');
    expect(requests[0].url.path, '/rest/v1/rpc/ledgerpulse_command');
    final body = jsonDecode(requests[0].body) as SyncJson;
    expect(body['p_workspace'], workspace);
    expect(body['p_operation'], operation);
    expect(body['p_protocol'], 1);
    expect((body['p_data'] as SyncJson)['expected_revision'], 4);
    expect(requests[1].url.path, '/rest/v1/rpc/ledgerpulse_pull');
    expect(
      (jsonDecode(requests[1].body) as SyncJson)['p_after'],
      '9007199254740993',
    );
  });

  test(
    'offline intent survives reopen and lost acknowledgement replays once',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'workspace_sync_',
      );
      final file = File('${directory.path}/user.sqlite');
      addTearDown(() => directory.delete(recursive: true));
      final server = _Server();
      final gateway = _Gateway(server)..session = null;
      final operation = uuid.v4();
      final first = await _device(gateway, executor: NativeDatabase(file));
      await first.engine.enqueue(
        workspace: workspace,
        operationId: operation,
        kind: 'write_entity',
        data: _transaction(0, fields: {'amount_minor': '500'}),
        applyLocal: () => first.replica.pending(operation),
      );
      expect(await first.engine.synchronize(), WorkspaceSyncOutcome.suspended);
      expect(server.commits[workspace], isNull);
      await first.db.close();

      gateway.session = (userId: actor, generation: 'reconnected');
      final restarted = await _device(gateway, executor: NativeDatabase(file));
      addTearDown(restarted.db.close);
      expect(await restarted.replica.pendingCount(), 1);
      gateway.loseNextResponse = true;
      await expectLater(
        restarted.engine.synchronize(),
        throwsA(isA<SocketException>()),
      );
      expect(server.commits[workspace], hasLength(1));
      expect(
        await restarted.engine.synchronize(),
        WorkspaceSyncOutcome.current,
      );
      expect(await restarted.engine.checkpoint(workspace), BigInt.one);
      expect(await restarted.replica.pendingCount(), 0);
      expect(
        (await restarted.replica.rows(
          workspace,
          'expense_transactions',
        )).single['amount_minor'],
        '500',
      );
      await restarted.engine.enqueue(
        workspace: workspace,
        operationId: operation,
        kind: 'write_entity',
        data: _transaction(0, fields: {'amount_minor': '500'}),
        applyLocal: () => fail('A completed intent must not apply again.'),
      );
      expect(
        await restarted.engine.synchronize(),
        WorkspaceSyncOutcome.current,
      );
      expect(server.commits[workspace], hasLength(1));
    },
  );

  test('devices reconcile revision conflicts and delayed tombstones', () async {
    final server = _Server();
    final a = await _device(_Gateway(server));
    final b = await _device(_Gateway(server));
    addTearDown(a.db.close);
    addTearDown(b.db.close);
    await _enqueue(a, _transaction(0, fields: {'amount_minor': '500'}));
    await a.engine.synchronize();
    await b.engine.synchronize();

    final stale = await _enqueue(
      b,
      _transaction(1, fields: {'amount_minor': '900'}),
    );
    await _enqueue(a, _transaction(1, fields: {'deleted_at': true}));
    await a.engine.synchronize();
    expect(await b.engine.synchronize(), WorkspaceSyncOutcome.conflicted);
    expect(await b.engine.rejectionFor(workspace, stale), '40001');
    final tombstone = (await b.replica.rows(
      workspace,
      'expense_transactions',
    )).single;
    expect(tombstone['deleted_at'], isNotNull);
    expect(tombstone['amount_minor'], '500');
    expect(server.commits[workspace], hasLength(2));

    await b.engine.discardRejected(
      workspace: workspace,
      operationId: stale,
      discardLocal: () => b.replica.removePending(stale),
    );
    await _enqueue(b, _transaction(2, fields: {'deleted_at': null}));
    expect(await b.engine.synchronize(), WorkspaceSyncOutcome.current);
    expect(await a.engine.synchronize(), WorkspaceSyncOutcome.current);
    expect(
      await a.replica.rows(workspace, 'expense_transactions'),
      await b.replica.rows(workspace, 'expense_transactions'),
    );
    expect(
      (await a.replica.rows(
        workspace,
        'expense_transactions',
      )).single['deleted_at'],
      isNull,
    );
  });

  test(
    'journal and correction batches roll back with their cursor on interruption',
    () async {
      final server = _Server();
      final a = await _device(_Gateway(server));
      final b = await _device(_Gateway(server));
      addTearDown(a.db.close);
      addTearDown(b.db.close);
      await b.engine.synchronize(); // Empty snapshot at sequence zero.
      await _enqueue(a, {'id': uuid.v4()}, kind: 'post_journal');
      await a.engine.synchronize();

      b.replica.failBatch = true;
      await expectLater(b.engine.synchronize(), throwsStateError);
      expect(await b.engine.checkpoint(workspace), BigInt.zero);
      expect(await b.replica.rows(workspace, 'ledger_journals'), isEmpty);
      expect(await b.replica.rows(workspace, 'ledger_journal_lines'), isEmpty);

      b.replica.failBatch = false;
      await b.engine.synchronize();
      expect(await b.replica.rows(workspace, 'ledger_journals'), hasLength(1));
      expect(
        await b.replica.rows(workspace, 'ledger_journal_lines'),
        hasLength(2),
      );
      await _enqueue(a, {'id': uuid.v4()}, kind: 'reverse_journal');
      await a.engine.synchronize();
      await b.engine.synchronize();
      final lines = await b.replica.rows(workspace, 'ledger_journal_lines');
      expect(lines, hasLength(4));
      expect(
        lines.fold<int>(
          0,
          (total, line) =>
              total +
              int.parse(line['debit_minor'] as String) -
              int.parse(line['credit_minor'] as String),
        ),
        0,
      );
      expect(await b.engine.checkpoint(workspace), BigInt.two);
    },
  );

  test(
    'workspace switch and account change suspend outstanding requests',
    () async {
      final server = _Server();
      final gateway = _Gateway(server);
      final device = await _device(gateway);
      addTearDown(device.db.close);
      await device.engine.synchronize();
      await _enqueue(device, _transaction(0, fields: {'amount_minor': '80'}));
      gateway.afterSubmit = () => device.engine.selectWorkspace(otherWorkspace);
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.suspended);
      expect(await device.engine.checkpoint(workspace), BigInt.zero);
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
      expect(
        await device.replica.rows(otherWorkspace, 'expense_transactions'),
        isEmpty,
      );

      device.engine.selectWorkspace(workspace);
      gateway.afterSubmit = () =>
          gateway.session = (userId: otherActor, generation: 'switched');
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.suspended);
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.suspended);
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        isEmpty,
      );
      expect(server.commits[workspace], hasLength(1));

      gateway.session = (userId: actor, generation: 'refreshed');
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        hasLength(1),
      );
    },
  );

  test(
    'foreign rows reject the full batch and resnapshot reconciles',
    () async {
      final server = _Server();
      final gateway = _Gateway(server);
      final device = await _device(gateway);
      addTearDown(device.db.close);
      await device.engine.synchronize();
      await _enqueue(device, _transaction(0, fields: {'amount_minor': '90'}));
      gateway.foreignRow = true;
      await expectLater(device.engine.synchronize(), throwsFormatException);
      expect(await device.engine.checkpoint(workspace), BigInt.zero);
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        isEmpty,
      );
      expect(
        await device.replica.rows(otherWorkspace, 'expense_transactions'),
        isEmpty,
      );
      gateway.foreignRow = false;
      gateway.resnapshot = true;
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
      expect(await device.engine.checkpoint(workspace), BigInt.one);
    },
  );

  test(
    'workspace deletion clears its confirmed copy and restore resnapshots',
    () async {
      final gateway = _Gateway(_Server());
      final device = await _device(gateway);
      addTearDown(device.db.close);
      await _enqueue(device, _transaction(0, fields: {'amount_minor': '300'}));
      await device.engine.synchronize();
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        hasLength(1),
      );
      gateway.deleted = true;
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.deleted);
      expect(await device.engine.checkpoint(workspace), isNull);
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        isEmpty,
      );
      gateway.deleted = false;
      expect(await device.engine.synchronize(), WorkspaceSyncOutcome.current);
      expect(
        await device.replica.rows(workspace, 'expense_transactions'),
        hasLength(1),
      );
    },
  );

  test('legacy sync rejects a remote row from another workspace', () async {
    final db = AppDatabase(NativeDatabase.memory(), actor);
    final engine = SyncEngine(
      db: db,
      activeUserId: actor,
      gateway: _ForeignLegacyGateway(),
    );
    addTearDown(db.close);
    addTearDown(engine.dispose);
    final result = await engine.pullChanges(companyId: workspace);
    expect(
      result.tableErrors['accounts'],
      contains('Foreign or missing scope'),
    );
    expect(await db.select(db.accounts).get(), isEmpty);
    expect(await db.select(db.syncState).get(), isEmpty);
  });
}

SyncJson _transaction(int revision, {required SyncJson fields}) => {
  'table': 'expense_transactions',
  'id': recordId,
  'expected_revision': revision,
  'fields': fields,
};

typedef _Device = ({
  AppDatabase db,
  _Replica replica,
  WorkspaceSyncEngine engine,
});

Future<_Device> _device(_Gateway gateway, {NativeDatabase? executor}) async {
  final db = AppDatabase(executor ?? NativeDatabase.memory(), actor);
  final replica = _Replica(db);
  await replica.initialize();
  final engine = WorkspaceSyncEngine(db: db, gateway: gateway, replica: replica)
    ..selectWorkspace(workspace);
  return (db: db, replica: replica, engine: engine);
}

Future<String> _enqueue(
  _Device device,
  SyncJson data, {
  String kind = 'write_entity',
}) async {
  final id = uuid.v4();
  await device.engine.enqueue(
    workspace: workspace,
    operationId: id,
    kind: kind,
    data: data,
    applyLocal: () => device.replica.pending(id),
  );
  return id;
}

class _Replica implements WorkspaceReplica {
  final AppDatabase db;
  bool failBatch = false;

  _Replica(this.db);

  Future<void> initialize() async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS test_replica(
        workspace TEXT, table_name TEXT, id TEXT, row TEXT,
        PRIMARY KEY(workspace,table_name,id)
      )
    ''');
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS test_pending(id TEXT PRIMARY KEY)',
    );
  }

  Future<void> pending(String id) =>
      db.customStatement('INSERT INTO test_pending VALUES (?)', [id]);

  Future<void> removePending(String id) =>
      db.customStatement('DELETE FROM test_pending WHERE id = ?', [id]);

  Future<int> pendingCount() async =>
      (await db
              .customSelect('SELECT count(*) AS count FROM test_pending')
              .getSingle())
          .read<int>('count');

  Future<List<SyncJson>> rows(String workspace, String table) async {
    final records = await db
        .customSelect(
          'SELECT row FROM test_replica WHERE workspace = ? AND table_name = ? ORDER BY id',
          variables: [Variable(workspace), Variable(table)],
        )
        .get();
    return records
        .map((row) => jsonDecode(row.read<String>('row')) as SyncJson)
        .toList();
  }

  @override
  Future<void> applyBatch(
    String workspaceId,
    List<WorkspaceChange> changes,
  ) async {
    for (final change in changes) {
      if (change.row == null) {
        await db.customStatement(
          'DELETE FROM test_replica WHERE workspace = ? AND table_name = ? AND id = ?',
          [workspaceId, change.table, change.key['id']],
        );
      } else {
        await db.customStatement(
          'INSERT OR REPLACE INTO test_replica VALUES (?, ?, ?, ?)',
          [
            workspaceId,
            change.table,
            change.key.values.join('/'),
            jsonEncode(change.row),
          ],
        );
      }
      if (failBatch) throw StateError('Interrupted projection');
    }
  }

  @override
  Future<void> replaceSnapshot(
    String workspaceId,
    List<WorkspaceChange> rows,
  ) async {
    await clear(workspaceId);
    await applyBatch(workspaceId, rows);
  }

  @override
  Future<void> confirmOperations(
    String workspaceId,
    List<String> operationIds,
  ) async {
    for (final id in operationIds) {
      await removePending(id);
    }
  }

  @override
  Future<void> clear(String workspaceId) => db.customStatement(
    'DELETE FROM test_replica WHERE workspace = ?',
    [workspaceId],
  );
}

class _Gateway implements WorkspaceCommandGateway {
  final _Server server;
  bool loseNextResponse = false;
  PostgrestException? failNextSubmit;
  bool foreignRow = false;
  bool resnapshot = false;
  bool deleted = false;
  void Function()? afterSubmit;

  _Gateway(this.server);

  @override
  WorkspaceSyncSession? session = (userId: actor, generation: 'first');

  @override
  Future<SyncJson> submit(
    String workspace,
    String id,
    String kind,
    SyncJson data,
  ) async {
    final failure = failNextSubmit;
    failNextSubmit = null;
    if (failure != null) throw failure;
    final receipt = server.submit(workspace, id, kind, data);
    final callback = afterSubmit;
    afterSubmit = null;
    callback?.call();
    if (loseNextResponse) {
      loseNextResponse = false;
      throw const SocketException(
        'Response lost after server accepted operation.',
      );
    }
    return receipt;
  }

  @override
  Future<SyncJson> pull(String workspace, String after) async {
    final all = server.commits[workspace] ?? [];
    if (deleted) return {'status': 'deleted', 'head': '${all.length}'};
    if (resnapshot) {
      resnapshot = false;
      return {'status': 'resnapshot', 'head': '${all.length}'};
    }
    final batches = all.skip(int.parse(after)).toList();
    if (foreignRow && batches.isNotEmpty) {
      final batch = Map<String, dynamic>.from(batches.first);
      final changes = List<SyncJson>.from(batch['changes'] as List);
      changes.add(
        _change('expense_transactions', uuid.v4(), otherWorkspace, {}),
      );
      batch['changes'] = changes;
      batches[0] = batch;
    }
    return {'status': 'ok', 'head': '${all.length}', 'batches': batches};
  }

  @override
  Future<SyncJson> snapshot(String workspace) async {
    final all = server.commits[workspace] ?? [];
    final tables = <String, Map<String, SyncJson>>{};
    for (final batch in all) {
      for (final change in batch['changes'] as List<SyncJson>) {
        tables.putIfAbsent(
              change['table'] as String,
              () => {},
            )[(change['key'] as SyncJson).values.join('/')] =
            change['row'] as SyncJson;
      }
    }
    if (tables.containsKey('ledger_profiles')) {
      for (final table in ledgerFinancialTables) {
        tables.putIfAbsent(table, () => {});
      }
    }
    return {
      'protocol': 1,
      'head': '${all.length}',
      'workspace': server.workspaces[workspace] ?? {
        'id': workspace,
        'owner_user_id': actor,
        'workspace_type': tables.containsKey('ledger_profiles') ? 'ledger' : 'expense',
        'name': 'Workspace',
        'currency_code': 'INR',
        'created_at': '2026-11-22T00:00:00Z',
        'updated_at': '2026-11-22T00:00:00Z',
        'revision': '1',
        'lifecycle_state': deleted ? 'deleted' : 'active',
      },
      'tables': deleted
          ? <String, dynamic>{}
          : tables.map(
              (table, entries) => MapEntry(table, entries.values.toList()),
            ),
    };
  }
}

class _ForeignLegacyGateway extends FakeGateway {
  @override
  Future<List<SyncJson>> pullRows({
    required String table,
    required String companyId,
    String? activeUserId,
    DateTime? cursor,
    int pageSize = 500,
    int offset = 0,
    DateTime? afterUpdatedAt,
    String? afterId,
  }) async {
    if (table != 'accounts') return [];
    return [
      {
        'id': recordId,
        'company_id': otherWorkspace,
        'name': 'Out of scope',
        'updated_at': '2026-07-01T00:00:00Z',
      },
    ];
  }
}

class _Server {
  final commits = <String, List<SyncJson>>{};
  final receipts = <(String, String), (String, String)>{};
  final transactions = <(String, String), SyncJson>{};
  final workspaces = <String, SyncJson>{};

  SyncJson submit(
    String workspace,
    String operation,
    String kind,
    SyncJson data,
  ) {
    final hash = jsonEncode([kind, data]);
    final previous = receipts[(workspace, operation)];
    if (previous != null) {
      if (previous.$1 != hash) {
        throw const PostgrestException(message: 'conflict', code: '23505');
      }
      return {'sequence': previous.$2, 'replayed': true};
    }
    final changes = <SyncJson>[];
    if (kind == 'create_workspace') {
      if (workspaces.containsKey(workspace)) {
        throw const PostgrestException(
          message: 'workspace exists',
          code: '23505',
        );
      }
      workspaces[workspace] = {
        'id': workspace,
        'owner_user_id': actor,
        'workspace_type': data['workspace_type'],
        'name': data['name'],
        'currency_code': data['currency_code'],
        'created_at': '2026-11-22T00:00:00Z',
        'updated_at': '2026-11-22T00:00:00Z',
        'revision': '1',
        'lifecycle_state': 'active',
      };
    } else if (kind == 'set_default_wallet') {
      changes.add(_change('expense_profiles', workspace, workspace, {
        'default_wallet_id': data['wallet_id'],
      }));
    } else if (kind == 'write_entity') {
      final id = data['id'] as String;
      final old = transactions[(workspace, id)] ?? {};
      final revision = int.parse(old['revision'] as String? ?? '0');
      if (data['expected_revision'] != revision) {
        throw const PostgrestException(
          message: 'entity revision conflict',
          code: '40001',
        );
      }
      final row = {
        ...old,
        ...data['fields'] as SyncJson,
        'revision': '${revision + 1}',
      };
      transactions[(workspace, id)] = row;
      changes.add(_change(data['table'] as String, id, workspace, row));
    } else {
      final id = data['id'] as String;
      changes.add(
        _change('ledger_journals', id, workspace, {'source_kind': kind}),
      );
      final reversing = kind == 'reverse_journal';
      changes.add(
        _change('ledger_journal_lines', uuid.v4(), workspace, {
          'journal_id': id,
          'debit_minor': reversing ? '0' : '20',
          'credit_minor': reversing ? '20' : '0',
        }),
      );
      changes.add(
        _change('ledger_journal_lines', uuid.v4(), workspace, {
          'journal_id': id,
          'credit_minor': reversing ? '0' : '20',
          'debit_minor': reversing ? '20' : '0',
        }),
      );
    }
    final list = commits.putIfAbsent(workspace, () => []);
    final sequence = '${list.length + 1}';
    list.add({
      'sequence': sequence,
      'operation_id': operation,
      'changes': changes,
    });
    receipts[(workspace, operation)] = (hash, sequence);
    return {'sequence': sequence, 'replayed': false};
  }
}

SyncJson _change(String table, String id, String workspace, SyncJson fields) =>
    {
      'table': table,
      'key': {
        if (table == 'ledger_profiles' || table == 'expense_profiles')
          'workspace_id': workspace
        else
          'id': id,
      },
      'row': {...fields, 'id': id, 'workspace_id': workspace},
    };
