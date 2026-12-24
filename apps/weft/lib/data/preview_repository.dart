import 'package:weft_domain/weft_domain.dart';

import '../app/localisation.dart';
import 'demo_repository.dart';

/// A handful of invented chats in the reader's language, for a picture of the
/// chat list before there are any real ones.
class PreviewChatRepository extends DemoChatRepository {
  PreviewChatRepository(AppL10n l10n, DateTime now)
    : _chats = [
        _chat(
          0,
          'Mia',
          ChatNetwork.whatsapp,
          l10n.previewChatMeet,
          now,
          4,
          unread: 2,
        ),
        _chat(
          1,
          l10n.previewChatChoir,
          ChatNetwork.signal,
          l10n.previewChatSheets,
          now,
          26,
          unread: 1,
          group: true,
        ),
        _chat(2, 'Jonas', ChatNetwork.telegram, l10n.previewChatFits, now, 71),
        _chat(
          3,
          'Clara',
          ChatNetwork.whatsapp,
          l10n.previewChatPhotos,
          now,
          95,
        ),
        _chat(
          4,
          l10n.previewChatBooks,
          ChatNetwork.signal,
          l10n.previewChatNextBook,
          now,
          180,
          group: true,
        ),
        _chat(
          5,
          'Noah',
          ChatNetwork.instagram,
          l10n.previewChatDinner,
          now,
          300,
        ),
        _chat(6, 'Lena', ChatNetwork.matrix, l10n.previewChatCall, now, 1500),
      ],
      super(uploadTick: Duration.zero);

  final List<Chat> _chats;

  static Chat _chat(
    int index,
    String title,
    ChatNetwork network,
    String body,
    DateTime now,
    int minutes, {
    int unread = 0,
    bool group = false,
  }) {
    final room = '!preview$index:example.org';
    final at = now.subtract(Duration(minutes: minutes));
    return Chat(
      id: room,
      title: title,
      isGroup: group,
      unreadCount: unread,
      activityAt: at,
      sources: [
        ChatSource(
          roomId: room,
          network: network,
          handleId: 'preview$index',
          unread: unread,
        ),
      ],
      lastMessage: WeftMessage(
        eventId: '\$preview$index',
        roomId: room,
        network: network,
        senderId: '@preview$index:example.org',
        senderName: title,
        timestamp: at,
        kind: MessageKind.text,
        body: body,
        isOwn: false,
      ),
    );
  }

  @override
  List<ChatNetwork> get availableNetworks => [
    ...{for (final chat in _chats) ...chat.networks},
  ];

  @override
  Stream<List<Chat>> watchChats() => Stream.value(_chats);

  @override
  Chat? chatForRoom(String roomId) =>
      _chats.where((chat) => chat.id == roomId).firstOrNull;
}
