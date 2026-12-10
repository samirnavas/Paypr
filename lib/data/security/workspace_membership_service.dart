import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../local/audit_service.dart';
import '../local/database.dart';
import '../models/audit_log_model.dart';
import '../models/rbac_model.dart';
import 'access_control_service.dart';

class WorkspaceMember {
  final String id;
  final String workspaceId;
  final String userId;
  final String role;
  final DateTime joinedAt;
  final DateTime updatedAt;
  final bool isOwner;

  const WorkspaceMember({
    required this.id,
    required this.workspaceId,
    required this.userId,
    required this.role,
    required this.joinedAt,
    required this.updatedAt,
    this.isOwner = false,
  });
}

/// Manages workspace members and Admin/Staff RBAC assignments locally and via Supabase RPCs.
class WorkspaceMembershipService {
  final AppDatabase _db;
  final AuditService _auditService;
  final SupabaseClient? _supabase;
  final Uuid _uuid = const Uuid();

  WorkspaceMembershipService(
    this._db, {
    AuditService? auditService,
    SupabaseClient? supabase,
  })  : _auditService = auditService ?? AuditService(_db),
        _supabase = supabase;

  static const assignableRoles = <String, String>{
    'admin': 'Admin (Full Access)',
    'accountant': 'Accountant (Vouchers, BRS, Reports)',
    'sales_staff': 'Sales Staff (Customer Invoices & Receipts)',
    'purchase_staff': 'Purchase Staff (Supplier Bills & Payments)',
    'viewer': 'Staff / Viewer (Read-Only)',
  };

  Future<List<WorkspaceMember>> listMembers(String workspaceId) async {
    final company = await (_db.select(_db.companies)
          ..where((t) => t.id.equals(workspaceId)))
        .getSingleOrNull();

    final rows = await (_db.select(_db.sharedMemberships)
          ..where((t) => t.profileId.equals(workspaceId))
          ..orderBy([(t) => OrderingTerm.asc(t.joinedAt)]))
        .get();

    final members = rows
        .map((r) => WorkspaceMember(
              id: r.id,
              workspaceId: r.profileId,
              userId: r.accountId,
              role: r.role,
              joinedAt: r.joinedAt,
              updatedAt: r.updatedAt,
              isOwner: company?.ownerId == r.accountId || r.role == 'owner',
            ))
        .toList();

    if (company?.ownerId != null &&
        company!.ownerId!.isNotEmpty &&
        !members.any((m) => m.userId == company.ownerId)) {
      members.insert(
        0,
        WorkspaceMember(
          id: 'owner_${company.id}',
          workspaceId: company.id,
          userId: company.ownerId!,
          role: 'owner',
          joinedAt: company.createdAt,
          updatedAt: company.updatedAt,
          isOwner: true,
        ),
      );
    }

    return members;
  }

  Future<void> addOrUpdateMember({
    required String workspaceId,
    required String targetUserId,
    required String role,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.manageUsersAndRoles);
    final cleanUserId = targetUserId.trim();
    if (cleanUserId.isEmpty) {
      throw ArgumentError('Target user ID cannot be empty.');
    }
    if (!assignableRoles.containsKey(role)) {
      throw ArgumentError('Invalid role "$role".');
    }

    final company = await (_db.select(_db.companies)
          ..where((t) => t.id.equals(workspaceId)))
        .getSingleOrNull();
    if (company?.ownerId == cleanUserId) {
      throw StateError('Workspace owner role cannot be downgraded.');
    }

    final now = DateTime.now();
    await _db.transaction(() async {
      final existing = await (_db.select(_db.sharedMemberships)
            ..where((t) =>
                t.profileId.equals(workspaceId) &
                t.accountId.equals(cleanUserId)))
          .getSingleOrNull();

      final id = existing?.id ?? _uuid.v4();
      await _db.into(_db.sharedMemberships).insertOnConflictUpdate(
            SharedMembershipsCompanion.insert(
              id: id,
              profileId: workspaceId,
              accountId: cleanUserId,
              role: role,
              joinedAt: Value(existing?.joinedAt ?? now),
              updatedAt: Value(now),
            ),
          );

      await _auditService.recordLog(
        companyId: workspaceId,
        userId: actorUserId,
        entityType: 'workspace_membership',
        entityId: id,
        action: existing == null ? AuditAction.insert : AuditAction.update,
        oldState: existing == null ? null : {'role': existing.role},
        newState: {'userId': cleanUserId, 'role': role},
      );
    });

    if (_supabase != null) {
      try {
        await _supabase.rpc('ledgerpulse_upsert_workspace_member', params: {
          'p_workspace_id': workspaceId,
          'p_target_user_id': cleanUserId,
          'p_role': role,
        });
      } catch (_) {
        // Offline or pending migration; local membership is recorded.
      }
    }
  }

  Future<void> revokeMember({
    required String workspaceId,
    required String targetUserId,
    required Role actorRole,
    required String actorUserId,
  }) async {
    AccessControlService.verifyPermission(actorRole, UserAction.manageUsersAndRoles);
    final company = await (_db.select(_db.companies)
          ..where((t) => t.id.equals(workspaceId)))
        .getSingleOrNull();
    if (company?.ownerId == targetUserId) {
      throw StateError('Workspace owner cannot be removed.');
    }

    await _db.transaction(() async {
      final existing = await (_db.select(_db.sharedMemberships)
            ..where((t) =>
                t.profileId.equals(workspaceId) &
                t.accountId.equals(targetUserId)))
          .getSingleOrNull();
      if (existing == null) return;

      await (_db.delete(_db.sharedMemberships)
            ..where((t) => t.id.equals(existing.id)))
          .go();

      await _auditService.recordLog(
        companyId: workspaceId,
        userId: actorUserId,
        entityType: 'workspace_membership',
        entityId: existing.id,
        action: AuditAction.delete,
        oldState: {'userId': targetUserId, 'role': existing.role},
      );
    });

    if (_supabase != null) {
      try {
        await _supabase.rpc('ledgerpulse_revoke_workspace_member', params: {
          'p_workspace_id': workspaceId,
          'p_target_user_id': targetUserId,
        });
      } catch (_) {
        // Offline or pending migration.
      }
    }
  }
}
