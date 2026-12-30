import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/notifications/background_actions.dart';
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/kept_replies.dart';
import 'package:weft/services/notifications/notification_actions.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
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
    late KeptReplies kept;
    setUp(() {
      stores = WeftStores.inMemory();
      kept = KeptReplies(stores.settings);
    });
    tearDown(() => stores.dispose());

    const room = '!club:example.org';
    const key = '${StoreSyncLocal.draftPrefix}$room';
    String? draft() => stores.settings.getString(key);

    String keep(String text) {
      final id = KeptReplies.newId();
      kept.keep(
        NotificationActivation(
          payload: replyTo(room, text).payload,
          sendId: id,
        ),
        text,
      );
      return id;
    }

    test('are not in the chat while they are being sent', () {
      final id = keep('on my way');
      expect(kept.takeUnsent([room]), isNull);
      expect(draft(), isNull);
      kept.giveUp(id);
      expect(kept.takeUnsent([room]), 'on my way');
      expect(draft(), 'on my way');
      expect(kept.all, isEmpty);
      expect(kept.takeUnsent([room]), isNull);
      expect(draft(), 'on my way');
    });

    test('go below what was being written, in order', () {
      stores.settings.setString(key, 'half a thought');
      [keep('one'), keep('two')].forEach(kept.giveUp);
      expect(kept.takeUnsent(['!other:example.org']), isNull);
      expect(kept.takeUnsent([room]), 'one\ntwo');
      expect(draft(), 'half a thought\none\ntwo');
    });

    test('of two replies are apart, whichever is out first', () {
      final one = keep('one'), two = keep('two');
      kept
        ..taken(one)
        ..forget(one)
        ..taken(two)
        ..forget(two);
      expect(kept.all, isEmpty);
    });

    test('are kept when the same words went out before', () {
      final first = keep('ok'), second = keep('ok');
      kept
        ..taken(first)
        ..forget(first)
        ..giveUp(second);
      expect(kept.takeUnsent([room]), 'ok');
      expect(draft(), 'ok');
    });

    test('in the queue never come to the chat as well', () {
      final id = keep('on my way');
      kept
        ..taken(id)
        ..giveUp(id);
      expect(kept.of(id)!.state, KeptReplyState.queued);
      expect(kept.takeUnsent([room]), isNull);
    });
  });

  group('in a process Android does not keep running,', () {
    late BackgroundDevice device;
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      device = BackgroundDevice();
    });
    tearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      // The next test has a device, and an index, of its own.
      await releaseHeadlessStores();
      device.dispose();
    });

    /// What is left of a reply that the app answers with [app].
    Future<List<(String, KeptReplyState)>> reply(
      Future<NotificationActionResult> Function(
        NotificationActivation,
        KeptReplies,
      )?
      app,
    ) async {
      final stores = await WeftStores.open();
      addTearDown(stores.dispose);
      final kept = KeptReplies(stores.settings);
      if (app != null) {
        final server = NotificationActionServer.serve(
          (reply) => app(reply, kept),
        );
        addTearDown(server.close);
      }
      await act(WeftNotificationActions.reply, input: 'on my way');
      return [for (final reply in kept.all) (reply.text, reply.state)];
    }

    test('a reply nobody took waits for its chat', () async {
      debugBackgroundSession =
          ({required databaseKeys, required mayStartOver}) =>
              throw StateError('does not open');
      addTearDown(() => debugBackgroundSession = null);
      expect(await reply(null), [('on my way', KeptReplyState.unsent)]);
      expect(device.shown, hasLength(1));
    });

    test('one that could not be sent does, and is told at once', () async {
      expect(await reply((_, _) async => NotificationActionResult.failed), [
        ('on my way', KeptReplyState.unsent),
      ]);
      expect(device.shown, hasLength(1));
      expect(device.titles, [weftPlatformL10n().replyNotSentNoticeTitle]);
    });

    test('one that is out leaves nothing', () async {
      expect(
        await reply((_, _) async => NotificationActionResult.replied),
        isEmpty,
      );
      expect(device.shown, isEmpty);
    });

    test('one in the queue is said to wait, not to be sent again', () async {
      expect(
        await reply((reply, kept) async {
          kept.taken(reply.sendId!);
          // Longer than a process lives that nothing keeps running.
          await Future<void>.delayed(
            kUnprotectedReplyNotice + const Duration(seconds: 2),
          );
          expect(device.bodies, [weftPlatformL10n().replyWaitingNoticeBody]);
          return NotificationActionResult.replied;
        }),
        [('', KeptReplyState.queued)],
      );
      expect(device.bodies, [weftPlatformL10n().replyWaitingNoticeBody]);
    });

    test('one that takes long says so, until it is out', () async {
      expect(
        await reply((reply, kept) async {
          await Future<void>.delayed(
            kUnprotectedReplyNotice + const Duration(seconds: 2),
          );
          expect(device.bodies, [weftPlatformL10n().replyOpenNoticeBody]);
          return NotificationActionResult.replied;
        }),
        isEmpty,
      );
      expect(device.cancelled, isNotEmpty);
    });
  });

  test('says nothing about other actions', () async {
    await act(WeftNotificationActions.markRead);
    await act(WeftNotificationActions.reply, input: ' ');
    expect(shown, isEmpty);
  });
}
