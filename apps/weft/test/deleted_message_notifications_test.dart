import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/notification_fixtures.dart';

/// A message deleted after it notified: its line leaves the conversation's
/// notification, which is redrawn without it, or goes when it was the only
/// one — whether this process posted it, an engine before it did, or the iOS
/// service extension.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 1, 15, 21);
  const chatId = '!grace:example.org';
  final chat = Chat(
    id: chatId,
    title: 'Grace',
    sources: const [ChatSource(roomId: chatId, network: ChatNetwork.whatsapp)],
  );
  final conversationId = stableNotificationId(chatId);

  WeftMessage message(String eventId, String body, {int second = 0}) =>
      WeftMessage(
        eventId: eventId,
        roomId: chatId,
        network: ChatNetwork.whatsapp,
        senderId: '@whatsapp_grace:example.org',
        senderName: 'Grace',
        timestamp: now.add(Duration(seconds: second)),
        kind: MessageKind.text,
        isOwn: false,
        body: body,
      );

  late RecordingNotificationSink sink;
  late FakeNotificationSession session;
  late MatrixNotificationPipeline pipeline;
  late WeftNotificationService service;
  late StreamController<MatrixRedaction> redactions;
  late Set<String> deletedOnServer;

  WeftNotificationService serviceOver(
    MatrixNotificationPipeline pipeline,
    Stream<MatrixRedaction> redactions,
  ) => WeftNotificationService(
    sink: sink,
    pipeline: pipeline,
    chatForRoom: (roomId) => roomId == chatId ? chat : null,
    redactions: redactions,
    isRedacted: (roomId, eventId) async => deletedOnServer.contains(eventId),
  );

  MatrixNotificationPipeline pipelineOver(FakeNotificationSession session) =>
      MatrixNotificationPipeline(
        session: session,
        chatForRoom: (roomId) => roomId == chatId ? chat : null,
        policy: NotificationPolicy.new,
        now: () => now.add(const Duration(minutes: 1)),
      );

  setUp(() async {
    sink = RecordingNotificationSink();
    session = FakeNotificationSession();
    redactions = StreamController<MatrixRedaction>.broadcast();
    deletedOnServer = {};
    pipeline = pipelineOver(session);
    service = serviceOver(pipeline, redactions.stream);
    await service.start();
  });

  tearDown(() async {
    await service.dispose();
    await pipeline.dispose();
    await session.close();
    await redactions.close();
  });

  Future<void> deliver(WeftMessage m) async {
    await pipeline.handleMessage(m);
    await pumpEventQueue();
  }

  Future<void> delete(String eventId, {int? sentAtSecond}) async {
    redactions.add(
      MatrixRedaction(
        eventId: eventId,
        roomId: chatId,
        sentAt: sentAtSecond == null
            ? null
            : now.add(Duration(seconds: sentAtSecond)),
      ),
    );
    await pumpEventQueue();
  }

  List<String> linesOf(NotificationPresentation presentation) {
    final style =
        presentation.details.android!.styleInformation!
            as MessagingStyleInformation;
    return [for (final m in style.messages!) m.text];
  }

  test(
    'a deleted message leaves the thread, which is redrawn quietly',
    () async {
      await deliver(message(r'$a', 'Hi'));
      await deliver(message(r'$b', 'my PIN is 1234', second: 1));
      await deliver(message(r'$c', 'See you', second: 2));
      final before = sink.shown.length;

      await delete(r'$b');

      expect(sink.shown.length, before + 1);
      final redrawn = sink.shown.last;
      expect(redrawn.id, conversationId);
      expect(linesOf(redrawn), ['Hi', 'See you']);
      expect(redrawn.body, 'See you');
      expect(redrawn.details.android!.silent, isTrue);
      expect(redrawn.details.android!.onlyAlertOnce, isTrue);
      expect(redrawn.details.iOS!.presentSound, isFalse);
      expect(redrawn.details.iOS!.presentBanner, isFalse);
      expect(sink.cancelled, isEmpty);
      expect(service.postedFor(chatId).map((c) => c.eventId), [r'$a', r'$c']);
    },
  );

  test('deleting the newest message shows the one before it', () async {
    await deliver(message(r'$a', 'Hi'));
    await deliver(message(r'$b', 'oops, wrong chat', second: 1));

    await delete(r'$b');

    final redrawn = sink.shown.last;
    expect(redrawn.body, 'Hi');
    expect(redrawn.payload.eventId, r'$a');
    expect(linesOf(redrawn), ['Hi']);
  });

  test('deleting the only message takes the notification down', () async {
    await deliver(message(r'$a', 'oops'));
    final before = sink.shown.length;

    await delete(r'$a');

    expect(sink.shown.length, before);
    expect(sink.cancelled, contains((id: conversationId, tag: chatId)));
    expect(service.postedFor(chatId), isEmpty);
  });

  test('the deleted text is nowhere in what is posted afterwards', () async {
    await deliver(message(r'$a', 'Hi'));
    await deliver(message(r'$b', 'secret', second: 1));
    await delete(r'$b');
    final after = sink.shown.length;
    await deliver(message(r'$c', 'Anyway', second: 2));

    for (final shown in sink.shown.skip(after - 1)) {
      expect(shown.body, isNot(contains('secret')));
      expect(linesOf(shown), isNot(contains('secret')));
    }
    expect(linesOf(sink.shown.last), ['Hi', 'Anyway']);
    expect(
      service.aiContextFor(chatId).map((m) => m.eventId),
      isNot(contains(r'$b')),
    );
  });

  test('the iOS extension notification of the message is removed', () async {
    await delete(r'$elsewhere');
    expect(sink.cancelledEvents, [r'$elsewhere']);
  });

  test('a redaction of an unknown event leaves the conversation', () async {
    await deliver(message(r'$a', 'Hi'));
    final before = sink.shown.length;
    await delete(r'$unrelated', sentAtSecond: 30);
    expect(sink.shown.length, before);
    expect(sink.cancelled, isEmpty);
  });

  group('posted by an engine before this one', () {
    // The background engine posted the conversation, then exited. The app's
    // service starts with no thread and reads the shade back.
    late FakeNotificationSession freshSession;
    late MatrixNotificationPipeline freshPipeline;
    late WeftNotificationService fresh;
    late StreamController<MatrixRedaction> freshRedactions;

    Future<void> restart() async {
      await service.dispose();
      freshSession = FakeNotificationSession();
      freshPipeline = pipelineOver(freshSession);
      freshRedactions = StreamController<MatrixRedaction>();
      fresh = serviceOver(freshPipeline, freshRedactions.stream);
      await fresh.start();
    }

    tearDown(() async {
      await fresh.dispose();
      await freshPipeline.dispose();
      await freshSession.close();
      await freshRedactions.close();
    });

    Future<void> deleteFresh(String eventId, int sentAtSecond) async {
      freshRedactions.add(
        MatrixRedaction(
          eventId: eventId,
          roomId: chatId,
          sentAt: now.add(Duration(seconds: sentAtSecond)),
        ),
      );
      await pumpEventQueue();
    }

    test('the line sent at that time is taken out', () async {
      await deliver(message(r'$a', 'Hi'));
      await deliver(message(r'$b', 'delete me', second: 7));
      await deliver(message(r'$c', 'Bye', second: 9));
      await restart();

      await deleteFresh(r'$b', 7);

      final redrawn = sink.shown.last;
      expect(redrawn.id, conversationId);
      expect(linesOf(redrawn), ['Hi', 'Bye']);
      expect(redrawn.details.android!.silent, isTrue);
      expect(redrawn.details.android!.channelId, isNotEmpty);
    });

    test('the last line deleted takes it down', () async {
      await deliver(message(r'$a', 'delete me', second: 3));
      await restart();

      await deleteFresh(r'$a', 3);

      expect(sink.cancelled, contains((id: conversationId, tag: chatId)));
    });

    test('a time that matches no line changes nothing', () async {
      await deliver(message(r'$a', 'Hi'));
      await restart();
      final before = sink.shown.length;

      await deleteFresh(r'$x', 42);

      expect(sink.shown.length, before);
      expect(sink.cancelled, isEmpty);
    });
  });

  test(
    'the sweep takes down extension notifications of deleted messages',
    () async {
      sink.delivered = [
        (roomId: chatId, eventId: r'$kept'),
        (roomId: chatId, eventId: r'$gone'),
      ];
      deletedOnServer = {r'$gone'};

      await service.sweepRedacted();

      expect(sink.cancelledEvents, [r'$gone']);
      expect(sink.delivered.map((e) => e.eventId), [r'$kept']);
    },
  );

  test('the sweep asks about the newest notifications only', () async {
    sink.delivered = [
      for (var i = 0; i < 5; i++) (roomId: chatId, eventId: '\$e$i'),
    ];
    deletedOnServer = {for (var i = 0; i < 5; i++) '\$e$i'};

    await service.sweepRedacted(limit: 2);

    expect(sink.cancelledEvents, [r'$e0', r'$e1']);
  });

  group('shownLineFor', () {
    final at = DateTime.utc(2026, 1, 15, 21, 0, 7, 250);

    test('matches the line sent at that millisecond', () {
      final lines = [
        ShownLine(
          text: 'a',
          timestamp: at.subtract(const Duration(seconds: 1)),
          senderName: 'Grace',
        ),
        ShownLine(text: 'b', timestamp: at, senderName: 'Grace'),
      ];
      expect(shownLineFor(lines, at), 1);
    });

    test('never matches the user\'s own line', () {
      final lines = [ShownLine(text: 'mine', timestamp: at)];
      expect(shownLineFor(lines, at), isNull);
    });

    test('a different millisecond is a different message', () {
      final lines = [
        ShownLine(
          text: 'b',
          timestamp: at.add(const Duration(milliseconds: 1)),
          senderName: 'Grace',
        ),
      ];
      expect(shownLineFor(lines, at), isNull);
    });

    test('matches across time zones', () {
      final lines = [
        ShownLine(text: 'b', timestamp: at.toLocal(), senderName: 'Grace'),
      ];
      expect(shownLineFor(lines, at), 0);
    });
  });

  group('LocalNotificationSink on iOS', () {
    const channel = MethodChannel('com.bostrot.weft/notification_share');
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'deliveredEvents' => [
                {'roomId': chatId, 'eventId': r'$a'},
                {'roomId': chatId},
                'junk',
              ],
              'removeDelivered' => 1,
              _ => null,
            };
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('a deleted message is removed by its event id', () async {
      await LocalNotificationSink().cancelEvent(r'$a');
      expect(calls.single.method, 'removeDelivered');
      expect((calls.single.arguments as Map)['eventIds'], [r'$a']);
    });

    test('delivered notifications are read back by event', () async {
      expect(await LocalNotificationSink().shownEvents(), [
        (roomId: chatId, eventId: r'$a'),
      ]);
    });

    test('Android asks nothing of the channel', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await LocalNotificationSink().cancelEvent(r'$a');
      expect(await LocalNotificationSink().shownEvents(), isEmpty);
      expect(calls, isEmpty);
    });
  });
}
