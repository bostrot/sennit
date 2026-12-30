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

/// The words of the reply in [activation]; null when it is no reply.
String? replyTextOf(NotificationActivation activation) {
  final action = activation.actionId ?? '';
  final String? text;
  if (action == WeftNotificationActions.reply) {
    text = activation.input?.trim();
  } else if (action.startsWith(WeftNotificationActions.aiReplyPrefix)) {
    final index = int.tryParse(
      action.substring(WeftNotificationActions.aiReplyPrefix.length),
    );
    text = index == null
        ? null
        : activation.payload.suggestions.elementAtOrNull(index);
  } else {
    text = null;
  }
  return text == null || text.isEmpty ? null : text;
}

int _noticeId(NotificationActivation activation) => stableNotificationId(
  'weft.reply-not-sent:${notificationChatId(activation.payload)}',
);

/// Takes the notice of [showReplyNotSent] down again.
Future<void> cancelReplyNotSent(
  NotificationActivation activation, {
  FlutterLocalNotificationsPlugin? plugin,
}) async {
  try {
    await (plugin ?? FlutterLocalNotificationsPlugin()).cancel(
      id: _noticeId(activation),
    );
  } on Object catch (error) {
    debugPrint('weft: a notice stayed (${error.runtimeType})');
  }
}

/// Says that the reply in [activation] was not sent, or not yet, when it is
/// one.
///
/// Neither what it said nor to whom: a notification is read by whoever picks
/// up the phone. The text is in the chat, see `KeptReplies`.
Future<void> showReplyNotSent(
  NotificationActivation activation,
  ReplyNotSentWords words, {
  FlutterLocalNotificationsPlugin? plugin,
}) async {
  if (replyTextOf(activation) == null) return;
  try {
    DartPluginRegistrant.ensureInitialized();
    const apple = DarwinNotificationDetails(
      threadIdentifier: kOutgoingChannelId,
    );
    await (plugin ?? FlutterLocalNotificationsPlugin()).show(
      id: _noticeId(activation),
      title: words.title,
      body: words.body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          kOutgoingChannelId,
          words.channel,
          channelDescription: words.channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          // Its words change when the reply gets further.
          onlyAlertOnce: true,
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
