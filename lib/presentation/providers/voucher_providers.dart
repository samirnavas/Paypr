import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/local/audit_service.dart';
import '../../data/local/drift_voucher_repository.dart';
import '../../data/models/voucher_model.dart';
import 'company_providers.dart';
import 'ledger_providers.dart';
import 'profile_provider.dart';
import 'rbac_providers.dart';

final voucherPostingEngineProvider = Provider<VoucherPostingEngine>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return VoucherPostingEngine(db, AuditService(db));
});

final voucherRepositoryProvider = Provider<DriftVoucherRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final profile = ref.watch(userProfileProvider);
  final companyId = ref.watch(activeCompanyIdProvider);
  final userId = ref.watch(activeUserIdProvider);
  final activeRole = ref.watch(activeUserRoleProvider);
  final engine = ref.watch(voucherPostingEngineProvider);
  return DriftVoucherRepository(
    db: db,
    postingEngine: engine,
    auditService: AuditService(db),
    currentCompanyId: companyId.isEmpty ? profile.activeCompanyId : companyId,
    currentUserId: userId.isEmpty ? profile.id : userId,
    currentRole: activeRole,
  );
});

final nextVoucherNumberProvider = FutureProvider.family<String, VoucherType>((ref, type) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.generateNextVoucherNumber(type);
});

final vouchersListProvider = FutureProvider.family<List<VoucherModel>, VoucherType?>((ref, type) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: type);
});

final salesInvoicesListProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.sales);
});

final salesOrdersListProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.salesOrder);
});

final estimatesListProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.estimate);
});

final purchasesListProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.purchase);
});

final ordersAndEstimatesProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  final allVouchers = await repo.getVouchers();
  return allVouchers.where((v) => v.type.isOrderOrEstimate).toList();
});

final draftAndHeldVouchersProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  final allVouchers = await repo.getVouchers();
  return allVouchers
      .where((v) => v.status == VoucherStatus.draft || v.status == VoucherStatus.onHold)
      .toList();
});

final receivablesVouchersProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.sales, status: VoucherStatus.posted);
});

final payablesVouchersProvider = FutureProvider<List<VoucherModel>>((ref) async {
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVouchers(type: VoucherType.purchase, status: VoucherStatus.posted);
});

final voucherSettlementSummariesProvider =
    FutureProvider<Map<String, VoucherSettlementSummary>>((ref) async {
  ref.watch(ledgerUpdatesStreamProvider);
  final repo = ref.watch(voucherRepositoryProvider);
  return await repo.getVoucherSettlementSummaries();
});

final accountsListProvider =
    FutureProvider.autoDispose<List<AccountModel>>((ref) async {
  ref.watch(ledgerUpdatesStreamProvider);
  return await ref.watch(driftLedgerRepositoryProvider).getAccounts();
});

final accountLedgerProvider = FutureProvider.autoDispose.family<
    AccountLedgerReport,
    ({String accountId, DateTime? start, DateTime? end, String? search})>(
  (ref, args) async {
    ref.watch(ledgerUpdatesStreamProvider);
    final repo = ref.watch(voucherRepositoryProvider);
    return await repo.getAccountLedger(
      accountId: args.accountId,
      start: args.start,
      end: args.end,
      search: args.search,
    );
  },
);

class VoucherController extends Notifier<void> {
  @override
  void build() {}

  void _invalidateAll() {
    ref.invalidate(vouchersListProvider);
    ref.invalidate(salesInvoicesListProvider);
    ref.invalidate(salesOrdersListProvider);
    ref.invalidate(estimatesListProvider);
    ref.invalidate(purchasesListProvider);
    ref.invalidate(ordersAndEstimatesProvider);
    ref.invalidate(draftAndHeldVouchersProvider);
    ref.invalidate(receivablesVouchersProvider);
    ref.invalidate(payablesVouchersProvider);
    ref.invalidate(voucherSettlementSummariesProvider);
    ref.invalidate(accountsListProvider);
    ref.invalidate(accountLedgerProvider);
    ref.invalidate(partyListProvider);
    ref.invalidate(businessSummaryProvider);
    ref.invalidate(nextVoucherNumberProvider);
  }

  Future<VoucherModel> createVoucher(VoucherModel voucher) async {
    final repo = ref.read(voucherRepositoryProvider);
    final posted = await repo.createVoucher(voucher);
    _invalidateAll();
    return posted;
  }

  Future<VoucherModel> convertEstimateToSalesOrder(String estimateId) async {
    final repo = ref.read(voucherRepositoryProvider);
    final order = await repo.convertEstimateToSalesOrder(estimateId);
    _invalidateAll();
    return order;
  }

  Future<VoucherModel> convertEstimateToSalesInvoice(String estimateId) async {
    final repo = ref.read(voucherRepositoryProvider);
    final invoice = await repo.convertEstimateToSalesInvoice(estimateId);
    _invalidateAll();
    return invoice;
  }

  Future<VoucherModel> convertSalesOrderToSalesInvoice(String salesOrderId) async {
    final repo = ref.read(voucherRepositoryProvider);
    final invoice = await repo.convertSalesOrderToSalesInvoice(salesOrderId);
    _invalidateAll();
    return invoice;
  }

  Future<VoucherModel> convertToInvoice(String orderOrEstimateId) async {
    final repo = ref.read(voucherRepositoryProvider);
    final invoice = await repo.convertToInvoice(orderOrEstimateId);
    _invalidateAll();
    return invoice;
  }

  Future<void> voidVoucher(String voucherId) async {
    final repo = ref.read(voucherRepositoryProvider);
    await repo.voidVoucher(voucherId);
    _invalidateAll();
  }

  Future<void> cancelVoucher(String voucherId) async {
    final repo = ref.read(voucherRepositoryProvider);
    await repo.cancelVoucher(voucherId);
    _invalidateAll();
  }

  Future<VoucherModel> editVoucher(VoucherModel voucher) async {
    final repo = ref.read(voucherRepositoryProvider);
    final updated = await repo.editVoucher(voucher);
    _invalidateAll();
    return updated;
  }

  Future<VoucherModel> replaceVoucher({
    required String originalVoucherId,
    required VoucherModel replacement,
  }) async {
    final repo = ref.read(voucherRepositoryProvider);
    final replaced = await repo.replaceVoucher(
      originalVoucherId: originalVoucherId,
      replacement: replacement,
    );
    _invalidateAll();
    return replaced;
  }
}

final voucherControllerProvider =
    NotifierProvider<VoucherController, void>(VoucherController.new);
