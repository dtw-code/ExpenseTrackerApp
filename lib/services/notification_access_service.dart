import 'package:flutter/services.dart';

class NotificationAccessService {
  NotificationAccessService._();

  static const MethodChannel _channel = MethodChannel(
    'expense_tracker/sms_permissions',
  );

  static Future<bool> isNotificationAccessGranted() async {
    try {
      final granted =
          await _channel.invokeMethod<bool>('isNotificationAccessGranted');
      return granted ?? false;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> openNotificationAccessSettings() async {
    try {
      await _channel.invokeMethod<bool>('openNotificationAccessSettings');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}
