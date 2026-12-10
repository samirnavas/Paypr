import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_providers.dart';

/// Controlled production feature flag for Business Ledger creation.
/// Kept disabled (`false`) by default until all release blockers are resolved
/// and explicit release approval is granted (`--dart-define=ENABLE_LEDGER_CREATION=true`).
const bool defaultLedgerCreationEnabled = bool.fromEnvironment(
  'ENABLE_LEDGER_CREATION',
  defaultValue: false,
);

final ledgerCreationEnabledProvider =
    NotifierProvider<LedgerCreationNotifier, bool>(LedgerCreationNotifier.new);

class LedgerCreationNotifier extends Notifier<bool> {
  static const _preference = 'feature_flag_ledger_creation';

  @override
  bool build() {
    if (ref.watch(isGuestSessionProvider)) return false;
    if (kDebugMode) {
      return ref.watch(sharedPreferencesProvider)?.getBool(_preference) ??
          defaultLedgerCreationEnabled;
    }
    return defaultLedgerCreationEnabled;
  }

  Future<void> setEnabled(bool enabled) async {
    if (!kDebugMode || ref.read(isGuestSessionProvider)) return;
    state = enabled;
    await ref.read(sharedPreferencesProvider)?.setBool(_preference, enabled);
  }
}
