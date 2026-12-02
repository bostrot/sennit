import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../app/localisation.dart';
import '../background/background_work.dart' show kBackgroundWorkNotificationId;
import 'notification_channels.dart';
import 'notification_presentation.dart';

/// The id the keep-alive's own notification is posted under.
final int kHeadlessActionNotificationId = stableNotificationId(
  'weft.headless-action',
);

/// The longest a headless action holds the foreground service: the forwarded
/// action's own minute, and a cold boot of the Matrix client before it.
const Duration kHeadlessActionCap = Duration(minutes: 3);

/// Keeps the process alive while a headless notification action runs.
///
/// A Reply or Mark read from the car, a watch or the shade arrives as a
/// broadcast, and the receiver returns at once; what is left is a Flutter
/// engine in a process Android regards as cached. A cached process is frozen
/// within seconds and killed when memory is short, and a reply sent from the
/// car is then neither sent nor reported — the driver hears nothing either
/// way. The plugin's foreground service is what holds it up meanwhile.
/// Android lets a notification action start one from the background (the
/// action's PendingIntent carries the exemption, whoever sends it), and
/// defers its notification for ten seconds, so an ordinary reply finishes
/// before anything is shown.
///
/// Best effort: when Android refuses the start, the work runs anyway. When a
/// long job already holds the service (a backup's progress), it is left
/// alone — the process is up, and stopping the service afterwards would end
/// that job's.
Future<T> keepAliveWhile<T>(
  Future<T> Function() work, {
  required String title,
  FlutterLocalNotificationsPlugin? plugin,
}) async {
  final host = _KeepAlive(plugin ?? FlutterLocalNotificationsPlugin());
  final started = await host.start(title);
  final cap = started ? Timer(kHeadlessActionCap, host.stop) : null;
  try {
    return await work();
  } finally {
    cap?.cancel();
    if (started) await host.stop();
  }
}

class _KeepAlive {
  _KeepAlive(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;
  bool _running = false;

  AndroidFlutterLocalNotificationsPlugin? get _android {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    DartPluginRegistrant.ensureInitialized();
    return _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
  }

  Future<bool> start(String title) async {
    final android = _android;
    if (android == null) return false;
    try {
      final active = await android.getActiveNotifications();
      if (active.any((n) => n.id == kBackgroundWorkNotificationId)) {
        return false;
      }
      final l10n = weftPlatformL10n();
      // A foreground service whose channel does not exist crashes on start.
      await android.createNotificationChannel(
        weftNotificationChannels().firstWhere(
          (channel) => channel.id == kBackgroundChannelId,
        ),
      );
      await android.startForegroundService(
        id: kHeadlessActionNotificationId,
        title: title,
        notificationDetails: AndroidNotificationDetails(
          kBackgroundChannelId,
          l10n.notificationChannelBackground,
          channelDescription: l10n.notificationChannelBackgroundDescription,
          importance: Importance.low,
          priority: Priority.low,
          category: AndroidNotificationCategory.progress,
          ongoing: true,
          autoCancel: false,
          silent: true,
          showProgress: true,
          indeterminate: true,
        ),
        startType: AndroidServiceStartType.startNotSticky,
        foregroundServiceTypes: {
          AndroidServiceForegroundType.foregroundServiceTypeDataSync,
        },
      );
      _running = true;
      return true;
    } on PlatformException catch (error) {
      // ForegroundServiceStartNotAllowedException and its kin.
      debugPrint('weft: no foreground service for a headless action: $error');
      return false;
    }
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    final android = _android;
    if (android == null) return;
    try {
      await android.stopForegroundService();
      await android.cancel(id: kHeadlessActionNotificationId);
    } on PlatformException catch (error) {
      debugPrint('weft: headless action service did not stop: $error');
    }
  }
}
