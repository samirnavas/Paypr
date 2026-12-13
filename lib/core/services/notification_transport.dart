import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class NotificationChannelSpec {
  final String id;
  final String name;
  final String description;
  final Importance importance;
  final Priority priority;

  const NotificationChannelSpec({
    required this.id,
    required this.name,
    required this.description,
    this.importance = Importance.defaultImportance,
    this.priority = Priority.defaultPriority,
  });

  static const reminders = NotificationChannelSpec(
    id: 'paypr_reminders',
    name: 'Expense & Due Reminders',
    description:
        'Daily expense, recurring transaction, and ledger due reminders.',
    importance: Importance.high,
    priority: Priority.high,
  );

  static const summaries = NotificationChannelSpec(
    id: 'paypr_summaries',
    name: 'Financial Summaries',
    description: 'Weekly and monthly spending and ledger summaries.',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );

  static const alerts = NotificationChannelSpec(
    id: 'paypr_alerts',
    name: 'Budget Alerts',
    description: 'Alerts when spending approaches or exceeds a budget limit.',
    importance: Importance.high,
    priority: Priority.high,
  );
}

class NotificationActionSpec {
  final String id;
  final String title;
  final bool showsUserInterface;

  const NotificationActionSpec({
    required this.id,
    required this.title,
    this.showsUserInterface = true,
  });
}

class NotificationResponseEvent {
  final String? payload;
  final String? actionId;

  const NotificationResponseEvent({this.payload, this.actionId});
}

typedef NotificationDiagnostics = ({
  bool enabled,
  String mode,
  String timezone,
  DateTime? next,
  int count,
  String? last,
  DateTime? lastAt,
  String? background,
  List<String> blockedChannels,
});

abstract class NotificationTransport {
  Future<bool> initialize({
    required void Function(NotificationResponseEvent event) onResponse,
  });

  Future<bool> requestPermission();

  Future<bool> areNotificationsEnabled();

  Future<void> refreshTimezone();

  Future<void> show({
    required int id,
    required String title,
    required String body,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  });

  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  });

  Future<void> cancel(int id);

  Future<void> cancelAll();

  Future<Set<int>> pendingIds();

  Future<NotificationResponseEvent?> getLaunchEvent();
}

@pragma('vm:entry-point')
void payprBackgroundNotificationResponse(NotificationResponse response) {
  // Handled when the app launches into the foreground via getLaunchEvent().
}

class FlutterLocalNotificationTransport implements NotificationTransport {
  FlutterLocalNotificationTransport({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;
  bool _tzInitialized = false;
  String _timezone = '';
  DateTime? _appleTestAt;

  static const _iosCategoryReminder = 'paypr_reminder_category';
  static const androidAlarms = MethodChannel('paypr/notification_alarms');
  static const _testId = 0;

  bool get _isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);
  bool get usesAndroidAlarms => !kIsWeb && Platform.isAndroid;

  @override
  Future<void> refreshTimezone() async {
    if (!_tzInitialized) {
      tz_data.initializeTimeZones();
      _tzInitialized = true;
    }
    if (!_isSupportedPlatform) return;
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      _timezone = info.identifier;
      tz.setLocalLocation(tz.getLocation(_timezone));
    } catch (_) {
      // One-shot Darwin schedules use an absolute instant in UTC in this case.
      tz.setLocalLocation(tz.UTC);
    }
  }

  @override
  Future<bool> initialize({
    required void Function(NotificationResponseEvent event) onResponse,
  }) async {
    if (!_isSupportedPlatform) return false;
    await refreshTimezone();
    if (_initialized) return true;

    const androidSettings = AndroidInitializationSettings(
      'ic_paypr_notification',
    );
    final darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: [
        DarwinNotificationCategory(
          _iosCategoryReminder,
          actions: [
            DarwinNotificationAction.plain(
              'add_expense',
              'Add Expense',
              options: {DarwinNotificationActionOption.foreground},
            ),
          ],
        ),
      ],
    );

