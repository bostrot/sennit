import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/services/notifications/background_actions.dart';
import 'package:weft/services/notifications/notification_actions.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft/services/siri/siri_messaging.dart';
import 'package:weft_call/weft_call.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

/// Android Auto and CarPlay: the parts of both that can be held without a car.
///
/// Android Auto reads notifications and answers through two headless actions;
/// CarPlay reads through Siri. What is pinned here is everything on Sennit's
/// side of those two seams — the manifest entries the head unit looks for, the
/// notification the car reads and the two actions it answers through, the
/// relay that gets a headless action to a live Matrix client, the action
/// handler that sends the reply and the receipt, and what Siri is given to
/// read and asked to send.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android Auto manifest', () {
    late String manifest;

    setUpAll(() {
      manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
    });

    test('declares Sennit a notification app for the car', () {
      expect(manifest, contains('com.google.android.gms.car.application'));
      expect(manifest, contains('@xml/automotive_app_desc'));
      final descriptor = File(
        'android/app/src/main/res/xml/automotive_app_desc.xml',
      ).readAsStringSync();
      expect(descriptor, contains('<uses name="notification"/>'));
      // Only notifications: a messaging app has no car UI of its own, and
      // `sms` would claim the default-SMS role's notifications too.
      expect(descriptor, isNot(contains('template')));
      expect(descriptor, isNot(contains('name="sms"')));
    });

    test('has the receiver headless actions are delivered to', () {
      // The plugin does not declare it; without it Reply and Mark read from
      // the car are broadcasts to nobody.
      expect(
        manifest,
        contains(
          'com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver',
        ),
      );
    });
  });

  group('the notification the car reads', () {
    AndroidNotificationDetails android({bool isGroup = false}) =>
        NotificationPresentation.forMessage(
          content: _content(),
          isGroup: isGroup,
          conversation: [_content()],
          avatarPaths: {r'$event_1': '/cache/grace.img'},
        ).details.android!;

    test('is a MessagingStyle conversation with a keyed sender', () {
      final details = android();
      final style = details.styleInformation! as MessagingStyleInformation;
      expect(details.category, AndroidNotificationCategory.message);
      expect(style.person.key, kSelfPersonKey);
      expect(style.groupConversation, isFalse);
      final sender = style.messages!.single.person!;
      expect(sender.name, 'Grace (WhatsApp)');
      expect(sender.key, isNotNull);
      expect(sender.icon, isNotNull);
      // The large icon is the conversation image in the car.
      expect(details.largeIcon, isNotNull);
    });

    test('a group says so and is titled', () {
      final style =
          android(isGroup: true).styleInformation! as MessagingStyleInformation;
      expect(style.groupConversation, isTrue);
      expect(style.conversationTitle, 'Grace');
    });

    test('Reply: semantic reply, one RemoteInput, no UI', () {
      final reply = android().actions!.singleWhere(
        (a) => a.semanticAction == SemanticAction.reply,
      );
      expect(reply.id, WeftNotificationActions.reply);
      expect(reply.showsUserInterface, isFalse);
      expect(reply.inputs, hasLength(1));
      expect(reply.inputs.single.allowFreeFormInput, isTrue);
    });

    test('Mark as read: semantic mark-as-read, no input, no UI', () {
      final markRead = android().actions!.singleWhere(
        (a) => a.semanticAction == SemanticAction.markAsRead,
      );
      expect(markRead.id, WeftNotificationActions.markRead);
      expect(markRead.showsUserInterface, isFalse);
      expect(markRead.inputs, isEmpty);
    });

    test('no other action claims a car semantic or opens the phone', () {
      final others = android().actions!.where(
        (a) =>
            a.semanticAction != SemanticAction.reply &&
            a.semanticAction != SemanticAction.markAsRead,
      );
      for (final action in others) {
        expect(action.semanticAction, SemanticAction.none, reason: action.id);
        expect(action.showsUserInterface, isFalse, reason: action.id);
      }
    });

    test("the user's own reply is a line without a sender", () {
      final reply = NotificationContent(
        eventId: 'reply:1',
        roomId: '!wa:example.org',
        groupKey: 'merged:contact_1',
        title: 'Grace',
        body: 'on my way',
        senderName: 'You',
        timestamp: DateTime.utc(2026, 1, 15, 21, 1),
        network: ChatNetwork.whatsapp,
        deepLink: notificationLinkFor('merged:contact_1'),
      );
      final details = NotificationPresentation.forMessage(
        content: reply,
        conversation: [_content(), reply],
        ownEventIds: {'reply:1'},
        silent: true,
        update: true,
      ).details.android!;
      final style = details.styleInformation! as MessagingStyleInformation;
      expect(style.messages!.first.person!.name, 'Grace (WhatsApp)');
      expect(style.messages!.last.person, isNull);
      expect(details.silent, isTrue);
      expect(details.onlyAlertOnce, isTrue);
    });
  });

  group('CarPlay and Siri signing', () {
    test('the app is signed with the Siri and CarPlay entitlements', () {
      final entitlements = File(
        'ios/Runner/Runner.entitlements',
      ).readAsStringSync();
      for (final key in const [
        'com.apple.developer.siri',
        'com.apple.developer.carplay-communication',
      ]) {
        expect(
          entitlements,
          matches(RegExp('<key>${RegExp.escape(key)}</key>\\s*<true/>')),
          reason: key,
        );
      }
    });

    test('every Runner configuration uses that entitlements file', () {
      final project = File(
        'ios/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      expect(
        RegExp(
          'CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;',
        ).allMatches(project),
        hasLength(3),
      );
    });

    test('the CarPlay template scene is declared', () {
      // App Review rejects a CarPlay communication app that never sets a
      // root template, and one with calls that does not take
      // INStartCallIntent.
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(
        plist,
        contains('<key>CPTemplateApplicationSceneSessionRoleApplication</key>'),
      );
      expect(
        plist,
        contains(
          r'<string>$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate</string>',
        ),
      );
      final intents = RegExp(
        '<key>INIntentsSupported</key>\\s*<array>(.*?)</array>',
        dotAll: true,
      ).firstMatch(plist)!.group(1)!;
      for (final intent in const [
        'INSendMessageIntent',
        'INSearchForMessagesIntent',
        'INSetMessageAttributeIntent',
        'INStartCallIntent',
      ]) {
        expect(intents, contains('<string>$intent</string>'), reason: intent);
      }
      // The window is built in code, on the engine CarPlay may have started.
      expect(plist, isNot(contains('UISceneStoryboardFile')));
      final carPlay = File('ios/Runner/CarPlay.swift').readAsStringSync();
      expect(carPlay, contains('setRootTemplate'));
    });
  });

  group('the headless action relay', () {
    const name = 'weft.test.notification_actions';
    NotificationActionServer? server;

    tearDown(() {
      server?.close();
      server = null;
      IsolateNameServer.removePortNameMapping(name);
    });

    test('with no live client, the background isolate does the work', () async {
      final result = await forwardNotificationAction(
        _activation(WeftNotificationActions.markRead),
        name: name,
      );
      expect(result, isNull);
    });

    test('a reply from the car runs on the live client', () async {
      final received = <NotificationActivation>[];
      server = NotificationActionServer.serve((activation) async {
        received.add(activation);
        return NotificationActionResult.replied;
      }, name: name);

      final result = await forwardNotificationAction(
        _activation(WeftNotificationActions.reply, input: 'on my way'),
        name: name,
      );

      expect(result, NotificationActionResult.replied);
      expect(received.single.actionId, WeftNotificationActions.reply);
      expect(received.single.input, 'on my way');
      expect(received.single.payload.chatId, 'merged:contact_1');
      expect(received.single.payload.roomId, '!wa:example.org');
    });

    test('a client that died is not waited on forever', () async {
      // A registration left behind by an isolate that has gone: the lookup
      // still finds a port, and nobody answers on it.
      final dead = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(dead.sendPort, name);

      final result = await forwardNotificationAction(
        _activation(WeftNotificationActions.markRead),
        name: name,
        acceptWithin: const Duration(milliseconds: 100),
      );
      expect(result, isNull);
    });

    test('a slow send is not retried by a second client', () async {
      server = NotificationActionServer.serve(
        (_) => Future.delayed(
          const Duration(seconds: 1),
          () => NotificationActionResult.replied,
        ),
        name: name,
      );

      final result = await forwardNotificationAction(
        _activation(WeftNotificationActions.reply, input: 'hi'),
        name: name,
        finishWithin: const Duration(milliseconds: 100),
      );
      // Failed, not null: null would make the caller boot a client and send
      // the reply a second time.
      expect(result, NotificationActionResult.failed);
    });

    test('an activation crosses the boundary whole', () {
      final activation = _activation(
        WeftNotificationActions.reply,
        input: 'yes',
      );
      final back = decodeActivation(encodeActivation(activation))!;

      expect(back.actionId, activation.actionId);
      expect(back.input, activation.input);
      expect(back.payload, activation.payload);
    });
  });

  group('the headless actions themselves', () {
    late _Repository repository;
    late List<String> dismissed;
    late NotificationActionHandler handler;

    setUp(() {
      repository = _Repository();
      dismissed = [];
      handler = NotificationActionHandler(
        repository: repository,
        muteChat: (_, {DateTime? until}) {},
        dismiss: (chatId) async => dismissed.add(chatId),
      );
    });

    test('reply sends, sends the read receipt, and clears the row', () async {
      final result = await handler.handle(
        _activation(WeftNotificationActions.reply, input: ' on my way '),
      );

      expect(result, NotificationActionResult.replied);
      expect(repository.sent, [('merged:contact_1', 'on my way')]);
      expect(repository.markedRead, ['merged:contact_1']);
      expect(dismissed, ['merged:contact_1']);
    });

    test('on Android a reply redraws the row before the receipt', () async {
      final order = <String>[];
      final redrawn = <(String, String)>[];
      final android = NotificationActionHandler(
        repository: _Repository(onMarkRead: () => order.add('receipt')),
        muteChat: (_, {DateTime? until}) {},
        dismiss: (chatId) async => dismissed.add(chatId),
        showReply: (payload, reply) async {
          order.add('redraw');
          redrawn.add((payload.chatId, reply));
        },
      );

      final result = await android.handle(
        _activation(WeftNotificationActions.reply, input: 'on my way'),
      );

      expect(result, NotificationActionResult.replied);
      // The receipt makes the chat read, which takes a row down unless it
      // already shows the answer.
      expect(order, ['redraw', 'receipt']);
      expect(redrawn, [('merged:contact_1', 'on my way')]);
      expect(dismissed, isEmpty);
    });

    test('a reply that fails leaves the row as it was', () async {
      final redrawn = <String>[];
      final android = NotificationActionHandler(
        repository: _Repository(failSend: true),
        muteChat: (_, {DateTime? until}) {},
        dismiss: (chatId) async => dismissed.add(chatId),
        showReply: (_, reply) async => redrawn.add(reply),
      );

      final result = await android.handle(
        _activation(WeftNotificationActions.reply, input: 'on my way'),
      );

      expect(result, NotificationActionResult.failed);
      expect(redrawn, isEmpty);
      expect(dismissed, isEmpty);
    });

    test('mark read sends the receipt and clears the row', () async {
      final result = await handler.handle(
        _activation(WeftNotificationActions.markRead),
      );

      expect(result, NotificationActionResult.markedRead);
      expect(repository.sent, isEmpty);
      expect(repository.markedRead, ['merged:contact_1']);
      expect(dismissed, ['merged:contact_1']);
    });

    test('a background engine response maps to the same activation', () {
      final payload = NotificationPayload.forContent(_content()).encode();
      final activation = LocalNotificationSink.activationFor(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: WeftNotificationActions.reply,
          input: 'ok',
          payload: payload,
        ),
      )!;

      expect(activation.isTap, isFalse);
      expect(activation.input, 'ok');
      expect(activation.payload.chatId, 'merged:contact_1');
    });
  });

  group('Siri', () {
    final policy = NotificationPolicy();

    test('reads the latest unread message per conversation, newest first', () {
      final rows = siriUnreadMessages(
        [
          _chat('a', 'Anna', unread: 2, at: 10, body: 'see you'),
          _chat('b', 'Ben', unread: 0, at: 20, body: 'read already'),
          _chat('c', 'Climbing', unread: 1, at: 30, body: 'rope?', group: true),
          _chat('d', 'Dora', unread: 1, at: 40, body: 'mine', own: true),
          _chat('e', 'Eve', unread: 1, at: 50, body: 'muted', muted: true),
        ],
        policy,
        WeftNotifyStrings.english,
      );

      expect(rows.map((r) => r['chatId']), ['c', 'a']);
      expect(rows.first['isGroup'], isTrue);
      expect(rows.first['text'], 'rope?');
      expect(rows.last['senderName'], 'Anna');
      expect(rows.last['unreadCount'], 2);
    });

    test('with previews off, Siri says who wrote and nothing more', () {
      final rows = siriUnreadMessages(
        [_chat('a', 'Anna', unread: 1, at: 10, body: 'the door code is 4711')],
        policy.copyWith(showPreviews: false),
        WeftNotifyStrings.english,
      );

      expect(rows.single['text'], WeftNotifyStrings.english.hiddenPreview);
      expect(rows.single.values, isNot(contains('the door code is 4711')));
    });

    test('a spoken name finds the conversation, exact match first', () {
      final matches = siriRecipientMatches([
        _chat('1', 'Annabel Lee'),
        _chat('2', 'Anna'),
        _chat('3', 'Hanna'),
        _chat('4', 'Anna (old)', archived: true),
        _chat('5', 'Ben'),
      ], 'anna');

      expect(matches.map((m) => m['chatId']), ['2', '1', '3']);
      expect(siriRecipientMatches([_chat('1', 'Anna')], '  '), isEmpty);
    });

    test('a dictated reply is sent and the chat read', () async {
      final repository = _Repository();
      final siri = SiriMessaging(
        repository: repository,
        chats: () => const [],
        policy: () => policy,
        words: () => WeftNotifyStrings.english,
      );

      final sent = await siri.handle(
        const MethodCall('send', {'chatId': 'merged:anna', 'text': ' hi '}),
      );
      await Future<void>.delayed(Duration.zero);

      expect(sent, isTrue);
      expect(repository.sent, [('merged:anna', 'hi')]);
      expect(repository.markedRead, ['merged:anna']);
    });

    test('Siri is asked for only while the answer is undecided', () async {
      const channel = MethodChannel('weft.test.siri');
      final calls = <String>[];
      var status = 'notDetermined';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'requestAuthorization') status = 'authorized';
            return status;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      expect(await requestSiriAuthorization(channel: channel), 'authorized');
      expect(await requestSiriAuthorization(channel: channel), isNull);
      expect(calls, [
        'authorizationStatus',
        'requestAuthorization',
        'authorizationStatus',
      ]);
    });

    test('an empty dictation sends nothing', () async {
      final repository = _Repository();
      final siri = SiriMessaging(
        repository: repository,
        chats: () => const [],
        policy: () => policy,
        words: () => WeftNotifyStrings.english,
      );

      expect(
        await siri.handle(
          const MethodCall('send', {'chatId': 'a', 'text': '  '}),
        ),
        isFalse,
      );
      expect(repository.sent, isEmpty);
    });

    test('a conversation tapped in CarPlay is read even when read', () {
      final rows = siriConversationMessages(
        [
          _chat('a', 'Anna', unread: 0, at: 10, body: 'see you'),
          _chat('b', 'Ben', unread: 3, at: 20, body: 'hi'),
        ],
        {'a'},
        policy,
        WeftNotifyStrings.english,
      );

      expect(rows.single['chatId'], 'a');
      expect(rows.single['text'], 'see you');
    });

    test('CarPlay lists recent conversations, newest first', () {
      final rows = carPlayChatRows(
        [
          _chat('a', 'Anna', unread: 2, at: 10, body: 'see you'),
          _chat('b', 'Ben', at: 30, body: 'ok', muted: true),
          _chat('c', 'Climbing', at: 20, body: 'rope?', group: true),
          _chat('d', 'Dora', at: 40, archived: true),
        ],
        policy.copyWith(showPreviews: false),
        WeftNotifyStrings.english,
        callable: (chat) => !chat.isGroup,
      );

      expect(rows.map((r) => r['chatId']), ['b', 'c', 'a']);
      expect(rows.last['unread'], isTrue);
      expect(rows.first['muted'], isTrue);
      expect(rows.map((r) => r['callable']), [true, false, true]);
      // Previews off: the car shows that something came, not what.
      expect(rows.map((r) => r['text']).toSet(), {
        WeftNotifyStrings.english.hiddenPreview,
      });
    });

    test('CarPlay gets no answer, not an empty list, while loading', () async {
      List<Chat>? chats;
      final siri = SiriMessaging(
        repository: _Repository(),
        chats: () => chats,
        policy: () => policy,
        words: () => WeftNotifyStrings.english,
      );
      const ask = MethodCall('carPlayChats');

      expect(await siri.handle(ask), isNull);
      chats = [];
      expect(await siri.handle(ask), isEmpty);
      chats = [_chat('a', 'Anna')];
      expect(await siri.handle(ask), hasLength(1));
    });

    test('a call from Recents finds the conversation by Matrix id', () async {
      const anna = CallTarget(
        roomId: '!a:example.org',
        peer: CallPeer(matrixUserId: '@anna:example.org'),
      );
      CallTarget? targetOf(String chatId) => chatId == 'a' ? anna : null;
      final chats = [_chat('a', 'Anna'), _chat('b', 'Ben')];

      expect(siriCallTarget(chats, targetOf: targetOf, chatId: 'a'), anna);
      expect(
        siriCallTarget(chats, targetOf: targetOf, handle: '@anna:example.org'),
        anna,
      );
      expect(
        siriCallTarget(chats, targetOf: targetOf, handle: '@eve:example.org'),
        isNull,
      );
      expect(siriCallTarget(chats, targetOf: targetOf, chatId: 'b'), isNull);

      final placed = <(CallTarget, bool)>[];
      final siri = SiriMessaging(
        repository: _Repository(),
        chats: () => chats,
        policy: () => policy,
        words: () => WeftNotifyStrings.english,
        callTarget: targetOf,
        placeCall: (target, {required video}) async {
          placed.add((target, video));
          return true;
        },
      );
      expect(
        await siri.handle(
          const MethodCall('startCall', {
            'handle': '@anna:example.org',
            'video': true,
          }),
        ),
        isTrue,
      );
      expect(placed, [(anna, true)]);
      expect(
        await siri.handle(const MethodCall('startCall', {'chatId': 'b'})),
        isFalse,
      );
      // "Call Ben" offers only conversations that can carry a call.
      expect(
        await siri.handle(
          const MethodCall('recipients', {'query': 'ben', 'callable': true}),
        ),
        isEmpty,
      );
    });

    test('"mark as read" sends a receipt for every conversation', () async {
      final repository = _Repository();
      final siri = SiriMessaging(
        repository: repository,
        chats: () => const [],
        policy: () => policy,
        words: () => WeftNotifyStrings.english,
      );

      await siri.handle(
        const MethodCall('markRead', {
          'chatIds': ['a', 'b'],
        }),
      );

      expect(repository.markedRead, ['a', 'b']);
      expect(repository.sent, isEmpty);
    });
  });
}

