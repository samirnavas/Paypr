import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/company_mode.dart';
import '../../data/models/recurring_rule_model.dart';
import '../../data/services/recurring_service.dart';
import 'company_providers.dart';
import 'database_providers.dart';
import 'expense_providers.dart';

/// Provider for RecurringService scoped to the active company.
final recurringServiceProvider = Provider<RecurringService>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final expenseRepo = ref.watch(expenseRepositoryProvider);
  final syncEngine = ref.watch(syncEngineProvider);
  final company = ref.watch(activeCompanyProvider);

  final service = RecurringService(
    db: db,
    expenseRepo: expenseRepo,
    syncEngine: syncEngine,
    currentCompanyId: company.id,
    company: company,
  );

  ref.onDispose(service.dispose);
  return service;
});

final nextRecurringRunProvider = StreamProvider.autoDispose<DateTime?>((ref) {
  final company = ref.watch(activeCompanyProvider);
  if (!company.isExpense || !company.isModuleEnabled(AppModule.recurring)) {
    return Stream.value(null);
  }
  return ref.watch(recurringServiceProvider).watchNextRun();
});

/// Reactive list of recurring rules for the active company.
final recurringRulesListProvider = FutureProvider<List<RecurringRuleModel>>((
  ref,
) async {
  final company = ref.watch(activeCompanyProvider);
  if (company.mode != CompanyMode.expenseTracker ||
      !company.isModuleEnabled(AppModule.recurring)) {
    return const [];
  }

  final service = ref.watch(recurringServiceProvider);
  final sub = service.repositoryUpdatesStream.listen((_) {
    ref.invalidateSelf();
  });
  ref.onDispose(sub.cancel);
  final db = ref.watch(appDatabaseProvider);
  final projection = db
      .tableUpdates(TableUpdateQuery.onTable(db.expenseRecurringRules))
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(projection.cancel);

  return await service.getRules(includeInactive: true);
});

/// Whether an active rule has reached a scheduled occurrence within its range.
final hasDueRecurringRulesProvider = Provider.autoDispose<bool>((ref) {
  final rules = ref
      .watch(recurringRulesListProvider)
      .when(
        data: (rules) => rules,
        loading: () => const <RecurringRuleModel>[],
        error: (_, _) => const <RecurringRuleModel>[],
      );
  final now = DateTime.now();
  DateTime? nextRun;
  for (final rule in rules) {
    final scheduled = rule.nextRunDate;
    final endDate = rule.endDate;
    if (!rule.isActive ||
        rule.isDeleted ||
        (endDate != null && scheduled.isAfter(endDate))) {
      continue;
    }
    if (!scheduled.isAfter(now)) return true;
    if (nextRun == null || scheduled.isBefore(nextRun)) nextRun = scheduled;
  }

  if (nextRun != null) {
    final timer = Timer(nextRun.difference(now), ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return false;
});
