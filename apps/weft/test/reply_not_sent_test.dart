import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

/// A reply nobody could take: no app is open, and nothing opens here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final shown = <Map<Object?, Object?>>[];

  setUp(() {
    shown.clear();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async {
            if (call.method == 'show') shown.add(call.arguments as Map);
            return null;
          },
        );
  });

  Future<void> act(String actionId, {String? input}) =>
      runBackgroundNotificationAction(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: actionId,
          input: input,
          payload: const NotificationPayload(
            link: 'weft://chat/!club:example.org',
            chatId: '!club:example.org',
            roomId: '!club:example.org',
            eventId: r'$asked',
            network: ChatNetwork.matrix,
          ).encode(),
        ),
      );

  test('says that a reply was not sent, and not what it said', () async {
    await act(WeftNotificationActions.reply, input: 'on my way');
    final l10n = weftPlatformL10n();
    expect(shown, hasLength(1));
    expect(shown.single['title'], l10n.replyNotSentNoticeTitle);
    expect(shown.single['body'], l10n.replyNotSentNoticeBody);
    expect(shown.single['payload'], 'weft://chat/!club:example.org');
    expect('${shown.single}', isNot(contains('on my way')));
  });

  test('says nothing about other actions', () async {
    await act(WeftNotificationActions.markRead);
    await act(WeftNotificationActions.reply, input: ' ');
    expect(shown, isEmpty);
  });
}
