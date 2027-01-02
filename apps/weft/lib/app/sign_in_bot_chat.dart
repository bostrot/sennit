import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart' show isBridgeBotChat;

import 'providers.dart';
import 'session_providers.dart';

/// Whether a room is the chat with a messenger's sign-in bot; see
/// [isBridgeBotChat].
final signInBotRoomProvider = Provider<bool Function(String roomId)>((ref) {
  return (roomId) {
    final session = ref.read(matrixSessionProvider);
    return session.isInitialized && isBridgeBotChat(session.client, roomId);
  };
});

/// Whether the chat [chatId] shows what is written with a sign-in bot. Asked
/// again whenever the chats change: who is in a room may load later.
final signInBotChatProvider = Provider.autoDispose.family<bool, String>((
  ref,
  chatId,
) {
  final chat = ref
      .watch(chatsProvider)
      .value
      ?.where((chat) => chat.id == chatId)
      .firstOrNull;
  final isBotRoom = ref.watch(signInBotRoomProvider);
  return chat?.sources.any((source) => isBotRoom(source.roomId)) ??
      isBotRoom(chatId);
});
