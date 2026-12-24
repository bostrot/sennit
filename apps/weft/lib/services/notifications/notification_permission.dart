import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:url_launcher/url_launcher.dart';

import 'push_registration.dart';

/// Whether the system lets Sennit post notifications, without asking the user.
/// Null where that cannot be told.
Future<bool?> notificationsAllowed() async {
  if (!NotificationPlatform.needsPermissionPrompt) return true;
  final plugin = FlutterLocalNotificationsPlugin();
  try {
    final android = plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) return await android.areNotificationsEnabled();
    final ios = plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    final options =
        await (ios?.checkPermissions() ??
            plugin
                .resolvePlatformSpecificImplementation<
                  MacOSFlutterLocalNotificationsPlugin
                >()
                ?.checkPermissions());
    return options?.isEnabled;
  } on Object {
    return null;
  }
}

/// The system's own page for Sennit's notifications: the only place left to
/// allow them once the user has refused.
Future<void> openNotificationSystemSettings() async {
  try {
    if (NotificationPlatform.isAndroid) {
      await const MethodChannel(
        'com.bostrot.weft/sync_control',
      ).invokeMethod<void>('openNotificationSettings');
    } else {
      await launchUrl(
        Uri.parse(
          NotificationPlatform.isIOS
              ? 'app-settings:'
              : 'x-apple.systempreferences:'
                    'com.apple.Notifications-Settings.extension',
        ),
      );
    }
  } on Object {
    // Nothing to open here; the user knows where their settings are.
  }
}
