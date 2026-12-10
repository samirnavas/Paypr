import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../core/network/sync_codec.dart';
import '../../data/models/company_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/user_profile_model.dart';
import '../models/audit_log_model.dart';
import '../security/access_control_service.dart';
import 'database.dart';
import 'drift_ledger_base.dart';

/// Mixin handling Companies and User Profile operations for DriftLedgerRepository.
mixin DriftCompaniesProfileMixin on DriftLedgerRepositoryBase {
  Future<void> seedAccountsFor(
    Company company, {
    Map<String, int>? initialWalletBalancesInCents,
  }) =>
      postingEngine.seedAccountsFor(
        company,
        initialWalletBalancesInCents: initialWalletBalancesInCents,
      );

  Future<void> _importCompaniesFromJsonIfEmpty() async {
    final profileRows = await (db.select(db.userProfiles)..where((t) => t.isDeleted.equals(false))).get();
    for (final profileRow in profileRows) {
      final jsonStr = profileRow.companiesJson;
      if (jsonStr != null && jsonStr.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(jsonStr);
          if (decoded is List) {
            for (final item in decoded) {
              if (item is Map<String, dynamic>) {
                final comp = Company.fromMap(item);
                await _insertCompanyDirectly(comp);
              }
            }
          }
        } catch (e) {
          debugPrint('Failed to decode companiesJson for profile ${profileRow.id}: $e');
        }
      }
    }
  }

  Future<void> _insertCompanyDirectly(Company comp) async {
    await db.transaction(() async {
      final isValidUuid = currentUserId.isNotEmpty &&
          RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
              .hasMatch(currentUserId);
      final effectiveOwnerId = comp.ownerId ?? (isValidUuid ? currentUserId : null);

      await db.into(db.companies).insertOnConflictUpdate(
            CompaniesCompanion.insert(
              id: comp.id,
              name: comp.name,
              legalName: comp.legalName,
              gstin: Value(comp.gstin),
              stateCode: Value(comp.stateCode),
              dealerType: Value(comp.dealerType),
              currencyCode: Value(comp.currencyCode),
              address: Value(comp.address),
              email: Value(comp.email),
              phoneNumber: Value(comp.phoneNumber),
              logoUrl: Value(comp.logoUrl),
              signatureUrl: Value(comp.signatureUrl),
              signatoryName: Value(comp.signatoryName),
              bankName: Value(comp.bankName),
              bankAccountNumber: Value(comp.bankAccountNumber),
              bankIfsc: Value(comp.bankIfsc),
              upiId: Value(comp.upiId),
              isCloudSyncEnabled: Value(comp.isCloudSyncEnabled),
              isDropboxSyncEnabled: Value(comp.isDropboxSyncEnabled),
              isActive: Value(comp.isActive),
              mode: Value(comp.mode.canonicalValue),
              ownerId: Value(effectiveOwnerId),
              financialYearStartMonth: Value(comp.financialYearStartMonth),
              dateFormat: Value(comp.dateFormat),
              numberFormat: Value(comp.numberFormat),
              voucherNumberingJson: Value(comp.voucherNumberingJson),
              booksLockedBefore: Value(comp.booksLockedBefore),
              createdBy: Value(comp.createdBy ?? effectiveOwnerId),
              modifiedBy: Value(comp.modifiedBy ?? effectiveOwnerId),
              isDeleted: const Value(false),
              createdAt: Value(comp.createdAt),
              updatedAt: Value(comp.updatedAt),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );
      await postingEngine.seedAccountsFor(comp);
    });
  }

  @override
  Future<List<Company>> getCompanies() async {
    final isAuth = currentUserId.isNotEmpty &&
        currentUserId != 'usr_default' &&
        RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
            .hasMatch(currentUserId);

    final query = db.select(db.companies)..where((t) => t.isDeleted.equals(false));

    if (isAuth) {
      // Exclude unauthenticated guest company
      query.where((t) => t.id.equals('cmp_default').not());

      // Find all profile/company IDs the authenticated user has explicit membership in
      final memberRows = await (db.selectOnly(db.sharedMemberships)
            ..addColumns([db.sharedMemberships.profileId])
            ..where(db.sharedMemberships.accountId.equals(currentUserId)))
          .map((row) => row.read(db.sharedMemberships.profileId)!)
          .get();

      if (memberRows.isNotEmpty) {
        query.where((t) =>
            t.ownerId.equals(currentUserId) |
            t.id.isIn(memberRows) |
            (t.profileId.isNotNull() & t.profileId.isIn(memberRows)));
      } else {
        query.where((t) => t.ownerId.equals(currentUserId));
      }
    }

    var rows = await query.get();

    // One-time compatibility: if the table has no companies but companiesJson has data, import it.
    if (rows.isEmpty && !isAuth) {
      await _importCompaniesFromJsonIfEmpty();
      rows = await (db.select(db.companies)..where((t) => t.isDeleted.equals(false))).get();
    }

    return rows.map((r) => Company(
      id: r.id,
      name: r.name,
      legalName: r.legalName,
      gstin: r.gstin,
      stateCode: r.stateCode,
      dealerType: r.dealerType,
      currencyCode: r.currencyCode,
      address: r.address,
      email: r.email,
      phoneNumber: r.phoneNumber,
      logoUrl: r.logoUrl,
      signatureUrl: r.signatureUrl,
      signatoryName: r.signatoryName,
      bankName: r.bankName,
      bankAccountNumber: r.bankAccountNumber,
      bankIfsc: r.bankIfsc,
      upiId: r.upiId,
      isCloudSyncEnabled: r.isCloudSyncEnabled,
      isDropboxSyncEnabled: r.isDropboxSyncEnabled,
      isActive: r.isActive,
      mode: CompanyMode.fromName(r.mode),
      enabledModules: r.enabledModulesJson != null
          ? AppModule.parseSet(r.enabledModulesJson)
          : AppModule.allModules,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      ownerId: r.ownerId,
      financialYearStartMonth: r.financialYearStartMonth,
      dateFormat: r.dateFormat,
      numberFormat: r.numberFormat,
      voucherNumberingJson: r.voucherNumberingJson,
      booksLockedBefore: r.booksLockedBefore,
      createdBy: r.createdBy,
      modifiedBy: r.modifiedBy,
    )).toList();
  }

  Future<Company> createCompany(
    Company company, {
    Map<String, int>? initialWalletBalancesInCents,
  }) async {
    AccessControlService.verifyPermission(currentRole, UserAction.createCompany);

    await db.transaction(() async {
      final isValidUuid = currentUserId.isNotEmpty &&
          RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
              .hasMatch(currentUserId);
      String? sbUserId;
      try {
        sbUserId = Supabase.instance.client.auth.currentUser?.id;
      } catch (_) {}
      final isSbUuid = sbUserId != null &&
          RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
              .hasMatch(sbUserId);
      final effectiveOwnerId =
          company.ownerId ?? (isValidUuid ? currentUserId : (isSbUuid ? sbUserId : null));

      await db.into(db.profiles).insertOnConflictUpdate(
            ProfilesCompanion.insert(
              id: company.id,
              ownerId: Value(effectiveOwnerId),
              name: company.name,
              profileType: Value(company.mode == CompanyMode.ledger ? 'ledger' : 'expense'),
              currencyCode: Value(company.currencyCode),
              isActive: Value(company.isActive),
              createdAt: Value(company.createdAt),
              updatedAt: Value(company.updatedAt),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      await recordOutboxEntry(
        targetTable: 'profiles',
        recordId: company.id,
        mutationType: 'UPSERT',
        payload: {
          'id': company.id,
          'owner_id': effectiveOwnerId,
          'name': company.name,
          'profile_type': company.mode == CompanyMode.ledger ? 'ledger' : 'expense',
          'currency_code': company.currencyCode,
          'is_active': company.isActive,
          'created_at': company.createdAt.toIso8601String(),
          'updated_at': company.updatedAt.toIso8601String(),
          'is_deleted': false,
        },
        companyId: company.id,
      );

      await db.into(db.companies).insertOnConflictUpdate(
            CompaniesCompanion.insert(
              id: company.id,
              profileId: Value(company.id),
              name: company.name,
              legalName: company.legalName,
              gstin: Value(company.gstin),
              stateCode: Value(company.stateCode),
              dealerType: Value(company.dealerType),
              currencyCode: Value(company.currencyCode),
              address: Value(company.address),
              email: Value(company.email),
              phoneNumber: Value(company.phoneNumber),
              logoUrl: Value(company.logoUrl),
              signatureUrl: Value(company.signatureUrl),
              signatoryName: Value(company.signatoryName),
              bankName: Value(company.bankName),
              bankAccountNumber: Value(company.bankAccountNumber),
              bankIfsc: Value(company.bankIfsc),
              upiId: Value(company.upiId),
              isCloudSyncEnabled: Value(company.isCloudSyncEnabled),
              isDropboxSyncEnabled: Value(company.isDropboxSyncEnabled),
              isActive: Value(company.isActive),
              mode: Value(company.mode.canonicalValue),
              enabledModulesJson: Value(jsonEncode(company.enabledModules.map((m) => m.name).toList())),
              ownerId: Value(effectiveOwnerId),
              financialYearStartMonth: Value(company.financialYearStartMonth),
              dateFormat: Value(company.dateFormat),
              numberFormat: Value(company.numberFormat),
              voucherNumberingJson: Value(company.voucherNumberingJson),
              booksLockedBefore: Value(company.booksLockedBefore),
              createdBy: Value(company.createdBy ?? effectiveOwnerId ?? currentUserId),
              modifiedBy: Value(company.modifiedBy ?? effectiveOwnerId ?? currentUserId),
              isDeleted: const Value(false),
              createdAt: Value(company.createdAt),
              updatedAt: Value(company.updatedAt),
              syncStatus: const Value(SyncRecordStatus.pending),
            ),
          );

      // Seed chart of accounts inside the same transaction as the company insert
      await postingEngine.seedAccountsFor(
        company,
        initialWalletBalancesInCents: initialWalletBalancesInCents,
      );

      await recordOutboxEntry(
        targetTable: 'companies',
        recordId: company.id,
        mutationType: 'UPSERT',
        payload: {
          ...company.toMap(),
          'profile_id': company.id,
          'is_cloud_sync_enabled': company.isCloudSyncEnabled,
          'is_dropbox_sync_enabled': company.isDropboxSyncEnabled,
          'is_active': company.isActive,
          'companyId': company.id,
          'ownerId': effectiveOwnerId,
          'owner_id': effectiveOwnerId,
        },
        companyId: company.id,
      );

      final effectiveMemberId =
          isValidUuid ? currentUserId : (isSbUuid ? sbUserId : null);
      if (effectiveMemberId != null && effectiveMemberId.isNotEmpty) {
        final membershipId = const Uuid().v4();
        await db.into(db.sharedMemberships).insertOnConflictUpdate(
              SharedMembershipsCompanion.insert(
                id: membershipId,
                profileId: company.id,
                accountId: effectiveMemberId,
                role: 'owner',
                joinedAt: Value(company.createdAt),
                updatedAt: Value(company.updatedAt),
              ),
            );
        await recordOutboxEntry(
          targetTable: 'shared_memberships',
          recordId: membershipId,
          mutationType: 'UPSERT',
          payload: {
            'id': membershipId,
            'profile_id': company.id,
            'account_id': effectiveMemberId,
            'role': 'owner',
            'joined_at': encodeTime(company.createdAt),
            'updated_at': encodeTime(company.updatedAt),
          },
          companyId: company.id,
        );
      }

      await recordAuditLog(
        entityType: 'company',
        entityId: company.id,
        action: AuditAction.insert,
        newState: company.toMap(),
        companyId: company.id,
      );
    });

    updateStreamController.add(null);
    triggerBackgroundSync();
    return company;
  }

  Future<Company> updateCompany(Company company) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(currentRole, UserAction.editCompanySettings);

    final existing = await (db.select(db.companies)..where((t) => t.id.equals(company.id))).getSingleOrNull();
    if (existing == null) {
      await createCompany(company);
      return company;
    }

    // Strict boundary enforcement: Workspace types are immutable after creation.
    if (existing.mode != company.mode.canonicalValue) {
      throw UnsupportedError(
        'Workspace type is immutable and cannot be changed after creation.',
      );
    }

    final oldMap = {
      'id': existing.id,
      'name': existing.name,
      'legalName': existing.legalName,
      'gstin': existing.gstin,
    };

    final updated = company.copyWith(updatedAt: DateTime.now());

    await db.transaction(() async {
      final current = await (db.select(
        db.companies,
      )..where((row) => row.id.equals(updated.id))).getSingle();
      if (current.currencyCode != updated.currencyCode) {
        final profileId = current.profileId ?? current.id;
        final profile = await (db.select(
          db.profiles,
        )..where((row) => row.id.equals(profileId))).getSingleOrNull();
        if (current.isCloudSyncEnabled ||
            current.remoteUpdatedAt != null ||
            profile?.remoteUpdatedAt != null ||
            current.revision > 0 ||
            (profile?.revision ?? 0) > 0) {
          throw StateError('Base currency is locked for synced workspaces.');
        }

        final records = await db
            .customSelect(
              """
          SELECT 1 FROM (
            SELECT company_id FROM vouchers
            UNION ALL SELECT company_id FROM journals
            UNION ALL SELECT company_id FROM ledger_entries
            UNION ALL SELECT company_id FROM stock_ledger
            UNION ALL SELECT company_id FROM inventory_items
            UNION ALL SELECT company_id FROM parties WHERE net_balance_in_cents != 0
            UNION ALL SELECT company_id FROM accounts WHERE kind = 'wallet' OR current_balance_in_cents != 0
            UNION ALL SELECT company_id FROM budgets
            UNION ALL SELECT company_id FROM recurring_rules
          ) WHERE company_id = ?
          UNION ALL
          SELECT 1 FROM (
            SELECT profile_id FROM expense_wallets
            UNION ALL SELECT profile_id FROM expense_transactions
            UNION ALL SELECT profile_id FROM expense_budgets
            UNION ALL SELECT profile_id FROM expense_recurring_rules
          ) WHERE profile_id = ?
          LIMIT 1
          """,
              variables: [
                Variable<String>(current.id),
                Variable<String>(profileId),
              ],
            )
            .getSingleOrNull();
        if (records != null) {
          throw StateError(
            'Base currency is locked once a workspace has financial records.',
          );
        }
      }
      await (db.update(db.companies)..where((t) => t.id.equals(updated.id))).write(
        CompaniesCompanion(
          name: Value(updated.name),
          legalName: Value(updated.legalName),
          gstin: Value(updated.gstin),
          stateCode: Value(updated.stateCode),
          dealerType: Value(updated.dealerType),
          currencyCode: Value(updated.currencyCode),
          address: Value(updated.address),
          email: Value(updated.email),
          phoneNumber: Value(updated.phoneNumber),
          logoUrl: Value(updated.logoUrl),
          signatureUrl: Value(updated.signatureUrl),
          signatoryName: Value(updated.signatoryName),
          bankName: Value(updated.bankName),
          bankAccountNumber: Value(updated.bankAccountNumber),
          bankIfsc: Value(updated.bankIfsc),
          upiId: Value(updated.upiId),
          isCloudSyncEnabled: Value(updated.isCloudSyncEnabled),
          isDropboxSyncEnabled: Value(updated.isDropboxSyncEnabled),
          isActive: Value(updated.isActive),
          mode: Value(existing.mode),
          enabledModulesJson: Value(jsonEncode(updated.enabledModules.map((m) => m.name).toList())),
          financialYearStartMonth: Value(updated.financialYearStartMonth),
          dateFormat: Value(updated.dateFormat),
          numberFormat: Value(updated.numberFormat),
          voucherNumberingJson: Value(updated.voucherNumberingJson),
          booksLockedBefore: Value(updated.booksLockedBefore),
          modifiedBy: Value(updated.modifiedBy ?? currentUserId),
          updatedAt: Value(updated.updatedAt),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );

      // Keep canonical profile headers in step with company metadata.
      final profileId = existing.profileId ?? updated.id;
      final profile = await (db.select(db.profiles)..where((t) => t.id.equals(profileId))).getSingleOrNull();
      if (profile != null) {
        final pending = await (db.select(db.syncOutbox)..where((row) =>
          row.targetTable.equals('profiles') & row.recordId.equals(profileId)))
          .getSingleOrNull();
        final pendingPayload = pending == null
            ? null
            : jsonDecode(pending.payload) as Map<String, dynamic>;
        final previousCurrency =
            pendingPayload?['previous_currency_code'] ?? profile.currencyCode;
        await (db.update(db.profiles)..where((t) => t.id.equals(profileId))).write(
          ProfilesCompanion(name: Value(updated.name), currencyCode: Value(updated.currencyCode),
            updatedAt: Value(updated.updatedAt), syncStatus: const Value(SyncRecordStatus.pending)),
        );
        await recordOutboxEntry(
          targetTable: 'profiles', recordId: profileId, mutationType: 'UPSERT',
          companyId: updated.id,
          payload: {
            'id': profileId, 'name': updated.name,
            'profile_type': profile.profileType, 'currency_code': updated.currencyCode,
            if (profile.profileType == 'expense' && previousCurrency != updated.currencyCode)
              'previous_currency_code': previousCurrency,
            'owner_id': profile.ownerId, 'is_active': profile.isActive,
            'is_deleted': profile.isDeleted, 'created_at': encodeTime(profile.createdAt),
            'updated_at': encodeTime(updated.updatedAt),
          },
        );
      }

      await recordOutboxEntry(
        targetTable: 'companies',
        recordId: updated.id,
        mutationType: 'UPSERT',
        payload: {
          ...updated.toMap(),
          'is_cloud_sync_enabled': updated.isCloudSyncEnabled,
          'is_dropbox_sync_enabled': updated.isDropboxSyncEnabled,
          'is_active': updated.isActive,
          'companyId': updated.id,
          'ownerId': updated.ownerId,
          'owner_id': updated.ownerId,
        },
        companyId: updated.id,
      );

      await recordAuditLog(
        entityType: 'company',
        entityId: updated.id,
        action: AuditAction.update,
        oldState: oldMap,
        newState: updated.toMap()
          ..remove('bankAccountNumber')
          ..remove('bank_account_number')
          ..remove('upiId')
          ..remove('upi_id'),
        companyId: updated.id,
      );
    });

    updateStreamController.add(null);
    triggerBackgroundSync();
    return updated;
  }

  Future<void> deleteCompany(String id) async {
    await ensureInitialized();
    AccessControlService.verifyPermission(currentRole, UserAction.editCompanySettings);

    final now = DateTime.now();

    await db.transaction(() async {
      final company = await (db.select(db.companies)
            ..where((t) => t.profileId.equals(id)))
          .getSingleOrNull() ??
          await (db.select(db.companies)..where((t) => t.id.equals(id)))
              .getSingleOrNull();
      final profileId = company?.profileId ?? id;
      final profile = await (db.select(db.profiles)
            ..where((t) => t.id.equals(profileId) & t.isDeleted.equals(false)))
          .getSingleOrNull();
      if (profile != null) {
        await (db.update(db.profiles)..where((t) => t.id.equals(profileId)))
            .write(ProfilesCompanion(
          isDeleted: const Value(true),
          isActive: const Value(false),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ));
        await recordOutboxEntry(
          targetTable: 'profiles',
          recordId: profileId,
          mutationType: 'UPSERT',
          companyId: profileId,
          payload: {
            'id': profileId,
            'name': profile.name,
            'profile_type': profile.profileType,
            'currency_code': profile.currencyCode,
            'owner_id': profile.ownerId,
            'settings_json': profile.settingsJson,
            'is_active': false,
            'is_deleted': true,
            'revision': profile.revision,
            'created_at': encodeTime(profile.createdAt),
            'updated_at': encodeTime(now),
          },
        );
      }

      if (company == null) return;
      final companyId = company.id;
      // 1. Soft-delete company
      await (db.update(db.companies)..where((t) => t.id.equals(companyId))).write(
        CompaniesCompanion(
          isDeleted: const Value(true),
          isActive: const Value(false),
          updatedAt: Value(now),
          syncStatus: const Value(SyncRecordStatus.pending),
        ),
      );
      await recordOutboxEntry(
        targetTable: 'companies',
        recordId: companyId,
        mutationType: 'DELETE',
        payload: {
          'id': companyId,
          'profileId': profileId,
          'ownerId': company.ownerId ?? profile?.ownerId,
          'name': company.name,
          'legalName': company.legalName,
          'mode': company.mode,
          'isActive': false,
          'isDeleted': true,
          'revision': company.revision,
          'createdAt': encodeTime(company.createdAt),
          'updatedAt': encodeTime(now),
        },
        companyId: companyId,
      );

      // 2. Soft-delete all child rows
      final partiesRows = await (db.select(db.parties)..where((t) => t.companyId.equals(companyId))).get();
      for (final p in partiesRows) {
        await (db.update(db.parties)..where((t) => t.id.equals(p.id))).write(
          PartiesCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'parties', recordId: p.id, mutationType: 'DELETE', payload: {'id': p.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final entriesRows = await (db.select(db.ledgerEntries)..where((t) => t.companyId.equals(companyId))).get();
      for (final e in entriesRows) {
        await (db.update(db.ledgerEntries)..where((t) => t.id.equals(e.id))).write(
          LedgerEntriesCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'ledger_entries', recordId: e.id, mutationType: 'DELETE', payload: {'id': e.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final voucherRows = await (db.select(db.vouchers)..where((t) => t.companyId.equals(companyId))).get();
      for (final v in voucherRows) {
        await (db.update(db.vouchers)..where((t) => t.id.equals(v.id))).write(
          VouchersCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'vouchers', recordId: v.id, mutationType: 'DELETE', payload: {'id': v.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final accountRows = await (db.select(db.accounts)..where((t) => t.companyId.equals(companyId))).get();
      for (final a in accountRows) {
        await (db.update(db.accounts)..where((t) => t.id.equals(a.id))).write(
          AccountsCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'accounts', recordId: a.id, mutationType: 'DELETE', payload: {'id': a.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final journalRows = await (db.select(db.journals)..where((t) => t.companyId.equals(companyId))).get();
      for (final j in journalRows) {
        await (db.update(db.journals)..where((t) => t.id.equals(j.id))).write(
          JournalsCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'journals', recordId: j.id, mutationType: 'DELETE', payload: {'id': j.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final lineRows = await (db.select(db.journalLines)..where((t) => t.companyId.equals(companyId))).get();
      for (final l in lineRows) {
        await (db.update(db.journalLines)..where((t) => t.id.equals(l.id))).write(
          JournalLinesCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'journal_lines', recordId: l.id, mutationType: 'DELETE', payload: {'id': l.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final budgetRows = await (db.select(db.budgets)..where((t) => t.companyId.equals(companyId))).get();
      for (final b in budgetRows) {
        await (db.update(db.budgets)..where((t) => t.id.equals(b.id))).write(
          BudgetsCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'budgets', recordId: b.id, mutationType: 'DELETE', payload: {'id': b.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }

      final ruleRows = await (db.select(db.recurringRules)..where((t) => t.companyId.equals(companyId))).get();
      for (final r in ruleRows) {
        await (db.update(db.recurringRules)..where((t) => t.id.equals(r.id))).write(
          RecurringRulesCompanion(isDeleted: const Value(true), syncStatus: const Value(SyncRecordStatus.pending), updatedAt: Value(now)),
        );
        await recordOutboxEntry(targetTable: 'recurring_rules', recordId: r.id, mutationType: 'DELETE', payload: {'id': r.id, 'companyId': companyId, 'isDeleted': true}, companyId: companyId);
      }
    });

    updateStreamController.add(null);
    triggerBackgroundSync();
  }

  // --- User Profile Management ---

  Future<UserProfile?> getUserProfile([String? userId]) async {
    await ensureInitialized();
    final targetId = userId ?? currentUserId;

    final profileRow = await (db.select(db.userProfiles)
          ..where((t) => t.id.equals(targetId) & t.isDeleted.equals(false)))
        .getSingleOrNull();

    final companies = await getCompanies();

    if (profileRow == null) {
      if (companies.isNotEmpty) {
        return UserProfile(
          id: targetId,
          name: 'User',
          phoneNumber: companies.first.phoneNumber ?? '',
          email: companies.first.email ?? '',
          companies: companies,
          activeCompanyId: companies.first.id,
        );
      }
      return null;
    }

    Role userRole = Role.admin;
    try {
      userRole = Role.values.byName(profileRow.role);
    } catch (e) {
      debugPrint('Unknown user role "${profileRow.role}", defaulting to admin: $e');
    }

    return UserProfile(
      id: profileRow.id,
      name: profileRow.name,
      phoneNumber: profileRow.phoneNumber,
      email: profileRow.email,
      businessName: profileRow.businessName,
      address: profileRow.address,
      gstin: profileRow.gstin,
      businessType: profileRow.businessType,
      bankName: profileRow.bankName,
      bankAccountNumber: profileRow.bankAccountNumber,
      bankIfsc: profileRow.bankIfsc,
      upiId: profileRow.upiId,
      activeCompanyId: profileRow.activeCompanyId,
      role: userRole,
      companies: companies,
    );
  }

  Future<void> saveUserProfile(UserProfile profile) async {
    await ensureInitialized();

    final profileCompanion = UserProfilesCompanion.insert(
      id: profile.id,
      name: profile.name,
      phoneNumber: profile.phoneNumber,
      email: profile.email,
      businessName: Value(profile.businessName),
      address: Value(profile.address),
      gstin: Value(profile.gstin),
      businessType: Value(profile.businessType),
      bankName: Value(profile.bankName),
      bankAccountNumber: Value(profile.bankAccountNumber),
      bankIfsc: Value(profile.bankIfsc),
      upiId: Value(profile.upiId),
      activeCompanyId: Value(profile.activeCompanyId),
      role: Value(profile.role.name),
      companiesJson: const Value.absent(),
      isDeleted: const Value(false),
      updatedAt: Value(DateTime.now()),
      syncStatus: const Value(SyncRecordStatus.pending),
    );

    final isValidUuid = currentUserId.isNotEmpty &&
        RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
            .hasMatch(currentUserId);

    await db.transaction(() async {
      await db.into(db.userProfiles).insertOnConflictUpdate(profileCompanion);

      for (final comp in profile.companies) {
        if (comp.ownerId != null && isValidUuid && comp.ownerId != currentUserId) {
          // Security boundary: Never overwrite another user's company
          continue;
        }
        final effectiveOwnerId = comp.ownerId ?? (isValidUuid ? currentUserId : null);

        await db.into(db.companies).insertOnConflictUpdate(
              CompaniesCompanion.insert(
                id: comp.id,
                name: comp.name,
                legalName: comp.legalName,
                gstin: Value(comp.gstin),
                stateCode: Value(comp.stateCode),
                dealerType: Value(comp.dealerType),
                currencyCode: Value(comp.currencyCode),
                address: Value(comp.address),
                email: Value(comp.email),
                phoneNumber: Value(comp.phoneNumber),
                logoUrl: Value(comp.logoUrl),
                signatureUrl: Value(comp.signatureUrl),
                signatoryName: Value(comp.signatoryName),
                bankName: Value(comp.bankName),
                bankAccountNumber: Value(comp.bankAccountNumber),
                bankIfsc: Value(comp.bankIfsc),
                upiId: Value(comp.upiId),
                isCloudSyncEnabled: Value(comp.isCloudSyncEnabled),
                isDropboxSyncEnabled: Value(comp.isDropboxSyncEnabled),
                isActive: Value(comp.isActive),
                mode: Value(comp.mode.canonicalValue),
                enabledModulesJson: Value(jsonEncode(comp.enabledModules.map((m) => m.name).toList())),
                ownerId: Value(effectiveOwnerId),
                isDeleted: const Value(false),
                createdAt: Value(comp.createdAt),
                updatedAt: Value(comp.updatedAt),
                syncStatus: const Value(SyncRecordStatus.pending),
              ),
            );
        await postingEngine.seedAccountsFor(comp);

        await recordOutboxEntry(
          targetTable: 'companies',
          recordId: comp.id,
          mutationType: 'UPSERT',
          payload: {
            ...comp.toMap(),
            'companyId': comp.id,
            'ownerId': effectiveOwnerId,
            'owner_id': effectiveOwnerId,
          },
          companyId: comp.id,
        );
      }

      await recordOutboxEntry(
        targetTable: 'user_profiles',
        recordId: profile.id,
        mutationType: 'UPSERT',
        payload: {
          'id': profile.id,
          'name': profile.name,
          'phoneNumber': profile.phoneNumber,
          'email': profile.email,
          'businessName': profile.businessName,
          'address': profile.address,
          'gstin': profile.gstin,
          'businessType': profile.businessType,
          'bankName': profile.bankName,
          'bankAccountNumber': profile.bankAccountNumber,
          'bankIfsc': profile.bankIfsc,
          'upiId': profile.upiId,
          'activeCompanyId': profile.activeCompanyId,
          'role': profile.role.name,
          'isDeleted': false,
          'updatedAt': encodeTime(DateTime.now()),
        },
        companyId: profile.activeCompanyId,
      );

      await recordAuditLog(
        entityType: 'user_profile',
        entityId: profile.id,
        action: AuditAction.update,
        newState: profile.toMap(),
        companyId: profile.activeCompanyId,
        userId: profile.id,
      );
    });

    updateStreamController.add(null);
    triggerBackgroundSync();
  }
}
