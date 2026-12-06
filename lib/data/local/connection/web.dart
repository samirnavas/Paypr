import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
// ignore: deprecated_member_use
import 'package:drift/web.dart' show DriftWebStorage;
import 'connection.dart';

QueryExecutor openConnection([String uid = 'usr_default']) {
  final sanitizedUid = sanitizeDatabaseIdentifier(uid);
  final developmentNamespace = developmentDatabaseNamespace();
  final databaseName = developmentNamespace == null
      ? 'ledger_pulse_$sanitizedUid'
      : 'ledger_pulse.dev.$developmentNamespace.$sanitizedUid';
  return DatabaseConnection.delayed(() async {
    final result = await WasmDatabase.open(
      databaseName: databaseName,
      sqlite3Uri: Uri.base.resolve('/sqlite3.wasm'),
      driftWorkerUri: Uri.base.resolve('/drift_worker.js'),
      initializeDatabase: () async {
        // Previous Paypr web builds stored snapshots in localStorage.
        final storage = DriftWebStorage(databaseName);
        await storage.open();
        try {
          return await storage.restore();
        } finally {
          await storage.close();
        }
      },
    );
    switch (result.chosenImplementation) {
      case WasmStorageImplementation.inMemory:
      case WasmStorageImplementation.unsafeIndexedDb:
        await result.resolvedExecutor.close();
        throw StateError(
          'Paypr needs persistent browser storage that can be shared safely '
          'between tabs. Check your browser settings.',
        );
      default:
        return result.resolvedExecutor;
    }
  }());
}