NotificationContent _content() => NotificationContent(
  eventId: r'$event_1',
  roomId: '!wa:example.org',
  groupKey: 'merged:contact_1',
  title: 'Grace',
  body: 'hello',
  senderName: 'Grace (WhatsApp)',
  timestamp: DateTime.utc(2026, 1, 15, 21),
  network: ChatNetwork.whatsapp,
  deepLink: notificationLinkFor('merged:contact_1'),
);

NotificationActivation _activation(String actionId, {String? input}) =>
    NotificationActivation(
      payload: NotificationPayload.forContent(_content()),
      actionId: actionId,
      input: input,
    );

Chat _chat(
  String id,
  String title, {
  int unread = 0,
  int at = 0,
  String body = '',
  bool group = false,
  bool own = false,
  bool muted = false,
  bool archived = false,
}) => Chat(
  id: id,
  title: title,
  sources: [
    ChatSource(roomId: '!$id:example.org', network: ChatNetwork.matrix),
  ],
  unreadCount: unread,
  isGroup: group,
  muted: muted,
  archived: archived,
  lastMessage: WeftMessage(
    eventId: '\$$id',
    roomId: '!$id:example.org',
    network: ChatNetwork.matrix,
    senderId: '@$id:example.org',
    senderName: group ? 'Someone' : title,
    timestamp: DateTime.utc(2026, 1, 15, 21, at),
    kind: MessageKind.text,
    isOwn: own,
    body: body,
  ),
);

class _Repository implements ChatRepository {
  _Repository({this.onMarkRead, this.failSend = false});

  final void Function()? onMarkRead;
  final bool failSend;
  final List<(String, String)> sent = [];
  final List<String> markedRead = [];

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async {
    if (failSend) throw StateError('offline');
    sent.add((chatId, body));
  }

  @override
  Future<void> markRead(String chatId) async {
    onMarkRead?.call();
    markedRead.add(chatId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
