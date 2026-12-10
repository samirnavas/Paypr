import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/local/database.dart';
import '../../data/local/workspace_erasure.dart';
import '../services/expense_receipt_store.dart';
import '../../data/models/expense/expense_wallet_model.dart';
import 'sync_engine.dart';
import 'drift_ledger_projection.dart';
import 'workspace_sync_engine.dart';

/// Projects normalized workspace details and financial records into Drift.
final class DriftWorkspaceReplica implements SequencedWorkspaceReplica {
  final AppDatabase db;

  DriftWorkspaceReplica(this.db);

  static final _decoders = {
    for (final table in SyncEngine.syncTables) table.name: table.fromRemote,
  };

  @override
  Future<void> applyBatch(String workspaceId, List<WorkspaceChange> changes) =>
      applyAt(workspaceId, changes, BigInt.zero);

  static const _ledgerRecoveryKey = 'ledger_replica_version';
  static const _ledgerRecoveryVersion = '1';

  @override
  Future<bool> needsLedgerRecovery(String workspace) async {
    final profile =
        await (db.select(db.profiles)..where(
              (row) => row.id.equals(workspace) & row.ownerId.equals(db.userId),
            ))
            .getSingleOrNull();
    if (profile?.profileType != 'ledger') return false;
    final version =
        await (db.select(db.userPreferences)..where(
              (row) =>
                  row.profileId.equals(workspace) &
                  row.key.equals(_ledgerRecoveryKey),
            ))
            .getSingleOrNull();
    return version?.value != _ledgerRecoveryVersion;
  }

  @override
  Future<void> applyAt(
    String workspaceId,
    List<WorkspaceChange> changes,
    BigInt sequence, {
    bool snapshot = false,
    bool ledgerRecovery = false,
    bool reconcile = false,
  }) => db.transaction(() async {
    if (await isWorkspaceErased(db, workspaceId)) return;
    for (final change in changes.where(
      (change) => change.table == 'workspaces',
    )) {
      await _apply(workspaceId, change);
    }
    final profile =
        await (db.select(db.profiles)..where(
              (row) =>
                  row.id.equals(workspaceId) & row.ownerId.equals(db.userId),
            ))
            .getSingleOrNull();
    if (profile?.profileType == 'ledger') {
      if (changes.any(
        (change) =>
            !const {
              'workspaces',
              'workspace_memberships',
              'ledger_profiles',
            }.contains(change.table) &&
            !ledgerFinancialTables.contains(change.table),
      )) {
        throw const FormatException('Unsupported row in Ledger workspace');
      }
      for (final change in changes.where(
        (change) =>
            change.table == 'ledger_profiles' ||
            change.table == 'workspace_memberships',
      )) {
        await _apply(workspaceId, change);
      }
      final financial = changes
          .where((change) => ledgerFinancialTables.contains(change.table))
          .toList();
        if (reconcile || ledgerRecovery || snapshot || financial.isNotEmpty) {
        final company =
            await (db.select(db.companies)..where(
                  (row) =>
                      row.profileId.equals(workspaceId) |
                      row.id.equals(workspaceId),
                ))
                .getSingleOrNull();
        if (company == null ||
            company.mode != 'ledger' ||
            company.ownerId != db.userId) {
          throw StateError('Ledger company is unavailable for projection');
        }
        await DriftLedgerProjection(
          db,
          workspaceId,
          company.id,
        ).apply(financial, sequence, snapshot: snapshot);
        if (snapshot) {
          await db
              .into(db.userPreferences)
              .insertOnConflictUpdate(
                UserPreferencesCompanion.insert(
                  key: _ledgerRecoveryKey,
                  profileId: Value(workspaceId),
                  value: _ledgerRecoveryVersion,
                ),
              );
        }
      }
      return;
    }
    if (ledgerRecovery ||
        changes.any((change) => change.table.startsWith('ledger_'))) {
      throw const FormatException('Ledger row outside Ledger workspace');
    }
    for (final change in changes.where(
      (change) => change.table != 'workspaces',
    )) {
      await _apply(workspaceId, change);
    }
    if (changes.any(
      (change) =>
          change.table == 'expense_wallets' ||
          change.table == 'expense_transactions',
    )) {
      await _reconcileBalances(workspaceId);
    }
  });

