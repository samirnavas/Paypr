import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/material.dart' show TimeOfDay;

enum PayprNotificationType {
  dailyReminder,
  weeklySummary,
  monthlySummary,
  budgetAlert,
  recurringReminder,
  ledgerDueReminder,
}

enum PayprNotificationRoute {
  dashboard,
  quickAdd,
  reports,
  budgets,
  recurring,
  receivables,
  payables,
}

@immutable
class NotificationSettings {
  final bool enabled;
  final bool dailyReminderEnabled;
  final int dailyReminderHour;
  final int dailyReminderMinute;
  final bool weeklySummaryEnabled;
  final int weeklySummaryWeekday; // 1 = Monday .. 7 = Sunday
  final int weeklySummaryHour;
  final int weeklySummaryMinute;
  final bool monthlySummaryEnabled;
  final int monthlySummaryHour;
  final int monthlySummaryMinute;
  final bool budgetAlertsEnabled;
  final int budgetWarningThresholdPercent;
  final bool recurringRemindersEnabled;
  final bool ledgerDueRemindersEnabled;
  final int ledgerDueReminderHour;
  final int ledgerDueReminderMinute;
  final bool hideSensitiveAmounts;

  const NotificationSettings({
    this.enabled = true,
    this.dailyReminderEnabled = true,
    this.dailyReminderHour = 20,
    this.dailyReminderMinute = 0,
    this.weeklySummaryEnabled = true,
    this.weeklySummaryWeekday = DateTime.sunday,
    this.weeklySummaryHour = 19,
    this.weeklySummaryMinute = 0,
    this.monthlySummaryEnabled = true,
    this.monthlySummaryHour = 23,
    this.monthlySummaryMinute = 59,
    this.budgetAlertsEnabled = true,
    this.budgetWarningThresholdPercent = 80,
    this.recurringRemindersEnabled = true,
    this.ledgerDueRemindersEnabled = true,
    this.ledgerDueReminderHour = 9,
    this.ledgerDueReminderMinute = 0,
    this.hideSensitiveAmounts = false,
  });

  TimeOfDay get dailyReminderTime =>
      TimeOfDay(hour: dailyReminderHour, minute: dailyReminderMinute);
  TimeOfDay get weeklySummaryTime =>
      TimeOfDay(hour: weeklySummaryHour, minute: weeklySummaryMinute);
  TimeOfDay get monthlySummaryTime =>
      TimeOfDay(hour: monthlySummaryHour, minute: monthlySummaryMinute);
  TimeOfDay get ledgerDueReminderTime =>
      TimeOfDay(hour: ledgerDueReminderHour, minute: ledgerDueReminderMinute);

  bool get hasAnyActiveReminder =>
      enabled &&
      (dailyReminderEnabled ||
          weeklySummaryEnabled ||
          monthlySummaryEnabled ||
          budgetAlertsEnabled ||
          recurringRemindersEnabled ||
          ledgerDueRemindersEnabled);

