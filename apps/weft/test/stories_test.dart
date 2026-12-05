import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/status/status_viewer.dart';
import 'package:weft/services/status/status_feed.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/recording_repository.dart';

const annaWa = '@whatsapp_4915111111111:example.org';
const annaIg = '@instagram_anna:example.org';
const ben = '@whatsapp_4915122222222:example.org';

final now = DateTime(2026, 12, 5, 12);

WeftMessage story(
  String id,
  String sender, {
  required Duration ago,
  ChatNetwork network = ChatNetwork.whatsapp,
  bool isOwn = false,
  String name = 'Anna',
}) => WeftMessage(
  eventId: id,
  roomId: network == ChatNetwork.whatsapp ? '!wa-status:x' : '!ig-status:x',
  network: network,
  senderId: sender,
  senderName: name,
  timestamp: now.subtract(ago),
  kind: MessageKind.text,
  isOwn: isOwn,
  body: 'story $id',
);

IdentityGraph graph() {
  final g = IdentityGraph(
    handles: const [
      NetworkHandle(
        id: 'anna_wa',
        network: ChatNetwork.whatsapp,
        remoteId: '4915111111111',
        matrixUserId: annaWa,
        roomId: '!anna-wa:x',
        displayName: 'Anna',
      ),
      NetworkHandle(
        id: 'anna_ig',
        network: ChatNetwork.instagram,
        remoteId: 'anna',
        matrixUserId: annaIg,
        roomId: '!anna-ig:x',
        displayName: 'anna.m',
      ),
    ],
  );
  g.merge('anna_wa', 'anna_ig');
  return g;
}

void main() {
  group('groupStories', () {
    test('one merged person is one entry with both networks', () {
      final g = graph();
      final contact = g.contactIdForUser(annaWa)!;
      final entries = groupStories(
        [
          story('1', annaWa, ago: const Duration(hours: 3)),
          story(
            '2',
            annaIg,
            ago: const Duration(hours: 1),
            network: ChatNetwork.instagram,
            name: 'anna.m',
          ),
        ],
        now: now,
        graph: g,
        chats: [
          Chat(
            id: 'anna',
            title: 'Anna Maven',
            contactId: contact,
            sources: const [
              ChatSource(roomId: '!anna-wa:x', network: ChatNetwork.whatsapp),
              ChatSource(roomId: '!anna-ig:x', network: ChatNetwork.instagram),
            ],
          ),
        ],
      );

      expect(entries, hasLength(1));
      final anna = entries.single;
      expect(anna.senderName, 'Anna Maven');
      expect(anna.chatId, 'anna');
      expect(anna.networks, [ChatNetwork.whatsapp, ChatNetwork.instagram]);
      expect(anna.senderIds, {annaWa, annaIg});
      // Played in the order they were posted.
      expect(anna.messages.map((m) => m.eventId), ['1', '2']);
    });

    test('a story older than a day and the user\'s own are left out', () {
      final entries = groupStories(
        [
          story('old', ben, ago: const Duration(hours: 25), name: 'Ben'),
          story('mine', '@me:x', ago: const Duration(hours: 1), isOwn: true),
        ],
        now: now,
        graph: graph(),
        chats: const [],
      );
      expect(entries, isEmpty);
    });

    test('muting one network mutes the whole person', () {
      final entries = groupStories(
        [
          story('1', annaWa, ago: const Duration(hours: 3)),
          story(
            '2',
            annaIg,
            ago: const Duration(hours: 1),
            network: ChatNetwork.instagram,
          ),
          story('3', ben, ago: const Duration(hours: 2), name: 'Ben'),
        ],
        now: now,
        graph: graph(),
        chats: const [],
        hidden: {annaIg},
      );
      expect(entries.map((e) => e.senderName), ['Ben']);
    });

    test('watched people go last and resume at their first unseen', () {
      final entries = groupStories(
        [
          story('a1', annaWa, ago: const Duration(hours: 3)),
          story('a2', annaWa, ago: const Duration(minutes: 5)),
          story('b1', ben, ago: const Duration(hours: 2), name: 'Ben'),
        ],
        now: now,
        graph: graph(),
        chats: const [],
        seen: {'a1', 'a2'},
      );
      expect(entries.map((e) => e.senderName), ['Ben', 'Anna']);
      expect(entries.last.allSeen, isTrue);
      expect(entries.first.firstUnseen, 0);

      final partly = groupStories(
        [
          story('a1', annaWa, ago: const Duration(hours: 3)),
          story('a2', annaWa, ago: const Duration(minutes: 5)),
        ],
        now: now,
        graph: graph(),
        chats: const [],
        seen: {'a1'},
      );
      expect(partly.single.firstUnseen, 1);
    });
  });

  group('storyReplyPreview', () {
    test('reads the quote a story reply carries', () {
      final preview = storyReplyPreview({
        'msgtype': 'm.text',
        'body': 'nice!',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': r'$story'},
        },
        kStoryReplyKey: {
          'room_id': '!wa-status:x',
          'sender_id': annaWa,
          'sender_name': 'Anna',
          'kind': 'image',
          'body': 'beach',
        },
      }, network: ChatNetwork.whatsapp);
      expect(preview, isNotNull);
      expect(preview!.isStub, isFalse);
      expect(preview.eventId, r'$story');
      expect(preview.roomId, '!wa-status:x');
      expect(preview.senderName, 'Anna');
      expect(preview.kind, MessageKind.image);
      expect(preview.body, 'beach');
    });

    test('is null for an ordinary reply', () {
      expect(
        storyReplyPreview({
          'm.relates_to': {
            'm.in_reply_to': {'event_id': r'$x'},
          },
        }, network: ChatNetwork.whatsapp),
        isNull,
      );
    });
  });

  group('StatusViewer', () {
    StatusEntry entry({String? chatId}) => StatusEntry(
      key: 'anna',
      senderName: 'Anna',
      senderIds: const {annaWa},
      chatId: chatId,
      messages: [
        story('1', annaWa, ago: const Duration(hours: 2)),
        story('2', annaWa, ago: const Duration(hours: 1)),
      ],
    );

    Future<ProviderContainer> pump(
      WidgetTester tester,
      StatusEntry entry,
      RecordingChatRepository repository,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [chatRepositoryProvider.overrideWithValue(repository)],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            home: StatusViewer(entries: [entry]),
          ),
        ),
      );
      await tester.pump();
      return ProviderScope.containerOf(
        tester.element(find.byType(StatusViewer)),
      );
    }

    testWidgets('tapping the trailing half moves on and marks it seen', (
      tester,
    ) async {
      final repository = RecordingChatRepository(DemoChatRepository());
      final container = await pump(tester, entry(), repository);
      expect(find.text('story 1'), findsOneWidget);
      expect(container.read(seenStoriesProvider), {'1'});

      await tester.tapAt(const Offset(700, 300));
      await tester.pump();
      expect(find.text('story 2'), findsOneWidget);
      expect(container.read(seenStoriesProvider), {'1', '2'});
    });

    testWidgets('a reply goes to the person on the story\'s network', (
      tester,
    ) async {
      final repository = RecordingChatRepository(DemoChatRepository());
      await pump(tester, entry(chatId: 'anna'), repository);

      await tester.enterText(find.byType(TextField), 'love it');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();

      final sent = repository.lastCallTo('send');
      expect(sent?.body, 'love it');
      expect(sent?.via, ChatNetwork.whatsapp);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('no conversation, no reply box', (tester) async {
      await pump(
        tester,
        entry(),
        RecordingChatRepository(DemoChatRepository()),
      );
      expect(find.byType(TextField), findsNothing);
    });
  });
}
