import 'package:flutter_riverpod/flutter_riverpod.dart';

@Deprecated('Ledger creation is permanently available.')
const bool defaultLedgerCreationEnabled = true;

/// Legacy compatibility provider. Ledger creation is part of the permanent
/// product surface; callers can no longer disable it.
final ledgerCreationEnabledProvider =
    NotifierProvider<LedgerCreationNotifier, bool>(LedgerCreationNotifier.new);

class LedgerCreationNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  @Deprecated('Ledger creation is permanently available.')
  Future<void> setEnabled(bool enabled) async {}
}