  NotificationSettings copyWith({
    bool? enabled,
    bool? dailyReminderEnabled,
    int? dailyReminderHour,
    int? dailyReminderMinute,
    bool? weeklySummaryEnabled,
    int? weeklySummaryWeekday,
    int? weeklySummaryHour,
    int? weeklySummaryMinute,
    bool? monthlySummaryEnabled,
    int? monthlySummaryHour,
    int? monthlySummaryMinute,
    bool? budgetAlertsEnabled,
    int? budgetWarningThresholdPercent,
    bool? recurringRemindersEnabled,
    bool? ledgerDueRemindersEnabled,
    int? ledgerDueReminderHour,
    int? ledgerDueReminderMinute,
    bool? hideSensitiveAmounts,
  }) {
    return NotificationSettings(
      enabled: enabled ?? this.enabled,
      dailyReminderEnabled: dailyReminderEnabled ?? this.dailyReminderEnabled,
      dailyReminderHour: dailyReminderHour ?? this.dailyReminderHour,
      dailyReminderMinute: dailyReminderMinute ?? this.dailyReminderMinute,
      weeklySummaryEnabled: weeklySummaryEnabled ?? this.weeklySummaryEnabled,
      weeklySummaryWeekday: weeklySummaryWeekday ?? this.weeklySummaryWeekday,
      weeklySummaryHour: weeklySummaryHour ?? this.weeklySummaryHour,
      weeklySummaryMinute: weeklySummaryMinute ?? this.weeklySummaryMinute,
      monthlySummaryEnabled:
          monthlySummaryEnabled ?? this.monthlySummaryEnabled,
      monthlySummaryHour: monthlySummaryHour ?? this.monthlySummaryHour,
      monthlySummaryMinute: monthlySummaryMinute ?? this.monthlySummaryMinute,
      budgetAlertsEnabled: budgetAlertsEnabled ?? this.budgetAlertsEnabled,
      budgetWarningThresholdPercent:
          budgetWarningThresholdPercent ?? this.budgetWarningThresholdPercent,
      recurringRemindersEnabled:
          recurringRemindersEnabled ?? this.recurringRemindersEnabled,
      ledgerDueRemindersEnabled:
          ledgerDueRemindersEnabled ?? this.ledgerDueRemindersEnabled,
      ledgerDueReminderHour:
          ledgerDueReminderHour ?? this.ledgerDueReminderHour,
      ledgerDueReminderMinute:
          ledgerDueReminderMinute ?? this.ledgerDueReminderMinute,
      hideSensitiveAmounts: hideSensitiveAmounts ?? this.hideSensitiveAmounts,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'dailyReminderEnabled': dailyReminderEnabled,
    'dailyReminderHour': dailyReminderHour,
    'dailyReminderMinute': dailyReminderMinute,
    'weeklySummaryEnabled': weeklySummaryEnabled,
    'weeklySummaryWeekday': weeklySummaryWeekday,
    'weeklySummaryHour': weeklySummaryHour,
    'weeklySummaryMinute': weeklySummaryMinute,
    'monthlySummaryEnabled': monthlySummaryEnabled,
    'monthlySummaryHour': monthlySummaryHour,
    'monthlySummaryMinute': monthlySummaryMinute,
    'budgetAlertsEnabled': budgetAlertsEnabled,
    'budgetWarningThresholdPercent': budgetWarningThresholdPercent,
    'recurringRemindersEnabled': recurringRemindersEnabled,
    'ledgerDueRemindersEnabled': ledgerDueRemindersEnabled,
    'ledgerDueReminderHour': ledgerDueReminderHour,
    'ledgerDueReminderMinute': ledgerDueReminderMinute,
    'hideSensitiveAmounts': hideSensitiveAmounts,
  };

  factory NotificationSettings.fromJson(Map<String, dynamic> json) {
    int clampHour(Object? v, int fallback) =>
        (v is num ? v.toInt() : fallback).clamp(0, 23);
    int clampMinute(Object? v, int fallback) =>
        (v is num ? v.toInt() : fallback).clamp(0, 59);
    int clampWeekday(Object? v, int fallback) =>
        (v is num ? v.toInt() : fallback).clamp(1, 7);
    int clampThreshold(Object? v, int fallback) =>
        (v is num ? v.toInt() : fallback).clamp(50, 100);

    return NotificationSettings(
      enabled: json['enabled'] as bool? ?? true,
      dailyReminderEnabled: json['dailyReminderEnabled'] as bool? ?? true,
      dailyReminderHour: clampHour(json['dailyReminderHour'], 20),
      dailyReminderMinute: clampMinute(json['dailyReminderMinute'], 0),
      weeklySummaryEnabled: json['weeklySummaryEnabled'] as bool? ?? true,
      weeklySummaryWeekday: clampWeekday(
        json['weeklySummaryWeekday'],
        DateTime.sunday,
      ),
      weeklySummaryHour: clampHour(json['weeklySummaryHour'], 19),
      weeklySummaryMinute: clampMinute(json['weeklySummaryMinute'], 0),
      monthlySummaryEnabled: json['monthlySummaryEnabled'] as bool? ?? true,
      monthlySummaryHour: clampHour(json['monthlySummaryHour'], 23),
      monthlySummaryMinute: clampMinute(json['monthlySummaryMinute'], 59),
      budgetAlertsEnabled: json['budgetAlertsEnabled'] as bool? ?? true,
      budgetWarningThresholdPercent: clampThreshold(
        json['budgetWarningThresholdPercent'],
        80,
      ),
      recurringRemindersEnabled:
          json['recurringRemindersEnabled'] as bool? ?? true,
      ledgerDueRemindersEnabled:
          json['ledgerDueRemindersEnabled'] as bool? ?? true,
      ledgerDueReminderHour: clampHour(json['ledgerDueReminderHour'], 9),
      ledgerDueReminderMinute: clampMinute(json['ledgerDueReminderMinute'], 0),
      hideSensitiveAmounts: json['hideSensitiveAmounts'] as bool? ?? false,
    );
  }

  static NotificationSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) return const NotificationSettings();
    try {
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        return NotificationSettings.fromJson(map);
      }
    } catch (_) {}
    return const NotificationSettings();
  }

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NotificationSettings &&
          enabled == other.enabled &&
          dailyReminderEnabled == other.dailyReminderEnabled &&
          dailyReminderHour == other.dailyReminderHour &&
          dailyReminderMinute == other.dailyReminderMinute &&
          weeklySummaryEnabled == other.weeklySummaryEnabled &&
          weeklySummaryWeekday == other.weeklySummaryWeekday &&
          weeklySummaryHour == other.weeklySummaryHour &&
          weeklySummaryMinute == other.weeklySummaryMinute &&
          monthlySummaryEnabled == other.monthlySummaryEnabled &&
          monthlySummaryHour == other.monthlySummaryHour &&
          monthlySummaryMinute == other.monthlySummaryMinute &&
          budgetAlertsEnabled == other.budgetAlertsEnabled &&
          budgetWarningThresholdPercent ==
              other.budgetWarningThresholdPercent &&
          recurringRemindersEnabled == other.recurringRemindersEnabled &&
          ledgerDueRemindersEnabled == other.ledgerDueRemindersEnabled &&
          ledgerDueReminderHour == other.ledgerDueReminderHour &&
          ledgerDueReminderMinute == other.ledgerDueReminderMinute &&
          hideSensitiveAmounts == other.hideSensitiveAmounts;

  @override
  int get hashCode => Object.hashAll([
    enabled,
    dailyReminderEnabled,
    dailyReminderHour,
    dailyReminderMinute,
    weeklySummaryEnabled,
    weeklySummaryWeekday,
    weeklySummaryHour,
    weeklySummaryMinute,
    monthlySummaryEnabled,
    monthlySummaryHour,
    monthlySummaryMinute,
    budgetAlertsEnabled,
    budgetWarningThresholdPercent,
    recurringRemindersEnabled,
    ledgerDueRemindersEnabled,
    ledgerDueReminderHour,
    ledgerDueReminderMinute,
    hideSensitiveAmounts,
  ]);
}

class NotificationPayload {
  final String workspaceId;
  final PayprNotificationType type;
  final PayprNotificationRoute route;
  final String? entityId;

  const NotificationPayload({
    required this.workspaceId,
    required this.type,
    required this.route,
    this.entityId,
  });

  Map<String, dynamic> toJson() => {
    'workspaceId': workspaceId,
    'type': type.name,
    'route': route.name,
    if (entityId != null) 'entityId': entityId,
  };

  String encode() => jsonEncode(toJson());

  static NotificationPayload? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final workspaceId = decoded['workspaceId'] as String?;
      final typeName = decoded['type'] as String?;
      final routeName = decoded['route'] as String?;
      if (workspaceId == null || typeName == null || routeName == null) {
        return null;
      }
      final type = PayprNotificationType.values
          .where((e) => e.name == typeName)
          .firstOrNull;
      final route = PayprNotificationRoute.values
          .where((e) => e.name == routeName)
          .firstOrNull;
      if (type == null || route == null) return null;
      return NotificationPayload(
        workspaceId: workspaceId,
        type: type,
        route: route,
        entityId: decoded['entityId'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}
