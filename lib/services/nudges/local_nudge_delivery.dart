/// The platform half: the same notification plumbing the recurring
/// reminders use, on a different channel and a different id range.
///
/// Nothing here decides anything. It cancels what this layer owns, and
/// schedules or shows what the planner composed.
library;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_service.dart';

class LocalNudgeDelivery implements NudgeDelivery {
  LocalNudgeDelivery._();

  static final LocalNudgeDelivery instance = LocalNudgeDelivery._();

  static const _channelId = 'finance_nudges_channel';
  static const _channelName = 'Money summaries';
  static const _channelDescription =
      'Occasional summaries and reminders about your own money.';

  /// The recurring reminders own 20000–40000; these start after them.
  static const idRangeStart = 40000;
  static const idRangeEnd = 41000;

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;

    tz.initializeTimeZones();
    try {
      tz.setLocalLocation(
        tz.getLocation(await FlutterTimezone.getLocalTimezone()),
      );
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('UTC'));
    }

    await _notifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(),
      ),
    );
    _initialized = true;
  }

  /// Asked for only when the user turns one of these on, because that is
  /// the moment the permission is actually for.
  Future<void> requestPermission() async {
    await initialize();
    await _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    await _notifications
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >()
        ?.requestPermissions(alert: true, badge: true, sound: true);
  }

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDescription,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
    iOS: DarwinNotificationDetails(),
  );

  @override
  Future<void> cancelAll() async {
    await initialize();
    for (final request in await _notifications.pendingNotificationRequests()) {
      if (request.id >= idRangeStart && request.id < idRangeEnd) {
        await _notifications.cancel(request.id);
      }
    }
  }

  @override
  Future<void> schedule(Nudge nudge) async {
    await initialize();
    await _notifications.zonedSchedule(
      nudge.id,
      nudge.title,
      nudge.body,
      tz.TZDateTime.from(nudge.when, tz.local),
      _details,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: 'nudge:${nudge.kind.name}',
    );
  }

  @override
  Future<void> show(Nudge nudge) async {
    await initialize();
    await _notifications.show(
      nudge.id,
      nudge.title,
      nudge.body,
      _details,
      payload: 'nudge:${nudge.kind.name}',
    );
  }
}
