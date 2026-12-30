import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:weft_keep_alive/weft_keep_alive.dart';

import 'notification_channels.dart';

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
/// way. A foreground service is what holds it up meanwhile. Android lets a
/// notification action start one from the background (the action's
/// PendingIntent carries the exemption, whoever sends it), and defers its
/// notification for ten seconds, so an ordinary reply finishes before
/// anything is shown.
///
/// It is a service of its own (`packages/weft_keep_alive`), of the kind that
/// has no daily limit: long tasks may have used that up, and one of theirs may
/// be gone before the reply is out.
///
/// When Android refuses the start, the work runs anyway, inside [unprotected]:
/// it may then end at any moment without a word.
Future<T> keepAliveWhile<T>(
  Future<T> Function() work, {
  required String title,
  Future<T> Function(Future<T> Function() work)? unprotected,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return work();
  DartPluginRegistrant.ensureInitialized();
  await _createChannel();
  final host = KeepAlive();
  final held = await host.start(channelId: kBackgroundChannelId, title: title);
  final cap = Timer(kHeadlessActionCap, () => unawaited(host.stop()));
  try {
    if (!held && unprotected != null) return await unprotected(work);
    return await work();
  } finally {
    cap.cancel();
    await host.stop();
  }
}

/// A foreground service whose channel does not exist crashes on start.
Future<void> _createChannel() async {
  try {
    await FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(
          weftNotificationChannels().firstWhere(
            (channel) => channel.id == kBackgroundChannelId,
          ),
        );
  } on PlatformException catch (error) {
    debugPrint('weft: no channel for a headless action: ${error.code}');
  }
}
