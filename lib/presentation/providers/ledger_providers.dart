import 'package:uuid/uuid.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/local/drift_ledger_repository.dart';
import '../../data/local/ledger_entry_balance.dart';
import '../../data/models/account_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/journal_model.dart';
import '../../data/models/party_model.dart';
import '../../data/models/rbac_model.dart' show Role;
import '../../data/models/transaction_model.dart';
import '../../domain/repositories/i_ledger_repository.dart';
import 'company_providers.dart';
import 'database_providers.dart';
import 'rbac_providers.dart';

export 'database_providers.dart';
export '../../data/models/account_model.dart';
export '../../data/models/journal_model.dart';

// ILedgerRepository instance that scopes the active company, user, and role via select
final ledgerRepositoryProvider = Provider<ILedgerRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final syncEngine = ref.watch(syncEngineProvider);
  final userId = ref.watch(activeUserIdProvider);
  final activeCompanyId = ref.watch(activeCompanyIdProvider);
  final activeRole = ref.watch(activeUserRoleProvider);

  final repo = DriftLedgerRepository(
    db: db,
    syncEngine: syncEngine,
    currentCompanyId: activeCompanyId.isEmpty ? 'cmp_default' : activeCompanyId,
    currentUserId: userId,
    currentRole: activeRole,
  );
  ref.onDispose(() {
    repo.dispose();
  });
  return repo;
});

// DriftLedgerRepository alias provider mapped directly to ledgerRepositoryProvider
final driftLedgerRepositoryProvider = Provider<DriftLedgerRepository>((ref) {
  final repo = ref.watch(ledgerRepositoryProvider);
  return repo as DriftLedgerRepository;
});

// Stream of updates triggered by any add/delete in the repository
final ledgerUpdatesStreamProvider = StreamProvider<void>((ref) {
  final company = ref.watch(activeCompanyProvider);
  if (company.mode == CompanyMode.expenseTracker) {
    return const Stream.empty();
  }
  final repo = ref.watch(ledgerRepositoryProvider);
  return repo.repositoryUpdatesStream;
});

final ledgerFinancialUpdatesProvider = StreamProvider.autoDispose<int>((ref) {
  final db = ref.watch(appDatabaseProvider);
  var revision = 0;
  return db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          db.accounts,
          db.journals,
          db.journalLines,
          db.vouchers,
          db.voucherAllocations,
          db.ledgerEntries,
        ]),
      )
      .map((_) => ++revision);
});

final ledgerTradePositionsProvider = FutureProvider.autoDispose((ref) {
  final db = ref.watch(appDatabaseProvider);
  final companyId = ref.watch(activeCompanyIdProvider);
  final subscription = db
      .tableUpdates(
        TableUpdateQuery.onAllTables([db.journals, db.journalLines]),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(subscription.cancel);
  return readLedgerTradePositions(db, companyId);
});

// Active party filter Notifier
class PartyTypeFilterNotifier extends Notifier<PartyType?> {
  @override
  PartyType? build() => null;

  void setFilter(PartyType? filter) {
    state = filter;
  }
}

final selectedPartyTypeFilterProvider =
    NotifierProvider<PartyTypeFilterNotifier, PartyType?>(
      PartyTypeFilterNotifier.new,
    );

// Search query Notifier
class PartySearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void setQuery(String query) {
    state = query;
  }
}

final partySearchQueryProvider =
    NotifierProvider<PartySearchQueryNotifier, String>(
      PartySearchQueryNotifier.new,
    );

// Search focus / active state Notifier to collapse dashboard metrics on search
class PartySearchActiveNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool active) {
    state = active;
  }
}

final isPartySearchActiveProvider =
    NotifierProvider<PartySearchActiveNotifier, bool>(
      PartySearchActiveNotifier.new,
    );

// Sorting options for party list
enum PartySortOption {
  mostRecent,
  highestReceivable,
  alphabetical;

