import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';

/// Somebody a message goes to: their chat, and the room of it that was shown
/// when the user said yes.
@immutable
class OutgoingPerson {
  const OutgoingPerson({
    required this.chatId,
    required this.roomId,
    required this.network,
    required this.name,
  });

  /// [chat] on [network], or on the one it writes on. Null when the chat is
  /// not on that network.
  static OutgoingPerson? of(Chat chat, {ChatNetwork? network}) {
    final via = network ?? chat.sendNetwork;
    final source = via == null ? null : chat.sourceFor(via);
    return source == null
        ? null
        : OutgoingPerson(
            chatId: chat.id,
            roomId: source.roomId,
            network: source.network.id,
            name: chat.title,
          );
  }

  static OutgoingPerson? fromJson(Object? json) {
    if (json is! Map) return null;
    final chat = json['chat'];
    final room = json['room'];
    final network = json['network'];
    if (chat is! String || room is! String || network is! String) return null;
    return OutgoingPerson(
      chatId: chat,
      roomId: room,
      network: network,
      name: json['name'] as String? ?? '',
    );
  }

  final String chatId;

  /// Empty for a message scheduled before rooms were kept.
  final String roomId;

  /// The `ChatNetwork.id`; empty for the chat's own choice.
  final String network;

  /// What the chat was called then.
  final String name;

  /// Tells this person from the others a message goes to.
  String get key => roomId.isEmpty ? chatId : roomId;

  /// The chat to write to now, and the network. Null when it would no longer
  /// be this room: what goes out goes where it was said to go, or not at
  /// all. A merge since then does not matter, the room is still in there.
  ({Chat chat, ChatNetwork? via})? resolve(Iterable<Chat> chats) {
    if (roomId.isEmpty) {
      final chat = chats.firstWhereOrNull((c) => c.id == chatId);
      return chat == null
          ? null
          : (
              chat: chat,
              via: network.isEmpty ? null : ChatNetwork.fromId(network),
            );
    }
    for (final chat in chats) {
      for (final source in chat.sources) {
        if (source.roomId != roomId) continue;
        return chat.sourceFor(source.network)?.roomId == roomId
            ? (chat: chat, via: source.network)
            : null;
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'chat': chatId,
    'room': roomId,
    'network': network,
    'name': name,
  };

  @override
  bool operator ==(Object other) =>
      other is OutgoingPerson &&
      other.chatId == chatId &&
      other.roomId == roomId &&
      other.network == network &&
      other.name == name;

  @override
  int get hashCode => Object.hash(chatId, roomId, network, name);
}