  @override
  Future<void> replaceSnapshot(
    String workspaceId,
    List<WorkspaceChange> rows,
  ) async {
    await applyAt(workspaceId, rows, BigInt.zero, snapshot: true);
  }

  @override
  Future<void> clear(String workspaceId) async {
    final profile = await (db.select(
      db.profiles,
    )..where((row) => row.id.equals(workspaceId))).getSingleOrNull();
    if (profile == null) return;
    if (profile.ownerId != db.userId) {
      throw StateError('Cannot clear an unrelated workspace');
    }
    if (profile.profileType == 'ledger') {
      await (db.update(db.companies)..where(
            (row) =>
                row.profileId.equals(workspaceId) | row.id.equals(workspaceId),
          ))
          .write(
            const CompaniesCompanion(
              isActive: Value(false),
              isDeleted: Value(true),
            ),
          );
    } else {
      await (db.delete(
        db.expenseAttachments,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(
        db.expenseTransactions,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(
        db.expenseRecurringRules,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(
        db.expenseBudgets,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(
        db.expenseCategories,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(
        db.expenseWallets,
      )..where((row) => row.profileId.equals(workspaceId))).go();
      await (db.delete(db.userPreferences)..where(
            (row) =>
                row.profileId.equals(workspaceId) &
                row.key.isIn([
                  defaultExpenseWalletKey,
                  defaultExpenseWalletSyncKey,
                ]),
          ))
          .go();
    }
    await (db.update(db.profiles)..where(
          (row) => row.id.equals(workspaceId) & row.ownerId.equals(db.userId),
        ))
        .write(
          const ProfilesCompanion(
            isActive: Value(false),
            isDeleted: Value(true),
          ),
        );
  }

  @override
  Future<void> confirmOperations(
    String workspaceId,
    List<String> operationIds,
  ) async {
    final profile =
        await (db.select(db.profiles)..where(
              (row) =>
                  row.id.equals(workspaceId) & row.ownerId.equals(db.userId),
            ))
            .getSingleOrNull();
    if (profile?.profileType == 'ledger') {
      await DriftLedgerProjection.verifyReceipts(db, workspaceId, operationIds);
    }
  }

  Future<void> _apply(String workspace, WorkspaceChange change) async {
    final row = change.row;
    if (row == null) {
      throw const FormatException('Unexpected workspace hard delete');
    }
    if (change.table == 'workspaces') {
      if (row['id'] != workspace ||
          row['owner_user_id'] != db.userId ||
          !const {'expense', 'ledger'}.contains(row['workspace_type'])) {
        throw const FormatException('Invalid workspace scope');
      }
      final lifecycle = row['lifecycle_state'];
      if (lifecycle != 'active' &&
          lifecycle != 'archived' &&
          lifecycle != 'deleted') {
        throw const FormatException('Invalid workspace lifecycle');
      }
      final before = await (db.select(
        db.profiles,
      )..where((profile) => profile.id.equals(workspace))).getSingleOrNull();
      if (before != null && before.ownerId != db.userId) {
        throw StateError(
          'Workspace identity already belongs to another account',
        );
      }
      if (before != null && before.profileType != row['workspace_type']) {
        throw const FormatException('Workspace type changed');
      }
      await db
          .into(db.profiles)
          .insertOnConflictUpdate(
            ProfilesCompanion.insert(
              id: workspace,
              ownerId: Value(db.userId),
              name: row['name'] as String,
              profileType: Value(row['workspace_type'] as String),
              currencyCode: Value(row['currency_code'] as String),
              isActive: Value(lifecycle == 'active'),
              isDeleted: Value(lifecycle == 'deleted'),
              createdAt: Value(DateTime.parse(row['created_at'] as String)),
              updatedAt: Value(DateTime.parse(row['updated_at'] as String)),
              revision: Value(_integer(row['revision'])),
              syncStatus: const Value(SyncRecordStatus.synced),
            ),
          );
      if (row['workspace_type'] == 'ledger') {
        await (db.update(db.companies)..where(
              (company) =>
                  (company.profileId.equals(workspace) | company.id.equals(workspace)) &
                  company.ownerId.equals(db.userId) &
                  company.mode.equals('ledger'),
            ))
            .write(CompaniesCompanion(
              isActive: Value(lifecycle == 'active'),
              isDeleted: Value(lifecycle == 'deleted'),
            ));
      }
      return;
    }

    if (row['workspace_id'] != workspace) {
      throw const FormatException('Foreign row in workspace projection');
    }
    if (change.table == 'workspace_memberships') {
      final memberId = row['id']?.toString();
      final userId = row['user_id']?.toString();
      final role = row['role']?.toString();
      final state = row['state']?.toString();
      if (memberId != null && userId != null && role != null) {
        if (state == 'revoked' || row['deleted_at'] != null) {
          await (db.delete(db.sharedMemberships)
                ..where((t) =>
                    t.profileId.equals(workspace) & t.accountId.equals(userId)))
              .go();
        } else if (state == null || state == 'active') {
          await db.into(db.sharedMemberships).insertOnConflictUpdate(
                SharedMembershipsCompanion.insert(
                  id: memberId,
                  profileId: workspace,
                  accountId: userId,
                  role: role,
                  updatedAt: Value(DateTime.now()),
                ),
              );
        }
      }
      return;
    }
    final profile =
        await (db.select(db.profiles)..where(
              (row) => row.id.equals(workspace) & row.ownerId.equals(db.userId),
            ))
            .getSingleOrNull();
    if (profile?.profileType == 'ledger') {
      if (change.table == 'ledger_profiles') {
        await _applyLedgerDetails(profile!, row);
      } else if (change.table == 'ledger_audit_events') {
        await _applyLedgerAuditEvent(workspace, row);
      }
      return;
    }
    if (profile == null || profile.isDeleted) {
      throw StateError('Expense workspace is unavailable for projection');
    }
    if (change.table == 'expense_profiles') {
      if (row.containsKey('default_wallet_id')) {
        await applyDefaultWalletPreference(
          db,
          workspace,
          row['default_wallet_id'] as String?,
        );
      }
      return;
    }

    final fields = <String, dynamic>{
      ...row,
      'profile_id': workspace,
      'revision': _integer(row['revision']),
      'is_deleted': row['deleted_at'] != null,
    };
    final legacyTable = switch (change.table) {
      'expense_wallets' => 'exp_wallets',
      'expense_categories' => 'exp_categories',
      'expense_transactions' => 'exp_transactions',
      'expense_budgets' => 'exp_budgets',
      'expense_recurring_rules' => 'exp_recurring_rules',
      _ => throw FormatException(
        'Unexpected Expense projection table: ${change.table}',
      ),
    };
    final id = row['id'] as String;
    final pendingEdit =
        await (db.select(db.syncOutbox)..where(
              (entry) =>
                  entry.targetTable.equals(legacyTable) &
                  entry.recordId.equals(id),
            ))
            .getSingleOrNull();
    if (pendingEdit != null && legacyTable != 'exp_categories') {
      throw StateError(
        'A local Expense edit must be queued before projection.',
      );
    }
    switch (legacyTable) {
      case 'exp_wallets':
        await _requireScope(
          db.expenseWallets,
          db.expenseWallets.id,
          db.expenseWallets.profileId,
          id,
          workspace,
        );
        fields.addAll({
          'currency_code': profile.currencyCode,
          'starting_balance_in_cents': _integer(row['opening_balance_minor']),
          'current_balance_in_cents': _integer(row['opening_balance_minor']),
          'is_archived': row['archived_at'] != null,
        });
        await db
            .into(db.expenseWallets)
            .insertOnConflictUpdate(
              _decoders[legacyTable]!(fields) as ExpenseWalletsCompanion,
            );
      case 'exp_categories':
        await _requireScope(
          db.expenseCategories,
          db.expenseCategories.id,
          db.expenseCategories.profileId,
          id,
          workspace,
        );
        final local = await (db.select(db.expenseCategories)..where((entry) =>
            entry.id.equals(id) & entry.profileId.equals(workspace)))
            .getSingleOrNull();
        final pendingCategoryChange = local != null &&
            local.syncStatus == SyncRecordStatus.pending &&
            await hasUnacceptedCategoryWrite(db, workspace, id);
        if (pendingEdit != null || pendingCategoryChange) {
          // Learn the cloud revision without overwriting a pending local edit.
          await (db.update(db.expenseCategories)..where((entry) =>
                entry.id.equals(id) & entry.profileId.equals(workspace)))
              .write(ExpenseCategoriesCompanion(
                revision: Value(_integer(row['revision'])),
              ));
          return;
        }
        fields['is_system'] = row['system_key'] != null;
        final category =
            _decoders[legacyTable]!(fields) as ExpenseCategoriesCompanion;
        await db
            .into(db.expenseCategories)
            .insertOnConflictUpdate(
              category.copyWith(archivedAt: Value(_date(row['archived_at']))),
            );
      case 'exp_transactions':
        await _requireScope(
          db.expenseTransactions,
          db.expenseTransactions.id,
          db.expenseTransactions.profileId,
          id,
          workspace,
        );
        await _requireScope(
          db.expenseWallets,
          db.expenseWallets.id,
          db.expenseWallets.profileId,
          row['wallet_id'] as String,
          workspace,
        );
        if (row['to_wallet_id'] case final String toWallet) {
          await _requireScope(
            db.expenseWallets,
            db.expenseWallets.id,
            db.expenseWallets.profileId,
            toWallet,
            workspace,
          );
        }
        if (row['category_id'] case final String category) {
          await _requireScope(
            db.expenseCategories,
            db.expenseCategories.id,
            db.expenseCategories.profileId,
            category,
            workspace,
          );
        }
        fields.addAll({
          'amount_in_cents': _integer(row['amount_minor']),
          'transaction_date': row['occurred_at'],
          if (row['receipt_object_key'] case final String key)
            'receipt_photo_url': '$cloudExpenseReceiptPrefix$key',
        });
        await db
            .into(db.expenseTransactions)
            .insertOnConflictUpdate(
              _decoders[legacyTable]!(fields) as ExpenseTransactionsCompanion,
            );
      case 'exp_budgets':
        await _requireScope(
          db.expenseBudgets,
          db.expenseBudgets.id,
          db.expenseBudgets.profileId,
          id,
          workspace,
        );
        if (row['category_id'] case final String category) {
          await _requireScope(
            db.expenseCategories,
            db.expenseCategories.id,
            db.expenseCategories.profileId,
            category,
            workspace,
          );
        }
        fields.addAll({
          'amount_in_cents': _integer(row['amount_minor']),
          'start_date': row['start_on'],
          'end_date': row['end_on'],
        });
        await db
            .into(db.expenseBudgets)
            .insertOnConflictUpdate(
              _decoders[legacyTable]!(fields) as ExpenseBudgetsCompanion,
            );
      case 'exp_recurring_rules':
        await _requireScope(
          db.expenseRecurringRules,
          db.expenseRecurringRules.id,
          db.expenseRecurringRules.profileId,
          id,
          workspace,
        );
        fields.addAll({
          'template_json': jsonEncode({
            'type': row['transaction_type'],
            'amountInCents': _integer(row['amount_minor']),
            'walletAccountId': row['wallet_id'],
            'toWalletAccountId': row['to_wallet_id'],
            'categoryAccountId': row['category_id'],
            'narration': row['note'],
            'referenceNumber': row['reference_number'],
            if (row['receipt_object_key'] case final String key)
              'receiptPhotoUrl': '$cloudExpenseReceiptPrefix$key',
          }),
          'interval_type': switch (row['interval_unit']) {
            'day' => 'daily',
            'week' => 'weekly',
            'month' => 'monthly',
            'year' => 'yearly',
            _ => throw const FormatException('Invalid recurrence interval'),
          },
          'next_run_date': row['next_run_at'] ?? row['next_occurrence_on'],
          'end_date': row['ends_on'],
        });
        await db
            .into(db.expenseRecurringRules)
            .insertOnConflictUpdate(
              _decoders[legacyTable]!(fields) as ExpenseRecurringRulesCompanion,
            );
    }
  }

  Future<void> _applyLedgerDetails(
    ProfileTableData profile,
    SyncJson row,
  ) async {
    final workspace = profile.id;
    final existing =
        await (db.select(db.companies)..where(
              (entry) =>
                  entry.profileId.equals(workspace) |
                  entry.id.equals(workspace),
            ))
            .getSingleOrNull();
    if (existing?.ownerId != null && existing!.ownerId != db.userId) {
      throw StateError('Ledger company belongs to a different account');
    }

    final id = existing?.id ?? workspace;
    final revision = _integer(row['revision']);
    final pending =
        await (db.select(db.syncOutbox)..where(
              (entry) =>
                  entry.targetTable.equals('companies') &
                  entry.recordId.equals(id),
            ))
            .getSingleOrNull();
    if (existing != null && pending != null) {
      // Preserve newer local edits while learning the confirmed revision.
      await (db.update(db.companies)..where((entry) => entry.id.equals(id)))
          .write(CompaniesCompanion(revision: Value(revision)));
      return;
    }

    await db
        .into(db.companies)
        .insertOnConflictUpdate(
          CompaniesCompanion.insert(
            id: id,
            profileId: Value(workspace),
            ownerId: Value(db.userId),
            mode: const Value('ledger'),
            name: profile.name,
            legalName: row['legal_name'] as String,
            currencyCode: Value(profile.currencyCode),
            gstin: Value(row['tax_registration_no'] as String?),
            stateCode: Value(row['tax_region_code'] as String?),
            dealerType: Value(row['dealer_type'] as String? ?? 'regular'),
            address: Value(row['business_address'] as String?),
            email: Value(row['business_email'] as String?),
            phoneNumber: Value(row['business_phone'] as String?),
            signatoryName: Value(row['signatory_name'] as String?),
            bankName: Value(row['bank_name'] as String?),
            bankAccountNumber: Value(row['bank_account_no'] as String?),
            bankIfsc: Value(row['bank_routing_code'] as String?),
            upiId: Value(row['payment_address'] as String?),
            logoUrl: Value(
              ledgerAttachment(
                workspace,
                row['logo_object_key'],
                existing?.logoUrl,
              ),
            ),
            signatureUrl: Value(
              ledgerAttachment(
                workspace,
                row['signature_object_key'],
                existing?.signatureUrl,
              ),
            ),
            financialYearStartMonth: Value(
              ((row['financial_year_start_month'] as num?)?.toInt() ?? 4)
                  .clamp(1, 12),
            ),
            dateFormat: Value(row['date_format'] as String? ?? 'dd/MM/yyyy'),
            numberFormat: Value(row['number_format'] as String? ?? 'auto'),
            voucherNumberingJson: Value(
              row['voucher_numbering_json'] as String?,
            ),
            booksLockedBefore: Value(
              row['books_locked_before'] != null
                  ? DateTime.tryParse(row['books_locked_before'].toString())
                  : null,
            ),
            isActive: Value(profile.isActive),
            isDeleted: Value(profile.isDeleted),
            revision: Value(revision),
            syncStatus: const Value(SyncRecordStatus.synced),
            createdAt: Value(DateTime.parse(row['created_at'] as String)),
            updatedAt: Value(DateTime.parse(row['updated_at'] as String)),
          ),
        );
  }

  Future<void> _applyLedgerAuditEvent(String workspace, SyncJson row) async {
    final id = row['id']?.toString();
    if (id == null || id.isEmpty) return;
    final actor = row['actor_user_id']?.toString() ?? 'system';
    final entityType = row['entity_type']?.toString() ?? 'ledger';
    final entityId = row['entity_id']?.toString() ?? id;
    final action = row['action']?.toString() ?? 'update';
    final tsRaw = row['occurred_at'] ?? row['created_at'];
    final ts = tsRaw != null ? DateTime.tryParse(tsRaw.toString()) ?? DateTime.now() : DateTime.now();

    await db.into(db.auditLogs).insertOnConflictUpdate(
          AuditLogsCompanion.insert(
            id: 'cloud_$id',
            companyId: workspace,
            userId: actor,
            entityType: entityType,
            entityId: entityId,
            action: action,
            timestamp: ts,
            oldStateJson: Value(row['before_state'] != null ? jsonEncode(row['before_state']) : null),
            newStateJson: Value(row['after_state'] != null ? jsonEncode(row['after_state']) : null),
            diffJson: Value(row['metadata'] != null ? jsonEncode(row['metadata']) : null),
            checksum: row['checksum']?.toString() ?? 'CLOUD_$id',
            previousChecksum: Value(row['previous_checksum']?.toString()),
            syncStatus: const Value(SyncRecordStatus.synced),
          ),
        );
  }

  Future<void> _requireScope<T extends Table, D>(
    TableInfo<T, D> table,
    GeneratedColumn<String> idColumn,
    GeneratedColumn<String> scopeColumn,
    String id,
    String workspace,
  ) async {
    final query = db.selectOnly(table)
      ..addColumns([scopeColumn])
      ..where(idColumn.equals(id));
    final existing = await query.getSingleOrNull();
    if (existing != null && existing.read(scopeColumn) != workspace) {
      throw StateError('Expense record belongs to another workspace');
    }
  }

  Future<void> _reconcileBalances(String workspace) async {
    await db.customUpdate(
      '''
      UPDATE expense_wallets
      SET current_balance_in_cents = starting_balance_in_cents
        + (CASE WHEN wallet_type IN (?, ?) THEN -1 ELSE 1 END) * COALESCE((
          SELECT SUM(
            CASE WHEN t.to_wallet_id = expense_wallets.id THEN t.amount_in_cents ELSE 0 END
            + CASE WHEN t.wallet_id = expense_wallets.id
              THEN CASE WHEN t.transaction_type = 'income' THEN t.amount_in_cents ELSE -t.amount_in_cents END
              ELSE 0 END
          )
          FROM expense_transactions t
          WHERE t.profile_id = expense_wallets.profile_id AND NOT t.is_deleted
            AND (t.wallet_id = expense_wallets.id OR t.to_wallet_id = expense_wallets.id)
        ), 0)
      WHERE profile_id = ?
      ''',
      variables: [
        Variable(ExpenseWalletType.creditCard.toDbValue()),
        Variable(ExpenseWalletType.liabilityCard.toDbValue()),
        Variable(workspace),
      ],
      updates: {db.expenseWallets},
    );
  }

  static int _integer(Object? value) => switch (value) {
    int value => value,
    String value => int.parse(value),
    _ => throw const FormatException('Expected an integer'),
  };

  static DateTime? _date(Object? value) =>
      value == null ? null : DateTime.parse(value as String);
}
