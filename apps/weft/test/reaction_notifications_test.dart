import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/notification_fixtures.dart';

/// Reaction notifications from the decided message to the row in the shade:
/// their own quiet channel, one row per message reacted to, withdrawn with
/// the reaction, folded into a message sent with it, cleared with the chat.
void main() {
  final now = DateTime.utc(2026, 1, 15, 21);
  const chatId = '!grace:example.org';
  final chat = Chat(
    id: chatId,
    title: 'Grace',
    sources: const [ChatSource(roomId: chatId, network: ChatNetwork.whatsapp)],
  );

  WeftMessage reaction({
    String eventId = r'$r1',
    String senderId = '@whatsapp_grace:example.org',
    String senderName = 'Grace',
    String key = '❤️',
    String target = r'$mine',
    Duration after = Duration.zero,
  }) => WeftMessage(
    eventId: eventId,
    roomId: chatId,
    network: ChatNetwork.whatsapp,
    senderId: senderId,
    senderName: senderName,
    timestamp: now.add(after),
    kind: MessageKind.text,
    isOwn: false,
    body: 'See you at eight',
    reactionKey: key,
    replyToEventId: target,
  );

  WeftMessage message({
    String eventId = r'$m1',
    Duration after = Duration.zero,
  }) => WeftMessage(
    eventId: eventId,
    roomId: chatId,
    network: ChatNetwork.whatsapp,
    senderId: '@whatsapp_grace:example.org',
    senderName: 'Grace',
    timestamp: now.add(after),
    kind: MessageKind.text,
    isOwn: false,
    body: 'stop it',
  );

  late RecordingNotificationSink sink;
  late FakeNotificationSession session;
  late MatrixNotificationPipeline pipeline;
  late WeftNotificationService service;
  late StreamController<MatrixRedaction> redactions;
  late NotificationPolicy policy;

  setUp(() async {
    sink = RecordingNotificationSink();
    session = FakeNotificationSession();
    redactions = StreamController<MatrixRedaction>();
    policy = NotificationPolicy();
    pipeline = MatrixNotificationPipeline(
      session: session,
      chatForRoom: (roomId) => roomId == chatId ? chat : null,
      policy: () => policy,
      now: () => now.add(const Duration(minutes: 1)),
    );
    service = WeftNotificationService(
      sink: sink,
      pipeline: pipeline,
      chatForRoom: (roomId) => roomId == chatId ? chat : null,
      redactions: redactions.stream,
    );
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

  final reactionId = stableNotificationId(reactionNotificationKey(r'$mine'));

  test('a reaction posts on the quiet reactions channel', () async {
    await deliver(reaction());

    final row = sink.shown.single;
    expect(row.id, reactionId);
    expect(row.body, 'Grace reacted ❤️ to “See you at eight”');
    final android = row.details.android!;
    expect(android.channelId, kReactionsChannelId);
    expect(android.importance, Importance.low);
    expect(row.details.iOS!.presentSound, isFalse);
    expect(row.details.iOS!.interruptionLevel, InterruptionLevel.passive);
  });

  test('the tap opens the chat at the message reacted to', () async {
    await deliver(reaction());
    final link = WeftLink.parse(sink.shown.single.payload.link)!;
    expect(link, isA<OpenChatLink>());
    expect((link as OpenChatLink).chatId, chatId);
    expect(link.eventId, r'$mine');
  });

  test('several reactions on one message share one row', () async {
    await deliver(reaction());
    await deliver(
      reaction(
        eventId: r'$r2',
        senderId: '@signal_anna:example.org',
        senderName: 'Anna',
        key: '👍',
        after: const Duration(seconds: 5),
      ),
    );
    expect(sink.shown.map((p) => p.id).toSet(), {reactionId});
    expect(
      sink.shown.last.body,
      'Anna and 1 other reacted ❤️👍 to “See you at eight”',
    );
  });

  test('a withdrawn reaction takes its row down', () async {
    await deliver(reaction());
    redactions.add(MatrixRedaction(eventId: r'$r1'));
    await pumpEventQueue();
    expect(sink.cancelled.map((c) => c.id), contains(reactionId));
  });

  test('withdrawing one of two redraws the row without alerting', () async {
    await deliver(reaction());
    await deliver(
      reaction(
        eventId: r'$r2',
        senderId: '@signal_anna:example.org',
        senderName: 'Anna',
      ),
    );
    redactions.add(MatrixRedaction(eventId: r'$r2'));
    await pumpEventQueue();
    expect(sink.cancelled, isEmpty);
    expect(sink.shown.last.body, 'Grace reacted ❤️ to “See you at eight”');
    expect(sink.shown.last.details.iOS!.presentBanner, isFalse);
  });

  test('a redaction of anything else leaves the row', () async {
    await deliver(reaction());
    redactions.add(MatrixRedaction(eventId: r'$some_message'));
    await pumpEventQueue();
    expect(sink.cancelled, isEmpty);
  });

  test('a message just after a reaction absorbs it', () async {
    await deliver(reaction());
    await deliver(message(after: const Duration(seconds: 10)));

    // The reaction row is gone; the conversation carries both lines.
    expect(sink.cancelled.map((c) => c.id), contains(reactionId));
    final style =
        sink.shown.last.details.android!.styleInformation!
            as MessagingStyleInformation;
    expect(style.messages!.map((m) => m.text), [
      'Reacted ❤️ to “See you at eight”',
      'stop it',
    ]);
  });

  test('a reaction just after a message joins its notification', () async {
    await deliver(message());
    await deliver(reaction(after: const Duration(seconds: 10)));

    expect(sink.shown.every((p) => p.id != reactionId), isTrue);
    final style =
        sink.shown.last.details.android!.styleInformation!
            as MessagingStyleInformation;
    expect(style.messages, hasLength(2));
    // Folded in without a second alert.
    expect(sink.shown.last.details.android!.onlyAlertOnce, isTrue);
  });

  test('reading the chat clears its reaction rows', () async {
    await deliver(reaction());
    await service.dismissChat(chatId);
    expect(sink.cancelled.map((c) => c.id), contains(reactionId));
  });

  test('previews off keep the message and the emoji off the row', () async {
    policy = NotificationPolicy(showPreviews: false);
    await deliver(reaction());
    expect(sink.shown.single.body, 'Grace reacted to your message');
  });

  test('the sound setting reaches the platforms the app decides for', () async {
    policy = NotificationPolicy(reactionsMakeSound: true);
    await deliver(reaction());
    expect(sink.shown.single.details.iOS!.presentSound, isTrue);
    expect(
      sink.shown.single.details.iOS!.interruptionLevel,
      InterruptionLevel.active,
    );
  });
}
