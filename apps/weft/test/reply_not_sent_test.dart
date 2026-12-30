import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/reply_not_sent.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import 'support/background_process.dart';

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

  group('the words of a reply', () {
    late WeftStores stores;
    setUp(() => stores = WeftStores.inMemory());
    tearDown(() => stores.dispose());

    const key = '${StoreSyncLocal.draftPrefix}!club:example.org';
    final reply = replyTo('!club:example.org', 'on my way');

    test('wait in the chat until they are out', () {
      final takeOut = keepReplyAsDraft(reply, stores.settings);
      expect(stores.settings.getString(key), 'on my way');
      takeOut!();
      expect(stores.settings.getString(key), isNull);
    });

    test('go below what was being written, once', () {
      stores.settings.setString(key, 'half a thought');
      final takeOut = keepReplyAsDraft(reply, stores.settings);
      keepReplyAsDraft(reply, stores.settings);
      expect(stores.settings.getString(key), 'half a thought\non my way');
      takeOut!();
      expect(stores.settings.getString(key), 'half a thought');
    });

    test('stay when the user has gone on writing', () {
      final takeOut = keepReplyAsDraft(reply, stores.settings);
      stores.settings.setString(key, 'on my way, 5 min');
      takeOut!();
      expect(stores.settings.getString(key), 'on my way, 5 min');
    });
  });

  test('a reply in a process Android does not keep running, that nobody took, '
      'is in its chat', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final device = BackgroundDevice();
    addTearDown(device.dispose);
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) =>
        throw StateError('does not open');
    addTearDown(() => debugBackgroundSession = null);
    await act(WeftNotificationActions.reply, input: 'on my way');
    final stores = await WeftStores.open();
    addTearDown(stores.dispose);
    expect(
      stores.settings.getString(
        '${StoreSyncLocal.draftPrefix}!club:example.org',
      ),
      'on my way',
    );
    expect(device.shown, isNotEmpty);
  });

  test('says nothing about other actions', () async {
    await act(WeftNotificationActions.markRead);
    await act(WeftNotificationActions.reply, input: ' ');
    expect(shown, isEmpty);
  });
}
