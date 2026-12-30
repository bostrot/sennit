import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart' show LlmClient;
import 'package:weft_domain/weft_domain.dart';

import '../services/ai/event_title.dart' show recentConversationTranscript;
import '../services/now/chat_topics.dart';
import 'auto_reply_providers.dart';
import 'localisation.dart';
import 'now_ai_providers.dart' show nowKeptFromAiProvider;
import 'providers.dart';

/// Where the search for a chat's topics stands.
enum ChatTopicSearch { idle, looking, none }

/// The topics of one chat, and whether they can be looked for.
@immutable
class ChatTopics {
  const ChatTopics({
    this.offered = false,
    this.search = ChatTopicSearch.idle,
    this.topics = const [],
  });

  /// Whether a model may be asked about this chat at all.
  final bool offered;
  final ChatTopicSearch search;
  final List<ChatTopic> topics;

  @override
  bool operator ==(Object other) =>
      other is ChatTopics &&
      other.offered == offered &&
      other.search == search &&
      listEquals(other.topics, topics);

  @override
  int get hashCode => Object.hash(offered, search, Object.hashAll(topics));
}

/// The AI client topics are asked through; null for a fresh one per request.
/// A seam for tests, which answer for the model.
final chatTopicClientProvider = Provider<LlmClient?>((ref) => null);

/// What was found in this run, by chat. In memory only, and another
/// account's repository starts anew.
final _foundProvider = Provider<Map<String, List<ChatTopic>>>((ref) {
  ref.watch(chatRepositoryProvider);
  return {};
});

/// A chat's topics. Asks a model only in [find], which is a tap: that is
/// also what allows it to read an encrypted chat, like asking for a reply.
class ChatTopicsNotifier extends Notifier<ChatTopics> {
  ChatTopicsNotifier(this.chatId);

  final String chatId;
  Completer<void>? _cancel;

  @override
  ChatTopics build() {
    // Leaving the chat stops the search, and so does excluding it.
    ref.onDispose(stop);
    final kept = ref.watch(nowKeptFromAiProvider);
    // The ids alone: a message that arrives must not stop the search.
    final ids = ref.watch(
      chatsProvider.select((chats) {
        final chat = ChatContent.find(chats.value, chatId)?.chat;
        return chat == null ? null : [chat.id, ...chat.roomIds].join('\n');
      }),
    );
    final offered =
        ids != null &&
        ref.watch(autoReplyEndpointProvider.select((e) => e != null)) &&
        !kept([chatId, ...ids.split('\n')]);
    return offered
        ? ChatTopics(
            offered: true,
            topics: ref.watch(_foundProvider)[chatId] ?? const [],
          )
        : const ChatTopics();
  }

  /// Looks for the topics of [messages], newest first.
  Future<void> find(List<WeftMessage> messages) async {
    final endpoint = ref.read(autoReplyEndpointProvider);
    if (!state.offered || endpoint == null || _cancel != null) return;
    final cancel = _cancel = Completer<void>();
    final found = ref.read(_foundProvider);
    final client = ref.read(chatTopicClientProvider);
    state = ChatTopics(
      offered: true,
      search: ChatTopicSearch.looking,
      topics: state.topics,
    );
    final topics = await askChatTopics(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      messages: messages,
      transcript: recentConversationTranscript(
        messages,
        maxMessages: kChatTopicMessages,
        maxChars: kChatTopicChars,
      ),
      language: weftPlatformL10n().localeName.split('_').first,
      thinking: endpoint.budget.thinking,
      client: client,
      cancel: cancel.future,
    );
    if (cancel.isCompleted || !ref.mounted) return;
    _cancel = null;
    // Nothing new found leaves what was there.
    if (topics.isNotEmpty) found[chatId] = topics;
    state = ChatTopics(
      offered: true,
      search: topics.isEmpty ? ChatTopicSearch.none : ChatTopicSearch.idle,
      topics: topics.isEmpty ? state.topics : topics,
    );
  }

  /// Stops looking.
  void stop() {
    final cancel = _cancel;
    _cancel = null;
    if (cancel == null || cancel.isCompleted) return;
    cancel.complete();
  }

  /// [stop], for the chip.
  void giveUp() {
    stop();
    state = ChatTopics(offered: state.offered, topics: state.topics);
  }
}

final chatTopicsProvider = NotifierProvider.autoDispose
    .family<ChatTopicsNotifier, ChatTopics, String>(ChatTopicsNotifier.new);