    final settings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
    );

    final ok = await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) {
        onResponse(
          NotificationResponseEvent(
            payload: response.payload,
            actionId: response.actionId,
          ),
        );
      },
      onDidReceiveBackgroundNotificationResponse:
          payprBackgroundNotificationResponse,
    );

    if (Platform.isAndroid) {
      androidAlarms.setMethodCallHandler((call) async {
        if (call.method == 'response') {
          final event = _decodeResponse(call.arguments);
          if (event != null) onResponse(event);
        }
      });
      await androidAlarms.invokeMethod<void>('initialize');
      // Retire the previous plugin-managed Android schedules on upgrade.
      for (final pending in await _plugin.pendingNotificationRequests()) {
        await _plugin.cancel(id: pending.id);
      }
    }

    _initialized = ok ?? true;
    return _initialized;
  }

  @override
  Future<bool> requestPermission() async {
    if (!_isSupportedPlatform) return false;
    if (Platform.isAndroid) {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await android?.requestNotificationsPermission() ?? false;
    }
    if (Platform.isIOS) {
      final ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      return await ios?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
    }
    return false;
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    if (!_isSupportedPlatform) return false;
    if (Platform.isAndroid) {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await android?.areNotificationsEnabled() ?? false;
    }
    if (Platform.isIOS) {
      final ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      final perms = await ios?.checkPermissions();
      return perms?.isEnabled ?? false;
    }
    return false;
  }

  NotificationDetails _details(
    NotificationChannelSpec channel,
    List<NotificationActionSpec> actions,
  ) {
    return NotificationDetails(
      android: AndroidNotificationDetails(
        channel.id,
        channel.name,
        channelDescription: channel.description,
        importance: channel.importance,
        priority: channel.priority,
        visibility: NotificationVisibility.private,
        actions: [
          for (final action in actions)
            AndroidNotificationAction(
              action.id,
              action.title,
              showsUserInterface: action.showsUserInterface,
            ),
        ],
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        categoryIdentifier: actions.isNotEmpty ? _iosCategoryReminder : null,
      ),
      macOS: const DarwinNotificationDetails(presentAlert: true),
    );
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  }) async {
    if (!_isSupportedPlatform) return;
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: _details(channel, actions),
      payload: payload,
    );
  }

  Map<String, Object?> androidOccurrence({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required NotificationChannelSpec channel,
    required String workspace,
    required String user,
    required String rule,
    required String privacy,
    required Duration window,
    String? repeat,
    int intervalCount = 1,
    DateTime? endDate,
    String? skipDate,
    String? payload,
    bool quickAdd = false,
    ({String title, String body})? summary,
    DateTime? calculatedAt,
  }) {
    final local = scheduledAt.toLocal();
    final date = local.toIso8601String();
    // Dart normalizes nonexistent local times during a DST transition. Keep
    // the user's wall-clock hour for the Android receiver's future repeats.
    final ruleFields = rule.split(':');
    final wall = repeat == null || repeat.startsWith('recurring_')
        ? date
        : '${date.split('T').first}T${ruleFields[ruleFields.length - 2].padLeft(2, '0')}:${ruleFields.last.padLeft(2, '0')}:00';
    return {
      'id': id,
      'title': title,
      'body': body,
      'wall': wall,
      'channel': channel.id,
      'workspace': workspace,
      'user': user,
      'rule': rule,
      'privacy': privacy,
      'window': window.inMilliseconds,
      'quickAdd': quickAdd,
      'repeat': ?repeat,
      'intervalCount': intervalCount,
      if (endDate != null)
        'endDate': endDate.toIso8601String().split('T').first,
      'skipDate': ?skipDate,
      'payload': ?payload,
      if (summary != null) ...{
        'cacheWall': wall,
        'calculatedAt': calculatedAt!.millisecondsSinceEpoch,
        'summaryTitle': summary.title,
        'summaryBody': summary.body,
      },
    };
  }

  Future<void> replaceAndroidWorkspace(
    String userId,
    String workspaceId,
    List<Map<String, Object?>> plans, {
    bool budgetAlerts = false,
    bool hideSensitiveAmounts = false,
  }) => androidAlarms.invokeMethod<void>('replaceWorkspace', {
    'user': userId,
    'workspace': workspaceId,
    'plans': plans,
    'budgetAlerts': budgetAlerts,
    'privacy': hideSensitiveAmounts.toString(),
  });

  Future<bool> showAndroidBudgetAlert({
    required int id,
    required String userId,
    required String workspaceId,
    required String occurrence,
    required bool hideSensitiveAmounts,
    required String title,
    required String body,
    required String payload,
  }) async =>
      await androidAlarms.invokeMethod<bool>('budget', {
        'id': id,
        'user': userId,
        'workspace': workspaceId,
        'rule': occurrence,
        'privacy': hideSensitiveAmounts.toString(),
        'title': title,
        'body': body,
        'payload': payload,
      }) ??
      false;

  @override
  Future<Set<int>> pendingIds() async => _isSupportedPlatform
      ? (await _plugin.pendingNotificationRequests())
            .map((item) => item.id)
            .toSet()
      : {};

  Future<void> requestExactAlarmAccess() async {
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestExactAlarmsPermission();
  }

  Future<void> testNotification({required bool scheduled}) async {
    if (usesAndroidAlarms) {
      await androidAlarms.invokeMethod<void>('test', scheduled);
    } else if (scheduled) {
      final at = DateTime.now().add(const Duration(minutes: 1));
      await schedule(
        id: _testId,
        title: 'Paypr notification test',
        body: 'Your scheduled test was delivered.',
        scheduledAt: at,
        channel: NotificationChannelSpec.reminders,
      );
      _appleTestAt = at;
    } else {
      await show(
        id: _testId,
        title: 'Paypr notification test',
        body: 'Your immediate test was delivered.',
        channel: NotificationChannelSpec.reminders,
      );
    }
  }

  Future<NotificationDiagnostics> diagnostics({
    Map<int, DateTime> calendarSchedules = const {},
  }) async {
    await refreshTimezone();
    final data = usesAndroidAlarms
        ? await androidAlarms.invokeMapMethod<String, dynamic>('diagnostics')
        : null;
    DateTime? date(Object? milliseconds) =>
        milliseconds is int && milliseconds > 0
        ? DateTime.fromMillisecondsSinceEpoch(milliseconds)
        : null;
    final pending = data == null ? await pendingIds() : const <int>{};
    final calendarDates = <DateTime>[
      for (final id in pending)
        ?(id == _testId ? _appleTestAt : calendarSchedules[id]),
    ]..sort();
    return (
      enabled: await areNotificationsEnabled(),
      mode:
          data?['mode'] as String? ??
          (_isSupportedPlatform ? 'System scheduled' : 'Unavailable'),
      timezone:
          data?['timezone'] as String? ??
          (_timezone.isEmpty ? DateTime.now().timeZoneName : _timezone),
      next: date(data?['next']) ?? calendarDates.firstOrNull,
      count: data?['count'] as int? ?? pending.length,
      last: data?['last'] as String?,
      lastAt: date(data?['lastAt']),
      background: data?['background'] as String?,
      blockedChannels:
          (data?['blockedChannels'] as List?)?.cast<String>() ?? [],
    );
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required NotificationChannelSpec channel,
    String? payload,
    List<NotificationActionSpec> actions = const [],
  }) async {
    if (!_isSupportedPlatform) return;
    if (!_tzInitialized) await refreshTimezone();
    final target = tz.TZDateTime.from(scheduledAt, tz.local);
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: target,
      notificationDetails: _details(channel, actions),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: payload,
    );
  }

  @override
  Future<void> cancel(int id) async {
    if (!_isSupportedPlatform) return;
    if (usesAndroidAlarms) {
      await androidAlarms.invokeMethod<void>('cancel', {'id': id});
    }
    await _plugin.cancel(id: id);
  }

  @override
  Future<void> cancelAll() async {
    if (!_isSupportedPlatform) return;
    if (usesAndroidAlarms) {
      await androidAlarms.invokeMethod<void>('cancelAll');
    }
    await _plugin.cancelAll();
  }

  @override
  Future<NotificationResponseEvent?> getLaunchEvent() async {
    if (!_isSupportedPlatform) return null;
    if (usesAndroidAlarms) {
      final event = _decodeResponse(
        await androidAlarms.invokeMethod<Object?>('launch'),
      );
      if (event != null) return event;
    }
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final response = details.notificationResponse;
    if (response == null) return null;
    return NotificationResponseEvent(
      payload: response.payload,
      actionId: response.actionId,
    );
  }

  NotificationResponseEvent? _decodeResponse(Object? data) => data is Map
      ? NotificationResponseEvent(
          payload: data['payload'] as String?,
          actionId: data['actionId'] as String?,
        )
      : null;
}
