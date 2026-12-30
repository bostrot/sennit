import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../sync/store_sync_local.dart' show StoreSyncLocal;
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

/// Puts the reply in [activation] into its chat's draft, below what is there,
/// so that opening the chat has it ready. Never sent from there by itself,
/// which could send it a second time.
///
/// Gives what takes it out again, once it did go; null when nothing was kept.
void Function()? keepReplyAsDraft(
  NotificationActivation activation,
  SettingsStore settings,
) {
  final text = replyTextOf(activation);
  final chatId = notificationChatId(activation.payload);
  if (text == null || chatId.isEmpty) return null;
  final key = '${StoreSyncLocal.draftPrefix}$chatId';
  final before = settings.getString(key);
  // Kept already, by an earlier try.
  if (before == text || (before?.endsWith('\n$text') ?? false)) return () {};
  final kept = before == null ? text : '$before\n$text';
  settings.setString(key, kept);
  return () {
    // Written on meanwhile: the user has seen it, and decides.
    if (settings.getString(key) != kept) return;
    before == null ? settings.remove(key) : settings.setString(key, before);
  };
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

/// Says that the reply in [activation] was not sent, when it is one.
///
/// Neither what it said nor to whom: a notification is read by whoever picks
/// up the phone. The text waits in the chat ([keepReplyAsDraft]).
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
