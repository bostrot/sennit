import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft/services/todo/todo_agent.dart';
import 'package:weft_autoreply/weft_autoreply.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/auto_reply_fakes.dart';
import 'support/notification_fixtures.dart';

/// Of three chats merged into one, one is taken out: the id stays, and
/// nothing said in that room may go on into what is written for the rest.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.utc(2026, 1, 15, 12);
  late List<String> rooms;
  Chat? chatForRoom(String roomId) => !rooms.contains(roomId)
      ? null
      : Chat(
          id: 'merged:contact_1',
          title: 'Nora',
          contactId: 'contact_1',
          sources: [
            for (final room in rooms)
              ChatSource(roomId: room, network: ChatNetwork.whatsapp),
          ],
        );

  setUp(
    () => rooms = ['!wa:example.org', '!tg:example.org', '!omar:example.org'],
  );

  WeftMessage message(String id, String room, String who, String body) =>
      WeftMessage(
        eventId: id,
        roomId: room,
        network: ChatNetwork.whatsapp,
        senderId: '@$who:example.org',
        senderName: who,
        timestamp: now,
        kind: MessageKind.text,
        isOwn: false,
        body: body,
      );
  final omars = message(
    r'$1',
    '!omar:example.org',
    'omar',
    'my operation is on Friday, could you bring me there',
  );
  final noras = message(
    r'$2',
    '!wa:example.org',
    'nora',
    'could you bring the cable tomorrow?',
  );
  void takeOmarOut() => rooms.remove('!omar:example.org');

  group('notifications', () {
    late RecordingNotificationSink sink;
    late FakeNotificationSession session;
    late MatrixNotificationPipeline pipeline;
    late WeftNotificationService service;

    setUp(() async {
      sink = RecordingNotificationSink();
      session = FakeNotificationSession();
      pipeline = MatrixNotificationPipeline(
        session: session,
        chatForRoom: chatForRoom,
        policy: NotificationPolicy.new,
        now: () => now,
      );
      service = WeftNotificationService(
        sink: sink,
        pipeline: pipeline,
        chatForRoom: chatForRoom,
      )..chipsQuiet = Duration.zero;
      await service.start();
    });

    tearDown(() async {
      await service.dispose();
      await pipeline.dispose();
      await session.close();
    });

    Future<void> deliver(WeftMessage message) async {
      await pipeline.handleMessage(message);
      await pumpEventQueue();
    }

    List<String> chipsOf(NotificationPresentation p) => p.payload.suggestions;

    test('the model reads only what is still in the chat', () async {
      List<WeftMessage>? read;
      service.suggestReplies = (content, thread) async {
        read = thread;
        return const [];
      };
      await deliver(omars);
      takeOmarOut();
      await deliver(noras);
      await service.chipsSettled();
      expect(read!.map((m) => m.body), [noras.body]);
    });

    test('replies already on it are taken off', () async {
      service.suggestReplies = (_, _) async => ['Get well soon, Omar'];
      await deliver(noras);
      await service.chipsSettled();
      await pumpEventQueue();
      expect(chipsOf(sink.shown.last), ['Get well soon, Omar']);

      service.dropStaleChips();
      await pumpEventQueue();
      expect(chipsOf(sink.shown.last), isNotEmpty, reason: 'nothing changed');

      takeOmarOut();
      service.dropStaleChips();
      await pumpEventQueue();
      expect(chipsOf(sink.shown.last), isEmpty);
    });

    test('replies that come after it are not put on', () async {
      final answer = Completer<List<String>>();
      service.suggestReplies = (_, _) => answer.future;
      await deliver(noras);
      takeOmarOut();
      answer.complete(['Get well soon, Omar']);
      await service.chipsSettled();
      await pumpEventQueue();
      expect(sink.shown.expand(chipsOf), isEmpty);
    });
  });

  test(
    'an automatic reply is written from what is still in the chat',
    () async {
      final composer = FakeComposer();
      final service = AutoReplyService(
        incoming: const Stream.empty(),
        transport: FakeAutoReplyTransport(),
        chatForRoom: chatForRoom,
        labelsOf: (_) => const {},
        isServiceChat: (_) => false,
        isBroadcast: (_) => false,
        rules: () => const [
          AutoReplyRule(
            id: 'away',
            name: 'Away',
            prompt: 'Say I am away.',
            enabled: true,
            cooldown: Duration.zero,
          ),
        ],
        endpoint: () => const AutoReplyEndpoint(
          baseUrl: 'http://localhost:11434/v1',
          model: 'small',
        ),
        ledger: AutoReplyLedger(),
        onAttempt: (_) {},
        composer: composer.call,
        ownUserIds: () => const {},
        now: () => now,
      );
      addTearDown(service.dispose);
      await service.handleMessage(omars);
      takeOmarOut();
      // The newest there is was his: nothing left to try again in Nora's.
      expect(await service.retry('merged:contact_1'), isFalse);
      await service.handleMessage(noras);
      expect(
        composer.calls.last.transcript.join(),
        isNot(contains('operation')),
      );
      expect(
        service.transcriptFor('merged:contact_1').join(),
        contains('cable'),
      );
    },
  );

  test('so is a to-do', () async {
    final read = <List<String>>[];
    final agent = TodoAgent(
      incoming: const Stream.empty(),
      chatForRoom: chatForRoom,
      isServiceChat: (_) => false,
      isBroadcast: (_) => false,
      isExcluded: (_) => false,
      enabled: () => true,
      endpoint: () => const AutoReplyEndpoint(
        baseUrl: 'http://localhost:11434/v1',
        model: 'small',
      ),
      openItemsFor: (_) => const [],
      apply: (_, _) {},
      settle: Duration.zero,
      proposer:
          ({
            required baseUrl,
            required model,
            apiKey,
            required chatTitle,
            required transcript,
            required open,
            required finished,
            required today,
            budget,
            memory,
            promptTemplate,
          }) async {
            read.add(transcript);
            return const TodoChanges();
          },
    );
    addTearDown(agent.dispose);
    await agent.handleMessage(omars);
    takeOmarOut();
    await agent.handleMessage(noras);
    expect(read.last, ['nora: ${noras.body}']);
  });
}
