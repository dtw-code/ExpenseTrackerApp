import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import 'package:expense_tracker/models/recurring_expense.dart';

/// Schedules the "due tomorrow" reminder for each pending recurring entry,
/// outgoing or incoming.
///
/// One notification per entry, fired at 09:00 on the day before its due date.
/// The whole set is cancelled and re-scheduled whenever the list changes, so
/// edits, payments and deletions never leave a stale reminder behind.
class RecurringReminderService {
  RecurringReminderService._();

  static final RecurringReminderService instance = RecurringReminderService._();

  static const _channelId = 'recurring_expense_channel';
  static const _channelName = 'Recurring Bill Reminders';
  static const _channelDescription =
      'Reminder shown a day before a recurring bill is due.';

  /// Ids handed out by [RecurringExpense.notificationId] live in this range.
  static const _idRangeStart = 20000;
  static const _idRangeEnd = 40000;

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;

    tz.initializeTimeZones();
    await _configureLocalTimezone();

    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
    );

    await _notifications.initialize(settings);
    await _requestPermissions();

    _initialized = true;
  }

  Future<void> _configureLocalTimezone() async {
    try {
      final timezoneName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timezoneName));
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('UTC'));
    }
  }

  Future<void> _requestPermissions() async {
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

  /// Cancels every recurring reminder and schedules the ones still ahead.
  Future<void> syncReminders(List<RecurringExpense> entries) async {
    await initialize();
    await cancelAll();

    final now = DateTime.now();

    for (final entry in entries) {
      if (!entry.isPending) continue;

      final fireAt = entry.reminderTime;
      if (!fireAt.isAfter(now)) continue;

      await _notifications.zonedSchedule(
        entry.notificationId,
        entry.isExpense
            ? '${entry.name} is due tomorrow'
            : '${entry.name} is expected tomorrow',
        entry.isExpense
            ? 'Rs ${entry.amount.toStringAsFixed(2)} due on '
                  '${entry.formattedDueDate}.'
            : 'Rs ${entry.amount.toStringAsFixed(2)} expected on '
                  '${entry.formattedDueDate}.',
        tz.TZDateTime.from(fireAt, tz.local),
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
        payload: 'open_recurring',
      );
    }
  }

  /// Clears only the notifications owned by this service.
  Future<void> cancelAll() async {
    final pending = await _notifications.pendingNotificationRequests();
    for (final request in pending) {
      if (request.id >= _idRangeStart && request.id < _idRangeEnd) {
        await _notifications.cancel(request.id);
      }
    }
  }
}
