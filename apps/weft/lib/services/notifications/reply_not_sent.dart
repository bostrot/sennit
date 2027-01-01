import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'notification_actions.dart' show notificationChatId;
import 'notification_channels.dart';
import 'notification_presentation.dart' show stableNotificationId;
import 'notification_service.dart' show NotificationActivation;

/// What the notice says, and the name of its channel, in the app's language.
typedef ReplyNotSentWords = ({
  String title,
  String body,
  String channel,
  String channelDescription,
});

/// Says that the reply in [activation] was not sent, when it is one.
///
/// Neither what it said nor to whom: a notification is read by whoever picks
/// up the phone. The text is not kept for a later try either, which could
/// send it a second time.
Future<void> showReplyNotSent(
  NotificationActivation activation,
  ReplyNotSentWords words, {
  FlutterLocalNotificationsPlugin? plugin,
}) async {
  final action = activation.actionId ?? '';
  final typed =
      action == WeftNotificationActions.reply &&
      (activation.input ?? '').trim().isNotEmpty;
  if (!typed && !action.startsWith(WeftNotificationActions.aiReplyPrefix)) {
    return;
  }
  final chatId = notificationChatId(activation.payload);
  try {
    DartPluginRegistrant.ensureInitialized();
    const apple = DarwinNotificationDetails(
      threadIdentifier: kOutgoingChannelId,
    );
    await (plugin ?? FlutterLocalNotificationsPlugin()).show(
      id: stableNotificationId('weft.reply-not-sent:$chatId'),
      title: words.title,
      body: words.body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          kOutgoingChannelId,
          words.channel,
          channelDescription: words.channelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: apple,
        macOS: apple,
      ),
      payload: activation.payload.link,
    );
  } on Object catch (error) {
    debugPrint('weft: a notice was not shown (${error.runtimeType})');
  }
}
