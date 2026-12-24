import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'intents.dart';

/// Opens a conversation over the screen in [context], at [eventId] when one
/// is given: scrolled to that message, older history loaded until it is
/// there, and the message briefly highlighted.
///
/// [chatId] may be a room id: the conversation screen finds the chat a room
/// belongs to, so a room that was merged since opens in the merged chat.
typedef ChatOpener =
    void Function(BuildContext context, String chatId, {String? eventId});

/// How a feature outside the conversation screen opens one — the to-do list
/// at the message an entry came from.
///
/// A port, so the feature does not import the chat feature: the app puts the
/// conversation screen behind it (`main.dart`); without that, the link router
/// opens the chat, which is what a test that does not care gets.
final chatOpenerProvider = Provider<ChatOpener>((ref) {
  final intents = ref.watch(weftIntentsProvider);
  return (context, chatId, {eventId}) =>
      intents.onLink?.call(OpenChatLink(chatId, eventId: eventId));
});

/// Opens the list of scheduled messages, from a card or the inbox.
final scheduledOpenerProvider = Provider<VoidCallback>((ref) {
  final intents = ref.watch(weftIntentsProvider);
  return () => intents.onLink?.call(const OpenScheduledLink());
});
