import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/sync_codec.dart';
import '../../core/network/workspace_sync_engine.dart';
import '../models/recurring_rule_model.dart';
import 'database.dart';

const guestTransferSourceKey = 'guest_transfer_source';

/// Copies an immutable guest snapshot and its cloud commands in one Drift
/// transaction. The guest database is retained as a recovery copy.
class GuestWorkspaceTransfer {
  GuestWorkspaceTransfer(this.source, this.destination, this.sync);

  final AppDatabase source;
  final AppDatabase destination;
  final WorkspaceSyncEngine sync;
  static const _key = 'guest_workspace_transfer';
  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
  );

  Future<List<String>> stage({
    String? name,
    String? email,
    String? phone,
  }) async {
    if (source.userId == destination.userId || destination != sync.db) {
      throw StateError('Invalid guest transfer scope.');
    }
    final previous = await _stagedWorkspaces();
    if (previous != null) return previous;
    final (guest, workspaces) = await source.transaction(() async {
      final binding =
          await (source.select(source.userPreferences)..where(
                (row) =>
                    row.key.equals(guestTransferSourceKey) &
                    row.profileId.equals(source.userId),
              ))
              .getSingleOrNull();
      if (binding != null && binding.value != destination.userId) {
        throw StateError('Guest data is linked to a different account.');
      }
      await source
          .into(source.userPreferences)
          .insertOnConflictUpdate(
            UserPreferencesCompanion.insert(
              key: guestTransferSourceKey,
              profileId: Value(source.userId),
              value: destination.userId,
            ),
          );

      final profiles =
          await (source.select(source.profiles)..where(
                (row) =>
                    row.ownerId.equals(source.userId) &
                    row.isDeleted.equals(false),
              ))
              .get();
      final workspaces = <_GuestWorkspace>[];
      for (final profile in profiles) {
        if (profile.profileType != 'expense') {
          throw StateError('Only Expense workspaces can be transferred.');
        }
        workspaces.add(await _readWorkspace(profile));
      }
      final guest = await (source.select(
        source.userProfiles,
      )..where((row) => row.id.equals(source.userId))).getSingleOrNull();
      return (guest, workspaces);
    });
    await sync.prepareStorage();
    return destination.transaction(() async {
      final alreadyStaged = await _stagedWorkspaces();
      if (alreadyStaged != null) return alreadyStaged;
      for (final workspace in workspaces) {
        await _stageWorkspace(workspace);
      }
      final workspaceIds = workspaces
          .map((workspace) => workspace.profile.id)
          .toList();
      if (guest != null) {
        // A locally cached account identity always takes precedence.
        await destination
            .into(destination.userProfiles)
            .insert(
              guest.copyWith(
                id: destination.userId,
                name: name ?? guest.name,
                email: email ?? '',
                phoneNumber: phone ?? '',
                companiesJson: const Value(null),
                syncStatus: SyncRecordStatus.synced,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      await destination
          .into(destination.userPreferences)
          .insert(
            UserPreferencesCompanion.insert(
              key: _key,
              profileId: Value(source.userId),
              value: jsonEncode(workspaceIds),
            ),
          );
      return workspaceIds;
    });
  }

  Future<List<String>?> _stagedWorkspaces() async {
    final marker =
        await (destination.select(destination.userPreferences)..where(
              (row) =>
                  row.key.equals(_key) & row.profileId.equals(source.userId),
            ))
            .getSingleOrNull();
    return marker == null
        ? null
        : (jsonDecode(marker.value) as List).cast<String>();
  }

  Future<_GuestWorkspace> _readWorkspace(ProfileTableData profile) async {
    final workspace = profile.id;
    final companies =
        await (source.select(source.companies)..where(
              (row) =>
                  row.profileId.equals(workspace) | row.id.equals(workspace),
            ))
            .get();
    final membership =
        await (source.select(source.sharedMemberships)..where(
              (row) =>
                  row.profileId.equals(workspace) &
                  row.accountId.equals(source.userId),
            ))
            .getSingleOrNull();
    final preferences = await (source.select(
      source.userPreferences,
    )..where((row) => row.profileId.equals(workspace))).get();
    final wallets = await (source.select(
      source.expenseWallets,
    )..where((row) => row.profileId.equals(workspace))).get();
    final categories = await (source.select(
      source.expenseCategories,
    )..where((row) => row.profileId.equals(workspace))).get();
    final guestTransactions = await (source.select(
      source.expenseTransactions,
    )..where((row) => row.profileId.equals(workspace))).get();
    final migratedIds = {
      for (final transaction in guestTransactions)
        if (!_uuid.hasMatch(transaction.id))
          transaction.id: const Uuid().v5(
            Namespace.url.value,
            'paypr:guest:$workspace:transaction:${transaction.id}',
          ),
    };
    final transactions = [
      for (final transaction in guestTransactions)
        transaction.copyWith(id: migratedIds[transaction.id]),
    ];
    final budgets = await (source.select(
      source.expenseBudgets,
    )..where((row) => row.profileId.equals(workspace))).get();
    final recurring = await (source.select(
      source.expenseRecurringRules,
    )..where((row) => row.profileId.equals(workspace))).get();
    final guestAttachments = await (source.select(
      source.expenseAttachments,
    )..where((row) => row.profileId.equals(workspace))).get();
    final attachments = [
      for (final attachment in guestAttachments)
        attachment.copyWith(
          transactionId: migratedIds[attachment.transactionId],
        ),
    ];
    final audit = await (source.select(
      source.auditLogs,
    )..where((row) => row.companyId.equals(workspace))).get();
    return (
      profile: profile,
      companies: companies,
      membership: membership,
      preferences: preferences,
      wallets: wallets,
      categories: categories,
      transactions: transactions,
      budgets: budgets,
      recurring: recurring,
      attachments: attachments,
      audit: audit,
    );
  }

  Future<void> _stageWorkspace(_GuestWorkspace snapshot) async {
    final (
      :profile,
      :companies,
      :membership,
      :preferences,
      :wallets,
      :categories,
      :transactions,
      :budgets,
      :recurring,
      :attachments,
      :audit,
    ) = snapshot;
    final workspace = profile.id;
    final account = destination.userId;
    // An identity collision rolls back the entire import.
    await destination
        .into(destination.profiles)
        .insert(
          profile.copyWith(
            ownerId: Value(account),
            syncStatus: SyncRecordStatus.pending,
          ),
        );
    await destination
        .into(destination.userPreferences)
        .insert(
          UserPreferencesCompanion.insert(
            key: pendingGuestWorkspaceTransferKey,
            profileId: Value(workspace),
            value: source.userId,
          ),
        );
    await _enqueue(workspace, 'workspace', 'create_workspace', {
      'workspace_type': 'expense',
      'name': profile.name,
      'currency_code': profile.currencyCode,
      'time_zone': 'UTC',
    });
    await destination.batch((batch) {
      for (final company in companies) {
        batch.insert(
          destination.companies,
          company.copyWith(ownerId: Value(account), isCloudSyncEnabled: true),
        );
      }
      if (membership != null) {
        batch.insert(
          destination.sharedMemberships,
          membership.copyWith(accountId: account),
        );
      }
      batch.insertAll(destination.userPreferences, preferences);
      batch.insertAll(destination.expenseWallets, wallets);
      batch.insertAll(destination.expenseCategories, categories);
      batch.insertAll(destination.expenseTransactions, transactions);
      batch.insertAll(destination.expenseBudgets, budgets);
      batch.insertAll(destination.expenseRecurringRules, recurring);
      batch.insertAll(destination.expenseAttachments, attachments);
      batch.insertAll(destination.auditLogs, audit);
    });

    for (final wallet in wallets) {
      await _write(workspace, 'expense_wallets', wallet.id, {
        'name': wallet.name,
        'wallet_type': wallet.walletType,
        'opening_balance_minor': wallet.startingBalanceInCents,
        'icon_name': wallet.iconName,
        'color_hex': wallet.colorHex,
      });
    }
    final writtenCategories = <String>{};
    final remaining = [...categories];
    while (remaining.isNotEmpty) {
      final ready = remaining
          .where(
            (row) =>
                row.parentCategoryId == null ||
                writtenCategories.contains(row.parentCategoryId),
          )
          .toList();
      if (ready.isEmpty) throw StateError('Invalid guest category hierarchy.');
      for (final category in ready) {
        await _write(workspace, 'expense_categories', category.id, {
          'name': category.name,
          'category_type': category.categoryType,
          'parent_category_id': category.parentCategoryId,
          'icon_name': category.iconName,
          'color_hex': category.colorHex,
          if (category.isSystem) 'system_key': category.id,
        });
        writtenCategories.add(category.id);
      }
      remaining.removeWhere((row) => writtenCategories.contains(row.id));
    }
    for (final row in transactions.where((row) => !row.isDeleted)) {
      final receipt = await _stageReceipt(
        workspace,
        row.id,
        row.receiptPhotoUrl,
      );
      await _write(workspace, 'expense_transactions', row.id, {
        'transaction_type': row.transactionType,
        'wallet_id': row.walletId,
        'to_wallet_id': row.toWalletId,
        'category_id': row.categoryId,
        'amount_minor': row.amountInCents,
        'occurred_at': encodeTime(row.transactionDate),
        'note': row.note,
        'reference_number': row.referenceNumber,
        'receipt_object_key': ?receipt,
        'payee_or_payer': ?row.payeeOrPayer,
        if (!row.isCleared) 'is_cleared': false,
      });
    }
    for (final budget in budgets.where((row) => !row.isDeleted)) {
      await _write(workspace, 'expense_budgets', budget.id, {
        'category_id': budget.categoryId,
        'period_type': budget.periodType,
        'amount_minor': budget.amountInCents,
        'start_on': guestCalendarDate(budget.startDate),
        'rollover_enabled': budget.rolloverEnabled,
        'is_active': budget.isActive,
        if (budget.endDate != null)
          'end_on': guestCalendarDate(budget.endDate!),
        if (budget.alertThresholdPercent != 80)
          'alert_threshold_percent': budget.alertThresholdPercent,
      });
    }
    for (final rule in recurring.where((row) => !row.isDeleted)) {
      final template = RecurringTemplate.fromJson(rule.templateJson);
      final receipt = await _stageReceipt(
        workspace,
        rule.id,
        template.receiptPhotoUrl,
      );
      await _write(workspace, 'expense_recurring_rules', rule.id, {
        ...recurringFields(rule),
        'receipt_object_key': ?receipt,
      });
    }
    // Historical transactions can reference archived wallets and categories.
    // Apply their visibility only after all dependent records are uploaded.
    for (final wallet in wallets.where(
      (row) => row.isArchived || row.isDeleted,
    )) {
      await _write(workspace, 'expense_wallets', wallet.id, {
        if (wallet.isArchived) 'archived_at': encodeTime(wallet.updatedAt),
        if (wallet.isDeleted) 'deleted_at': true,
      }, revision: 1);
    }
    for (final category in categories.where(
      (row) => row.archivedAt != null || row.isDeleted,
    )) {
      await _write(workspace, 'expense_categories', category.id, {
        if (category.archivedAt != null)
          'archived_at': encodeTime(category.archivedAt!),
        if (category.isDeleted) 'deleted_at': true,
      }, revision: 1);
    }
    if (!profile.isActive) {
      await _enqueue(workspace, 'archive', 'workspace_state', {
        'state': 'archived',
        'expected_revision': 1,
      });
    }
  }

  Future<String?> _stageReceipt(
    String workspace,
    String recordId,
    String? sourcePath,
  ) async {
    if (sourcePath == null || sourcePath.isEmpty) return null;
    final receiptId = const Uuid().v5(
      Namespace.url.value,
      'paypr:guest:$workspace:receipt:$recordId',
    );
    final key = 'workspaces/$workspace/$receiptId';
    await destination
        .into(destination.userPreferences)
        .insert(
          UserPreferencesCompanion.insert(
            key: guestReceiptPreferenceKey(key),
            profileId: Value(workspace),
            value: sourcePath,
          ),
        );
    return key;
  }

  Future<void> _write(
    String workspace,
    String table,
    String id,
    SyncJson fields, {
    int revision = 0,
  }) => _enqueue(workspace, '$table:$id:$revision', 'write_entity', {
    'table': table,
    'id': id,
    'expected_revision': revision,
    'fields': fields,
  });

  Future<void> _enqueue(
    String workspace,
    String intent,
    String kind,
    SyncJson data,
  ) => sync.enqueue(
    workspace: workspace,
    operationId: const Uuid().v5(
      Namespace.url.value,
      'paypr:guest:${source.userId}:$workspace:$intent',
    ),
    kind: kind,
    data: data,
    applyLocal: () async {},
  );
}

typedef _GuestWorkspace = ({
  ProfileTableData profile,
  List<CompanyTableData> companies,
  SharedMembershipTableData? membership,
  List<UserPreferenceTableData> preferences,
  List<ExpenseWalletTableData> wallets,
  List<ExpenseCategoryTableData> categories,
  List<ExpenseTransactionTableData> transactions,
  List<ExpenseBudgetTableData> budgets,
  List<ExpenseRecurringRuleTableData> recurring,
  List<ExpenseAttachmentTableData> attachments,
  List<AuditLogTableData> audit,
});

String guestCalendarDate(DateTime date) =>
    date.toLocal().toIso8601String().split('T').first;

String guestReceiptPreferenceKey(String objectKey) =>
    'guest_receipt_$objectKey';

Future<String?> guestReceiptSourceFor(
  AppDatabase db,
  String workspace,
  String objectKey,
) async {
  final source =
      await (db.select(db.userPreferences)..where(
            (row) =>
                row.key.equals(guestReceiptPreferenceKey(objectKey)) &
                row.profileId.equals(workspace),
          ))
          .getSingleOrNull();
  return source?.value;
}

Map<String, dynamic> recurringFields(ExpenseRecurringRuleTableData rule) {
  final template = RecurringTemplate.fromJson(rule.templateJson);
  final next = guestCalendarDate(rule.nextRunDate);
  final end = rule.endDate == null ? null : guestCalendarDate(rule.endDate!);
  return {
    'transaction_type': template.type.name,
    'wallet_id': template.walletAccountId,
    'to_wallet_id': template.toWalletAccountId,
    'category_id': template.categoryAccountId,
    'amount_minor': template.amountInCents,
    'note': template.narration,
    'interval_unit': switch (rule.intervalType) {
      'daily' => 'day',
      'weekly' => 'week',
      'monthly' => 'month',
      'yearly' => 'year',
      _ => throw StateError('Invalid guest recurrence interval.'),
    },
    'interval_count': rule.intervalCount,
    'anchor_on': end != null && end.compareTo(next) < 0 ? end : next,
    'next_occurrence_on': next,
    'ends_on': end,
    'is_active': rule.isActive,
    'next_run_at': encodeTime(rule.nextRunDate),
    'reference_number': ?template.referenceNumber,
  };
}