  String get label {
    switch (this) {
      case PartySortOption.mostRecent:
        return 'Most Recent';
      case PartySortOption.highestReceivable:
        return 'Highest Receivable';
      case PartySortOption.alphabetical:
        return 'Alphabetical';
    }
  }
}

class PartySortOptionNotifier extends Notifier<PartySortOption> {
  @override
  PartySortOption build() => PartySortOption.mostRecent;

  void setSort(PartySortOption option) {
    state = option;
  }
}

final partySortOptionProvider =
    NotifierProvider<PartySortOptionNotifier, PartySortOption>(
      PartySortOptionNotifier.new,
    );

// All active entities, independent of list search and sorting.
final entitiesProvider = FutureProvider<List<Entity>>((ref) async {
  final company = ref.watch(activeCompanyProvider);
  if (company.mode == CompanyMode.expenseTracker) {
    return const [];
  }
  final repo = ref.watch(ledgerRepositoryProvider);
  final db = ref.watch(appDatabaseProvider);
  final updates = db.tableUpdates(TableUpdateQuery.onAllTables([db.parties]));
  final tableSub = updates.listen((_) => ref.invalidateSelf());
  final repoSub = repo.repositoryUpdatesStream.listen(
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(tableSub.cancel);
  ref.onDispose(repoSub.cancel);
  return repo.getParties();
});

final partyListProvider = FutureProvider<List<Entity>>((ref) async {
  final allEntities = ref.watch(entitiesProvider.future);
  final filter = ref.watch(selectedPartyTypeFilterProvider);
  final query = ref.watch(partySearchQueryProvider).toLowerCase().trim();
  final sortOption = ref.watch(partySortOptionProvider);

  final entities = await allEntities;
  final rawParties = filter == null
      ? entities
      : entities.where((entity) => entity.type == filter).toList();
  var filteredParties = rawParties;
  if (query.isNotEmpty) {
    final cleanDigits = query.replaceAll(RegExp(r'\D'), '');
    filteredParties = rawParties.where((p) {
      final nameMatches = p.name.toLowerCase().contains(query);
      final phoneDigits = p.phoneNumber.replaceAll(RegExp(r'\D'), '');
      final phoneMatches =
          p.phoneNumber.toLowerCase().contains(query) ||
          (cleanDigits.isNotEmpty && phoneDigits.contains(cleanDigits));
      return nameMatches || phoneMatches;
    }).toList();
  }

  final sortedParties = List<Party>.from(filteredParties);
  switch (sortOption) {
    case PartySortOption.alphabetical:
      sortedParties.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      break;
    case PartySortOption.highestReceivable:
      sortedParties.sort(
        (a, b) => b.netBalanceInCents.compareTo(a.netBalanceInCents),
      );
      break;
    case PartySortOption.mostRecent:
      sortedParties.sort((a, b) => b.lastUpdated.compareTo(a.lastUpdated));
      break;
  }

  return sortedParties;
});

// Business summary (Total Receivable, Total Payable)
final businessSummaryProvider =
    FutureProvider<(int totalReceivable, int totalPayable)>((ref) async {
      final company = ref.watch(activeCompanyProvider);
      if (company.mode == CompanyMode.expenseTracker) {
        return (0, 0);
      }
      final repo = ref.watch(ledgerRepositoryProvider);
      final sub = repo.repositoryUpdatesStream.listen((_) {
        ref.invalidateSelf();
      });
      ref.onDispose(sub.cancel);

      return repo.getBusinessSummary();
    });

// Live party details by ID
final partyDetailProvider = FutureProvider.family<Party, String>((
  ref,
  partyId,
) async {
  final repo = ref.watch(ledgerRepositoryProvider);
  final sub = repo.repositoryUpdatesStream.listen((_) {
    ref.invalidateSelf();
  });
  ref.onDispose(sub.cancel);

  return repo.getPartyById(partyId);
});

// Ledger entries with running balance computed line-by-line chronologically
final partyLedgerEntriesProvider =
    FutureProvider.family<List<LedgerEntry>, String>((ref, partyId) async {
      final repo = ref.watch(ledgerRepositoryProvider);
      final sub = repo.repositoryUpdatesStream.listen((_) {
        ref.invalidateSelf();
      });
      ref.onDispose(sub.cancel);

      return (await repo.getEntriesForParty(partyId)).reversed.toList();
    });

// Standard Aliases for domain & presentation layer consistency
final partiesProvider = partyListProvider;
final partyByIdProvider = partyDetailProvider;
final ledgerEntriesProvider = partyLedgerEntriesProvider;

// Controller for mutations (add/update/delete party, add/update/delete entry)
class LedgerActionController {
  final Ref _ref;
  final ILedgerRepository _repo;

  LedgerActionController(this._ref, this._repo);

  void _invalidateProviders({String? partyId}) {
    _ref.invalidate(partiesProvider);
    _ref.invalidate(partyListProvider);
    _ref.invalidate(businessSummaryProvider);
    if (partyId != null) {
      _ref.invalidate(partyByIdProvider(partyId));
      _ref.invalidate(partyDetailProvider(partyId));
      _ref.invalidate(ledgerEntriesProvider(partyId));
      _ref.invalidate(partyLedgerEntriesProvider(partyId));
    }
  }

  Future<String> addParty({
    required String name,
    required String phoneNumber,
    PartyType? type,
    int initialBalanceInCents = 0,
  }) async {
    final partyId = const Uuid().v4();
    final party = Party(
      id: partyId,
      name: name.trim(),
      phoneNumber: phoneNumber.trim(),
      type:
          type ??
          (_ref.read(activeUserRoleProvider) == Role.purchaseStaff
              ? PartyType.supplier
              : PartyType.customer),
      netBalanceInCents: initialBalanceInCents,
      lastUpdated: DateTime.now(),
    );
    await _repo.addParty(party);

    _invalidateProviders(partyId: partyId);
    return partyId;
  }

  Future<void> updateParty(Party party) async {
    await _repo.updateParty(party);
    _invalidateProviders(partyId: party.id);
  }

  Future<void> deleteParty(String partyId) async {
    await _repo.deleteParty(partyId);
    _invalidateProviders(partyId: partyId);
  }

  Future<void> addEntry({
    required String partyId,
    required int amountInCents,
    required EntryType type,
    required DateTime date,
    String? note,
    LedgerPaymentMethod? paymentMethod,
    LedgerEntryKind? kind,
    String? receiptPhotoUrl,
    String? requestId,
  }) async {
    final entry = LedgerEntry(
      id: requestId ?? const Uuid().v4(),
      partyId: partyId,
      amountInCents: amountInCents,
      type: type,
      date: date,
      note: note?.trim().isEmpty ?? true ? null : note!.trim(),
      paymentMethod: paymentMethod,
      kind: kind,
      receiptPhotoUrl: receiptPhotoUrl,
    );
    await _repo.addEntry(entry);
    _invalidateProviders(partyId: partyId);
  }

  Future<void> updateEntry(LedgerEntry entry) async {
    await _repo.updateEntry(entry);
    _invalidateProviders(partyId: entry.partyId);
  }

  Future<void> deleteEntry(String entryId, [String? partyId]) async {
    await _repo.deleteEntry(entryId);
    _invalidateProviders(partyId: partyId);
  }
}

final ledgerActionControllerProvider = Provider<LedgerActionController>((ref) {
  final repo = ref.watch(ledgerRepositoryProvider);
  return LedgerActionController(ref, repo);
});

final chartOfAccountsProvider = FutureProvider<List<AccountModel>>((ref) async {
  ref.watch(ledgerUpdatesStreamProvider);
  final repo = ref.watch(driftLedgerRepositoryProvider);
  return await repo.getAccounts();
});

final journalEntriesProvider = FutureProvider<List<JournalModel>>((ref) async {
  ref.watch(ledgerUpdatesStreamProvider);
  final repo = ref.watch(driftLedgerRepositoryProvider);
  return await repo.getJournals();
});
