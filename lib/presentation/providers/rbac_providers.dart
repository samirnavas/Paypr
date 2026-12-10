import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/rbac_model.dart';
import '../../data/security/access_control_service.dart';
import 'company_providers.dart';
import 'database_providers.dart';
import 'profile_provider.dart';

/// Maps local/cloud membership role strings to [Role].
Role parseWorkspaceRole(String? raw) {
  switch (raw?.toLowerCase().trim()) {
    case 'owner':
    case 'admin':
      return Role.admin;
    case 'accountant':
    case 'editor':
    case 'manager':
      return Role.accountant;
    case 'salesstaff':
    case 'sales_staff':
    case 'data_entry':
      return Role.salesStaff;
    case 'purchasestaff':
    case 'purchase_staff':
      return Role.purchaseStaff;
    case 'viewer':
    case 'warehouseoperator':
    case 'warehouse_operator':
      return Role.warehouseOperator;
    default:
      return Role.warehouseOperator;
  }
}

final workspaceRoleSnapshotProvider =
    StreamProvider.family<({String? ownerId, String? memberRole}), (String, String)>(
        (ref, key) {
  final (companyId, userId) = key;
  final db = ref.watch(appDatabaseProvider);
  final companyStream = (db.select(db.companies)
        ..where((t) => t.id.equals(companyId))
        ..limit(1))
      .watchSingleOrNull();

  return companyStream.asyncMap((company) async {
    final membership = await (db.select(db.sharedMemberships)
          ..where((t) =>
              t.profileId.equals(companyId) & t.accountId.equals(userId))
          ..limit(1))
        .getSingleOrNull();
    return (ownerId: company?.ownerId, memberRole: membership?.role);
  });
});

final activeUserRoleProvider = Provider<Role>((ref) {
  final companyId = ref.watch(activeCompanyIdProvider);
  final userId = ref.watch(activeUserIdProvider);
  final profile = ref.watch(userProfileProvider);

  // Guest/local default user always has Admin permissions.
  if (userId == 'usr_default') {
    return Role.admin;
  }

  final snapshot =
      ref.watch(workspaceRoleSnapshotProvider((companyId, userId))).value;
  if (snapshot != null) {
    if (snapshot.ownerId != null && snapshot.ownerId == userId) {
      return Role.admin;
    }
    if (snapshot.memberRole != null && snapshot.memberRole!.isNotEmpty) {
      return parseWorkspaceRole(snapshot.memberRole);
    }
    if (snapshot.ownerId != null && snapshot.ownerId != userId) {
      return Role.warehouseOperator;
    }
  }

  return profile.role;
});

final rbacPermissionProvider = Provider.family<bool, UserAction>((ref, action) {
  final role = ref.watch(activeUserRoleProvider);
  return AccessControlService.hasPermission(role, action);
});
