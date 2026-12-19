import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_notify/weft_notify.dart' show notificationLinkFor;

import '../../app/localisation.dart';
import '../notifications/notification_channels.dart'
    show kCallRingtoneUri, kCallVibrationPattern, kCallsChannelId;
import '../notifications/notification_presentation.dart';
import 'headless_call_ringer.dart';

/// The id `CallNotifications.kt` posts its ringing notification under.
///
/// Shared on purpose: once the app is up and reports the call to Telecom, the
/// native notification — the one with Answer and Decline — replaces this one
/// in place, and its dismissal takes this one down too.
const int kIncomingCallNotificationId = 0x7CA11;

/// `Notification.FLAG_INSISTENT`: the sound repeats until the notification is
/// answered or cancelled, which is what makes a notification a ringing phone.
const int _flagInsistent = 4;

/// [CallRingSurface] as an Android full-screen call notification, posted from
/// the headless stack where there is no Telecom bridge to post through.
///
/// Tapping it — or the full-screen intent, on a locked phone — opens the
/// conversation; the app reads the invite back ([pendingCallSignals]) and
/// rings in its own call UI from there.
class CallRingNotification implements CallRingSurface {
  CallRingNotification({
    required String Function(PendingCallInvite invite) callerName,
    required String Function(PendingCallInvite invite) chatId,
    FlutterLocalNotificationsPlugin? plugin,
    DateTime Function()? clock,
  }) : _callerName = callerName,
       _chatId = chatId,
       _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
       _clock = clock ?? DateTime.now;

  final String Function(PendingCallInvite invite) _callerName;
  final String Function(PendingCallInvite invite) _chatId;
  final FlutterLocalNotificationsPlugin _plugin;
  final DateTime Function() _clock;

  @override
  Future<void> ring(PendingCallInvite invite) async {
    final l10n = weftPlatformL10n();
    final chatId = _chatId(invite);
    final remaining = invite.expiresAt.difference(_clock());
    if (remaining <= Duration.zero) return;
    await _plugin.show(
      id: kIncomingCallNotificationId,
      title: _callerName(invite),
      body: invite.video
          ? l10n.callStatusIncomingVideo
          : l10n.callStatusIncoming,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          kCallsChannelId,
          l10n.notificationChannelCalls,
          channelDescription: l10n.notificationChannelCallsDescription,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.call,
          fullScreenIntent: true,
          ongoing: true,
          autoCancel: false,
          visibility: NotificationVisibility.public,
          // The channel's sound; repeated here for Android 7 and older,
          // which take it from the notification.
          sound: const UriAndroidNotificationSound(kCallRingtoneUri),
          audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
          vibrationPattern: kCallVibrationPattern,
          // Gone by itself when the caller stops waiting, even if no hangup
          // ever reaches this phone.
          timeoutAfter: remaining.inMilliseconds,
          additionalFlags: Int32List.fromList(const [_flagInsistent]),
        ),
      ),
      payload: NotificationPayload(
        link: notificationLinkFor(chatId),
        chatId: chatId,
        roomId: invite.roomId,
        eventId: invite.eventId ?? '',
        network: ChatNetwork.matrix,
      ).encode(),
    );
  }

  @override
  Future<void> stop() => _plugin.cancel(id: kIncomingCallNotificationId);
}
