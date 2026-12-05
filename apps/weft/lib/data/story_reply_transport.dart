import 'package:weft_domain/weft_domain.dart';

import 'chat_repository.dart';

/// Answers a story in the poster's own conversation.
///
/// A narrow interface rather than a method on [ChatRepository], for the same
/// reason as `AutoReplyTransport`: only the Matrix repository can do it, and
/// every fake would otherwise need an implementation. Without one the caller
/// sends a plain message with [ChatRepository.send].
abstract interface class StoryReplyTransport {
  /// Sends [body] to [chatId] on [story]'s network, quoting [story] where the
  /// bridge can carry the quote.
  ///
  /// Only mautrix-whatsapp turns a reply to an event in another room into a
  /// quote (bridgev2 looks the target up by event id alone). Every other
  /// network gets the words as a plain message.
  Future<void> sendStoryReply(
    String chatId,
    String body, {
    required WeftMessage story,
  });
}

/// Sends a story reply through whichever path [repository] has.
Future<void> sendStoryReply(
  ChatRepository repository,
  String chatId,
  String body, {
  required WeftMessage story,
}) {
  if (repository case final StoryReplyTransport transport) {
    return transport.sendStoryReply(chatId, body, story: story);
  }
  return repository.send(chatId, body, via: story.network);
}

/// Whether a reply to a story on [network] arrives as a quote of it.
bool storyReplyQuotes(ChatNetwork network) => network == ChatNetwork.whatsapp;
