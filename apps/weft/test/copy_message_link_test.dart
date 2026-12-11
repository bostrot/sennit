// "Copy message link": which messages have a matrix.to link worth copying,
// and what it says.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/message_link.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import 'support/golden_harness.dart';
import 'support/load_repository.dart';

WeftMessage _message({
  String eventId = r'$ev1',
  ChatNetwork network = ChatNetwork.matrix,
  String senderId = '@anna:example.org',
  DeliveryState? deliveryState,
  bool redacted = false,
}) => WeftMessage(
  eventId: eventId,
  roomId: '!room:example.org',
  network: network,
  senderId: senderId,
  senderName: 'Anna',
  body: 'Bis morgen',
  timestamp: DateTime.utc(2026, 12, 11, 9),
  isOwn: false,
  kind: MessageKind.text,
  deliveryState: deliveryState,
  redacted: redacted,
);

void main() {
  test('a message in a Matrix room links to itself through both servers', () {
    final link = messageLinkFor(_message(), ownUserId: '@me:matrix.org');
    expect(
      link,
      r'https://matrix.to/#/!room:example.org/$ev1'
      '?via=matrix.org&via=example.org',
    );
    expect(
      mentionTargetFromUrl(link!),
      const MentionTarget(
        '!room:example.org',
        MentionKind.roomId,
        eventId: r'$ev1',
      ),
    );
  });

  test('names a shared server once', () {
    expect(
      messageLinkFor(_message(), ownUserId: '@me:example.org'),
      r'https://matrix.to/#/!room:example.org/$ev1?via=example.org',
    );
  });

  test('still has a link before the account id is known', () {
    expect(
      messageLinkFor(_message()),
      r'https://matrix.to/#/!room:example.org/$ev1?via=example.org',
    );
  });

  test('a bridged message has none', () {
    for (final network in [ChatNetwork.whatsapp, ChatNetwork.signal]) {
      expect(messageLinkFor(_message(network: network)), isNull);
    }
  });

  test('a message not yet on the server has none', () {
    expect(messageLinkFor(_message(eventId: 'm1765440000.0')), isNull);
    expect(
      messageLinkFor(_message(deliveryState: DeliveryState.sending)),
      isNull,
    );
    expect(
      messageLinkFor(_message(deliveryState: DeliveryState.failed)),
      isNull,
    );
    expect(
      messageLinkFor(_message(deliveryState: DeliveryState.delivered)),
      isNotNull,
    );
  });

  test('a deleted message has none', () {
    expect(messageLinkFor(_message(redacted: true)), isNull);
  });

  group('in a chat', () {
    Finder bubbleOf(String eventId) => find.byWidgetPredicate(
      (w) =>
          w.runtimeType.toString() == '_MessageBubble' &&
          ((w as dynamic).message as WeftMessage).eventId == eventId,
    );

    Future<List<String>> holdMessage(
      WidgetTester tester,
      String chatId,
      String eventId,
    ) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpWeft(
        tester,
        ChatView(chatId: chatId),
        repository: LoadChatRepository(chatCount: 10, cachesTimelines: true),
        size: const Size(412, 915),
      );
      await tester.pumpAndSettle();
      await tester.longPress(bubbleOf(eventId));
      await tester.pumpAndSettle();
      return copied;
    }

    testWidgets('holding a Matrix message copies its link', (tester) async {
      // Chat 3 of the load repository is a plain Matrix room.
      const room = '!load_3:example.org';
      const event = '\$${room}_1';
      final copied = await holdMessage(tester, room, event);

      await tester.tap(find.text('Copy message link'));
      await tester.pumpAndSettle();

      expect(copied, hasLength(1));
      expect(
        mentionTargetFromUrl(copied.single),
        const MentionTarget(room, MentionKind.roomId, eventId: event),
      );
      expect(copied.single, contains('via=example.org'));
      expect(find.text('Copied to the clipboard.'), findsOneWidget);
    });

    testWidgets('a WhatsApp message has no link to copy', (tester) async {
      // Chat 4 is a WhatsApp chat.
      const room = '!load_4:example.org';
      await holdMessage(tester, room, '\$${room}_1');

      expect(find.text('Copy text'), findsOneWidget, reason: 'sheet is open');
      expect(find.text('Copy message link'), findsNothing);
    });
  });
}
