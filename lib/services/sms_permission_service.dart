import 'package:flutter/services.dart';

class SmsPermissionService {
  SmsPermissionService._();

  static const MethodChannel _channel = MethodChannel(
    'expense_tracker/sms_permissions',
  );

  static Future<bool> isReceiveSmsGranted() async {
    try {
      final granted = await _channel.invokeMethod<bool>('isReceiveSmsGranted');
      return granted ?? false;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> requestReceiveSmsPermission() async {
    try {
      final granted = await _channel.invokeMethod<bool>('requestReceiveSms');
      return granted ?? false;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }
}
