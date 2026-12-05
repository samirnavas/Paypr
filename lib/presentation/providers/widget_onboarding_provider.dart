import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/local/database.dart';
import '../../data/models/company_model.dart';
import 'auth_providers.dart';
import 'company_providers.dart';
import 'database_providers.dart';

String widgetOnboardingPreferenceKey(String userId) =>
    'home_widget_onboarding_v1_$userId';

const widgetOnboardingHandled = 'handled';
const _waitingPrefix = 'waiting:';

final widgetOnboardingProvider = StreamProvider.autoDispose
    .family<bool, String>((ref, userId) {
      if (ref.watch(activeUserIdProvider) != userId) {
        return const Stream.empty();
      }
      final prefs = ref.watch(sharedPreferencesProvider);
      if (prefs == null) return const Stream.empty();
      final key = widgetOnboardingPreferenceKey(userId);
      final saved = prefs.getString(key);
      if (saved == widgetOnboardingHandled) return const Stream.empty();

      final db = ref.watch(appDatabaseProvider);
      final companies = ref.watch(userCompaniesProvider);
      final active = ref.watch(activeCompanyProvider);
      final oldest = companies.fold<Company?>(null, (oldest, company) {
        if (oldest == null) return company;
        final order = company.createdAt.compareTo(oldest.createdAt);
        return order < 0 || (order == 0 && company.id.compareTo(oldest.id) < 0)
            ? company
            : oldest;
      });
      final firstId = saved?.startsWith(_waitingPrefix) == true
          ? saved!.substring(_waitingPrefix.length)
          : oldest?.id;
      if (firstId != active.id) return const Stream.empty();

      return _watchMilestone(ref, prefs, key, db, active, saved != null);
    });

Stream<bool> _watchMilestone(
  Ref ref,
  SharedPreferences prefs,
  String key,
  AppDatabase db,
  Company company,
  bool observedEmpty,
) async* {
  await for (final hasActivity in watchWidgetTransactionHistory(db, company)) {
    if (!ref.mounted || prefs.getString(key) == widgetOnboardingHandled) return;
    if (!hasActivity && !observedEmpty) {
      observedEmpty = true;
      await _save(prefs, key, '$_waitingPrefix${company.id}');
    } else if (hasActivity) {
      if (observedEmpty) {
        yield true;
      } else {
        // A workspace with existing history has already passed this milestone.
        await _save(prefs, key, widgetOnboardingHandled);
      }
      return;
    }
  }
}

Future<void> markWidgetOnboardingHandled(
  SharedPreferences prefs,
  String userId,
) => _save(
  prefs,
  widgetOnboardingPreferenceKey(userId),
  widgetOnboardingHandled,
);

Future<void> trackWidgetOnboardingWorkspace(
  SharedPreferences prefs,
  String userId,
  String workspaceId,
) async {
  final key = widgetOnboardingPreferenceKey(userId);
  if (prefs.getString(key) == null) {
    await _save(prefs, key, '$_waitingPrefix$workspaceId');
  }
}

Future<void> _save(SharedPreferences prefs, String key, String value) async {
  try {
    if (!await prefs.setString(key, value)) {
      debugPrint('Could not save home widget onboarding state.');
    }
  } catch (error) {
    debugPrint('Could not save home widget onboarding state: $error');
  }
}

Stream<bool> watchWidgetTransactionHistory(AppDatabase db, Company company) {
  if (company.mode == CompanyMode.expenseTracker) {
    final table = db.expenseTransactions;
    final query = db.selectOnly(table)
      ..addColumns([table.id])
      ..where(table.profileId.equals(company.id))
      ..limit(1);
    return query.watch().map((rows) => rows.isNotEmpty).distinct();
  }

  final entries = db.ledgerEntries;
  final vouchers = db.vouchers;
  return db
      .customSelect(
        '''
        SELECT EXISTS (
          SELECT 1 FROM ledger_entries
          WHERE company_id = ? AND (note IS NULL OR note != 'Opening Balance')
        ) OR EXISTS (
          SELECT 1 FROM vouchers
          WHERE company_id = ? AND status IN ('posted', 'confirmed', 'voided')
            AND type NOT IN ('salesOrder', 'purchaseOrder', 'estimate')
        ) AS has_activity
        ''',
        variables: [Variable(company.id), Variable(company.id)],
        readsFrom: {entries, vouchers},
      )
      .watchSingle()
      .map((row) => row.read<bool>('has_activity'))
      .distinct();
}
