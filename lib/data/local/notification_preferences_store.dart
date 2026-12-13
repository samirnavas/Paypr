import 'dart:convert';

import 'package:drift/drift.dart';

import '../models/notification_settings.dart';
import 'database.dart';

/// Persists workspace-scoped notification settings, delivery deduplication
/// history, and scheduled notification IDs inside the existing Drift
/// [UserPreferences] table.
class NotificationPreferencesStore {
  static const settingsKey = 'notification_settings_v1';
  static const deliveryStateKey = 'notification_delivery_state_v1';
  static const scheduledIdsKey = 'notification_scheduled_ids_v1';
  static const _maxDeliveryEntries = 200;
  static const _retentionDays = 90;

  final AppDatabase _db;

  NotificationPreferencesStore(this._db);

  Future<Set<String>> configuredWorkspaces() async {
    final rows = await (_db.select(
      _db.userPreferences,
    )..where((table) => table.key.isIn([settingsKey, scheduledIdsKey]))).get();
    return rows.map((row) => row.profileId).whereType<String>().toSet();
  }

  Future<NotificationSettings> loadSettings(String workspaceId) async {
    final row =
        await (_db.select(_db.userPreferences)..where(
              (t) =>
                  t.key.equals(settingsKey) & t.profileId.equals(workspaceId),
            ))
            .getSingleOrNull();
    return NotificationSettings.decode(row?.value);
  }

  Future<void> saveSettings(
    String workspaceId,
    NotificationSettings settings,
  ) async {
    await _db
        .into(_db.userPreferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion(
            key: const Value(settingsKey),
            profileId: Value(workspaceId),
            value: Value(settings.encode()),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  Future<Map<String, DateTime>> loadDeliveredKeys(String workspaceId) async {
    final row =
        await (_db.select(_db.userPreferences)..where(
              (t) =>
                  t.key.equals(deliveryStateKey) &
                  t.profileId.equals(workspaceId),
            ))
            .getSingleOrNull();
    if (row == null || row.value.isEmpty) return {};
    try {
      final decoded = jsonDecode(row.value);
      if (decoded is! Map<String, dynamic>) return {};
      final result = <String, DateTime>{};
      for (final entry in decoded.entries) {
        if (entry.value is String) {
          final parsed = DateTime.tryParse(entry.value as String);
          if (parsed != null) result[entry.key] = parsed;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<bool> hasDelivered(String workspaceId, String dedupeKey) async {
    final map = await loadDeliveredKeys(workspaceId);
    return map.containsKey(dedupeKey);
  }

  Future<void> markDelivered(
    String workspaceId,
    String dedupeKey,
    DateTime now,
  ) async {
    final map = await loadDeliveredKeys(workspaceId);
    final cutoff = now.subtract(const Duration(days: _retentionDays));
    map.removeWhere((_, ts) => ts.isBefore(cutoff));
    map[dedupeKey] = now.toUtc();
    if (map.length > _maxDeliveryEntries) {
      final sorted = map.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      final removeCount = map.length - _maxDeliveryEntries;
      for (var i = 0; i < removeCount; i++) {
        map.remove(sorted[i].key);
      }
    }
    final encoded = jsonEncode({
      for (final entry in map.entries) entry.key: entry.value.toIso8601String(),
    });
    await _db
        .into(_db.userPreferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion(
            key: const Value(deliveryStateKey),
            profileId: Value(workspaceId),
            value: Value(encoded),
            updatedAt: Value(now.toUtc()),
          ),
        );
  }

  Future<void> clearDeliveredPrefix(String workspaceId, String prefix) async {
    final map = await loadDeliveredKeys(workspaceId);
    final before = map.length;
    map.removeWhere((key, _) => key.startsWith(prefix));
    if (map.length == before) return;
    final encoded = jsonEncode({
      for (final entry in map.entries) entry.key: entry.value.toIso8601String(),
    });
    await _db
        .into(_db.userPreferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion(
            key: const Value(deliveryStateKey),
            profileId: Value(workspaceId),
            value: Value(encoded),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  Future<Set<int>> loadScheduledIds(String workspaceId) async {
    final data = await _loadSchedule(workspaceId);
    if (data is Map<String, dynamic>) {
      return data.keys.map(int.tryParse).whereType<int>().toSet();
    }
    return data is List
        ? data.whereType<num>().map((e) => e.toInt()).toSet()
        : {};
  }

  Future<Map<int, DateTime>> loadScheduledDates(String workspaceId) async {
    final data = await _loadSchedule(workspaceId);
    if (data is! Map<String, dynamic>) return {};
    return {
      for (final entry in data.entries)
        ?int.tryParse(entry.key): ?DateTime.tryParse(entry.value.toString()),
    };
  }

  Future<Object?> _loadSchedule(String workspaceId) async {
    final row =
        await (_db.select(_db.userPreferences)..where(
              (t) =>
                  t.key.equals(scheduledIdsKey) &
                  t.profileId.equals(workspaceId),
            ))
            .getSingleOrNull();
    if (row == null || row.value.isEmpty) return null;
    try {
      return jsonDecode(row.value);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveScheduledIds(String workspaceId, Set<int> ids) =>
      _saveSchedule(workspaceId, ids.toList()..sort());

  Future<void> saveScheduledDates(
    String workspaceId,
    Map<int, DateTime> dates,
  ) => _saveSchedule(workspaceId, {
    for (final entry in dates.entries)
      entry.key.toString(): entry.value.toIso8601String(),
  });

  Future<void> _saveSchedule(String workspaceId, Object data) async {
    await _db
        .into(_db.userPreferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion(
            key: const Value(scheduledIdsKey),
            profileId: Value(workspaceId),
            value: Value(jsonEncode(data)),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  Future<void> clearWorkspaceNotificationData(String workspaceId) async {
    await (_db.delete(_db.userPreferences)..where(
          (t) =>
              t.profileId.equals(workspaceId) &
              (t.key.equals(settingsKey) |
                  t.key.equals(deliveryStateKey) |
                  t.key.equals(scheduledIdsKey)),
        ))
        .go();
  }
}
