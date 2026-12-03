import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/features/chat/reply_network.dart';
import 'package:weft_domain/weft_domain.dart';

/// Which network a reply in a merged chat goes out on, and where an existing
/// message is found to reply to, react to or edit.
///
/// The bug these pin: in a WhatsApp + Mattermost chat whose last message came
/// in on Mattermost, a reply to an earlier WhatsApp message went out on
/// Mattermost, quoting the WhatsApp message, with the chip still on
/// Mattermost.
void main() {
  const waRoom = '!pinky_wa:example.org';
  const mmRoom = '!pinky_mm:example.org';

  WeftMessage message(
    String roomId,
    ChatNetwork network, {
    String id = r'$m',
  }) => WeftMessage(
    eventId: id,
    roomId: roomId,
    network: network,
    senderId: '@pinky:example.org',
    senderName: 'Pinky',
    timestamp: DateTime(2026, 12, 3, 9, 16),
    kind: MessageKind.text,
    isOwn: false,
    body: 'hi',
  );

  final whatsappLine = message(waRoom, ChatNetwork.whatsapp, id: r'$spotify');

  Chat merged({ChatNetwork? picked}) => Chat(
    id: 'merged:pinky',
    title: 'Pinky',
    sources: const [
      ChatSource(roomId: mmRoom, network: ChatNetwork.mattermost),
      ChatSource(roomId: waRoom, network: ChatNetwork.whatsapp),
    ],
    lastMessage: message(mmRoom, ChatNetwork.mattermost, id: r'$latest'),
    preferredSendNetwork: picked,
  );

  group('replyNetworkFor', () {
    test('is the quoted message\'s network in a merged chat', () {
      final chat = merged();
      expect(chat.sendNetwork, ChatNetwork.mattermost);
      expect(replyNetworkFor(chat, whatsappLine), ChatNetwork.whatsapp);
    });

    test('is null in a chat with one leg: there is nothing to switch', () {
      final single = Chat(
        id: waRoom,
        title: 'Pinky',
        sources: const [
          ChatSource(roomId: waRoom, network: ChatNetwork.whatsapp),
        ],
      );
      expect(replyNetworkFor(single, whatsappLine), isNull);
    });

    test('is null for a message on a leg the chat no longer has', () {
      final gone = message('!left:example.org', ChatNetwork.telegram);
      expect(replyNetworkFor(merged(), gone), isNull);
    });
  });

  group('composerChat', () {
    test('without a hold is the chat as it is', () {
      final chat = merged();
      expect(identical(composerChat(chat, null), chat), isTrue);
    });

    test('the hold wins over the inferred network', () {
      final chat = merged();
      expect(
        composerChat(chat, ChatNetwork.whatsapp).sendNetwork,
        ChatNetwork.whatsapp,
      );
    });

    test('the hold wins over a stored pick too, without changing it', () {
      final chat = merged(picked: ChatNetwork.mattermost);
      expect(
        composerChat(chat, ChatNetwork.whatsapp).sendNetwork,
        ChatNetwork.whatsapp,
      );
      // Dropping the hold is the restore: the chat itself was never touched.
      expect(chat.sendNetwork, ChatNetwork.mattermost);
    });

    test('a hold on a network the chat lacks is ignored', () {
      expect(
        composerChat(merged(), ChatNetwork.signal).sendNetwork,
        ChatNetwork.mattermost,
      );
    });
  });

  group('replyQuotesOn', () {
    final chat = merged();

    test('quotes when nobody picked a network', () {
      expect(replyQuotesOn(waRoom, sendSourceFor(chat), null), isTrue);
    });

    test('quotes on the quoted message\'s own network', () {
      const via = ChatNetwork.whatsapp;
      expect(replyQuotesOn(waRoom, sendSourceFor(chat, via: via), via), isTrue);
    });

    test('never quotes across networks', () {
      const via = ChatNetwork.mattermost;
      expect(
        replyQuotesOn(waRoom, sendSourceFor(chat, via: via), via),
        isFalse,
      );
    });
  });

  group('findEventInLegs', () {
    test('a stored hit on any leg beats asking the server', () async {
      final asked = <String>[];
      final found = await findEventInLegs<String>(
        [mmRoom, waRoom],
        stored: (roomId) async => roomId == waRoom ? 'event' : null,
        fetched: (roomId) async {
          asked.add(roomId);
          return (roomId: waRoom, event: 'served');
        },
      );
      expect(found?.roomId, waRoom);
      expect(found?.event, 'event');
      expect(asked, isEmpty);
    });

    test(
      'an event the server serves from another room is not that room\'s',
      () async {
        // The bug: the newest leg (Mattermost) was asked first, the server
        // served the WhatsApp event from it, and the reply went to Mattermost.
        final found = await findEventInLegs<String>(
          [mmRoom, waRoom],
          stored: (_) async => null,
          fetched: (_) async => (roomId: waRoom, event: 'served'),
        );
        expect(found?.roomId, waRoom);
      },
    );

    test('a leg that throws is skipped, and nothing found is null', () async {
      final found = await findEventInLegs<String>(
        [mmRoom, waRoom],
        stored: (_) async => throw Exception('left'),
        fetched: (roomId) async =>
            roomId == mmRoom ? throw Exception('not found') : null,
      );
      expect(found, isNull);
    });
  });
}
