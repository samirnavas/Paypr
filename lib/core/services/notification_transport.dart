import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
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
    description: 'Daily expense, recurring transaction, and ledger due reminders.',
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

  Future<NotificationResponseEvent?> getLaunchEvent();
}

@pragma('vm:entry-point')
void payprBackgroundNotificationResponse(NotificationResponse response) {
  // Handled when the app launches into the foreground via getLaunchEvent().
}

class FlutterLocalNotificationTransport implements NotificationTransport {
  FlutterLocalNotificationTransport({
    FlutterLocalNotificationsPlugin? plugin,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;
  bool _tzInitialized = false;

  static const _iosCategoryReminder = 'paypr_reminder_category';

  bool get _isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  @override
  Future<void> refreshTimezone() async {
    if (!_tzInitialized) {
      tz_data.initializeTimeZones();
      _tzInitialized = true;
    }
    if (!_isSupportedPlatform) return;
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      // Fall back to UTC if the platform timezone name cannot be resolved.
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
      '@mipmap/ic_launcher',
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
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) {
        for (final channel in const [
          NotificationChannelSpec.reminders,
          NotificationChannelSpec.summaries,
          NotificationChannelSpec.alerts,
        ]) {
          await android.createNotificationChannel(
            AndroidNotificationChannel(
              channel.id,
              channel.name,
              description: channel.description,
              importance: channel.importance,
            ),
          );
        }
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
      return await android?.requestNotificationsPermission() ?? true;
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
      return await android?.areNotificationsEnabled() ?? true;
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
    await refreshTimezone();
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
    await _plugin.cancel(id: id);
  }

  @override
  Future<void> cancelAll() async {
    if (!_isSupportedPlatform) return;
    await _plugin.cancelAll();
  }

  @override
  Future<NotificationResponseEvent?> getLaunchEvent() async {
    if (!_isSupportedPlatform) return null;
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final response = details.notificationResponse;
    if (response == null) return null;
    return NotificationResponseEvent(
      payload: response.payload,
      actionId: response.actionId,
    );
  }
}
