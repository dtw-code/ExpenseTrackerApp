import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import 'package:expense_tracker/data/expense_repository.dart';

class NoExpenseReminderService {
  NoExpenseReminderService._();

  static final NoExpenseReminderService instance = NoExpenseReminderService._();

  static const _notificationId = 9001;
  static const _channelId = 'no_expense_reminder_channel';
  static const _channelName = 'No Expense Reminder';
  static const _channelDescription =
      'Reminder shown at 9 PM if no expense was added for the day.';

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;

    tz.initializeTimeZones();
    await _configureLocalTimezone();

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    const iosSettings = DarwinInitializationSettings();

    const settings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _notifications.initialize(settings);
    await _requestNotificationPermissions();

    _initialized = true;
  }

  Future<void> _configureLocalTimezone() async {
    try {
      final timezoneName = await FlutterTimezone.getLocalTimezone();
      final location = tz.getLocation(timezoneName);
      tz.setLocalLocation(location);
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('UTC'));
    }
  }

  Future<void> _requestNotificationPermissions() async {
    final androidImplementation = _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await androidImplementation?.requestNotificationsPermission();

    final iosImplementation = _notifications
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    await iosImplementation?.requestPermissions(
      alert: true,
      badge: true,
      sound: true,
    );
  }

  // Feature: Schedule the next 9 PM reminder if user has no expense for today.
  Future<void> scheduleNoExpenseReminderIfNeeded({
    required ExpenseRepository repository,
  }) async {
    await initialize();

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final hasExpenseToday = await repository.hasExpensesOnDate(today);

    final triggerTime = _nextReminderTime(
      now: now,
      hasExpenseToday: hasExpenseToday,
    );

    await _notifications.cancel(_notificationId);

    await _notifications.zonedSchedule(
      _notificationId,
      'No expense added today',
      'Tap to open your expense list.',
      tz.TZDateTime.from(triggerTime, tz.local),
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
      payload: 'open_expenses',
    );
  }

  DateTime _nextReminderTime({
    required DateTime now,
    required bool hasExpenseToday,
  }) {
    final todayNinePm = DateTime(now.year, now.month, now.day, 21);

    if (!hasExpenseToday && now.isBefore(todayNinePm)) {
      return todayNinePm;
    }

    return DateTime(now.year, now.month, now.day + 1, 21);
  }
}
