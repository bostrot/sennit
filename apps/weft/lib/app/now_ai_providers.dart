import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart' show LlmClient, kLlmMinTranscriptChars;
import 'package:weft_domain/weft_domain.dart';

import '../data/matrix_chat_repository.dart' show MatrixChatRepository;
import '../services/account/account_deletion.dart' show ownUserIdProvider;
import '../services/ai/battery_budget.dart';
import '../services/ai/conversation_context.dart' show kAiContextMessages;
import '../services/ai/event_title.dart' show recentConversationTranscript;
import '../services/ai/image_reading.dart' show kImageReadWait;
import '../services/ai/voice_transcripts.dart' show heardMessages;
import '../services/now/now_context.dart';
import '../services/now/now_summary.dart';
import '../services/now/now_work.dart';
import 'ai_features.dart';
import 'auto_reply_providers.dart';
import 'image_reader_providers.dart';
import 'localisation.dart';
import 'now_providers.dart';
import 'person_memory_providers.dart';
import 'providers.dart';
import 'reply_draft_providers.dart';
import 'search_providers.dart';
import 'stores.dart';
import 'thread_attention.dart';
import 'todo_providers.dart';
import 'transcription_service.dart';

/// Where suggested answers to the question in front stand.
enum NowHelpState {
  /// None are offered: no AI, switched off, or a chat kept from it.
  none,

  /// They are asked for on a tap: an encrypted chat, or free requests.
  onTap,

  /// The model has the question.
  thinking,

  /// As many as there are, which may be none.
  done,
}

/// The suggested answers beside the question in front.
@immutable
class NowHelp {
  const NowHelp(this.state, [this.replies = const []]);

  final NowHelpState state;
  final List<String> replies;

  @override
  bool operator ==(Object other) =>
      other is NowHelp &&
      other.state == state &&
      listEquals(other.replies, replies);

  @override
  int get hashCode => Object.hash(state, Object.hashAll(replies));
}

/// A busy group and what is new in it.
typedef NowGroup = ({Chat chat, String summary});

/// Everything on the start tab that comes from a model.
@immutable
class NowAssist {
  const NowAssist({
    this.help = const NowHelp(NowHelpState.none),
    this.groups = const [],
    this.offer = false,
  });

  final NowHelp help;
  final List<NowGroup> groups;

  /// Whether to offer [AiFeatureSwitch.goodToKnow], which nobody has turned
  /// on or off yet.
  final bool offer;

  @override
  bool operator ==(Object other) =>
      other is NowAssist &&
      other.help == help &&
      other.offer == offer &&
      other.groups.length == groups.length &&
      [
        for (var i = 0; i < groups.length; i++)
          other.groups[i].summary == groups[i].summary &&
              other.groups[i].chat.sameContentAs(groups[i].chat),
      ].every((same) => same);

  @override
  int get hashCode => Object.hash(help, offer, groups.length);
}

/// A line about a group, and what it was written from. Null when none came.
typedef _Known = ({String? line, int unread, DateTime at});

/// What this run has asked and been told. In memory only.
///
/// Asks with a [Ref] of its own: an answer may take minutes, and whoever
/// wanted it has been rebuilt by then.
class _Desk {
  _Desk(this._ref);

  final Ref _ref;
  final work = NowWork();

  /// The questions the user asked suggestions for with a tap.
  final asked = <String>{};
  final known = <String, _Known>{};

  /// The same question the chat itself asks when it is opened (see
  /// `ChatView`), and so with the same prompt and limits.
  Future<Object?> suggest(
    Chat chat,
    Future<void> cancel, {
    required bool encryptedToo,
  }) async {
    final messages = await _newest(chat, kAiContextMessages);
    if (messages.any((m) => m.encrypted) && !encryptedToo) return _locked;
    var stopped = false;
    cancel.whenComplete(() => stopped = true).ignore();
    final images = _ref.read(imageReaderProvider);
    await images.readRecent(messages, wait: kImageReadWait);
    if (stopped || !_ref.mounted) return null;
    final heard = await heardMessages(
      _ref.read(transcriptionServiceProvider),
      messages,
    );
    if (stopped || !_ref.mounted) return null;
    return await _ref
        .read(replyDrafterProvider)
        .suggest(
          chat.id,
          chat.title,
          recentConversationTranscript(
            heard,
            maxMessages: kAiContextMessages,
            maxChars: kLlmMinTranscriptChars,
            placeholders: true,
            seen: images.textOf,
          ),
          cancel: cancel,
        );
  }

  /// [chat]'s newest [count] messages, the last one among them even when the
  /// timeline has not caught up with it.
  Future<List<WeftMessage>> _newest(Chat chat, int count) async {
    final timeline = await _ref
        .read(chatRepositoryProvider)
        .timelineFor(chat.id);
    final messages = await loadHistoryForAi(
      timeline,
      count,
      patience: const Duration(seconds: 5),
    );
    final last = chat.lastMessage;
    return [
      if (last != null && !messages.any((m) => m.eventId == last.eventId)) last,
      ...messages.take(count),
    ];
  }

  Future<String?> summary(
    Chat chat,
    Future<void> cancel, {
    required bool encryptedToo,
  }) async {
    final unread = chat.unreadCount;
    final messages = await _newest(
      chat,
      unread < kNowSummaryMessages ? unread : kNowSummaryMessages,
    );
    if (messages.any((m) => m.encrypted) && !encryptedToo) return null;
    if (!_ref.mounted) return null;
    final endpoint = _ref.read(autoReplyEndpointProvider);
    if (endpoint == null) return null;
    return askNowSummary(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      transcript: recentConversationTranscript(
        messages,
        maxMessages: kNowSummaryMessages,
        maxChars: kNowSummaryChars,
      ),
      language: weftPlatformL10n().localeName.split('_').first,
      thinking: endpoint.budget.thinking,
      client: _ref.read(nowSummaryClientProvider),
      cancel: cancel,
    );
  }
}

final _deskProvider = Provider<_Desk>((ref) {
  final desk = _Desk(ref);
  // Another account's repository, another desk.
  ref.watch(chatRepositoryProvider);
  ref.onDispose(desk.work.dispose);
  return desk;
});

/// Stands in for the answers to a chat that turned out to be encrypted.
const Object _locked = Object();

/// The AI client a group's line is asked through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final nowSummaryClientProvider = Provider<LlmClient?>((ref) => null);

/// Whether the battery allows work nobody is waiting for.
final nowExtrasAllowedProvider = FutureProvider.autoDispose<bool>(
  (ref) async => !await batteryTooLowForExtras(),
);

/// Whether a chat is kept from AI, under any of the ids it has had.
final nowKeptFromAiProvider =
    Provider.autoDispose<bool Function(Iterable<String> ids)>((ref) {
      final excluded = ref.watch(
        todoPreferencesProvider.select((p) => p.excludedChats),
      );
      return (ids) => ids.any(excluded.contains);
    });

Iterable<String> _idsOf(Chat chat) => [
  chat.id,
  for (final source in chat.sources) source.roomId,
];

/// The rooms [chat] is made of, as one value to compare.
String _roomsOf(Chat chat) => (chat.roomIds.toList()..sort()).join(' ');

/// How many unread messages make a group a busy one.
const int kNowBusyGroup = 8;

/// How many groups the start tab says something about.
const int _groups = 2;

/// Unread groups with much in them, the fullest first, that are not in the
/// round and not kept from AI.
final nowBusyGroupsProvider =
    NotifierProvider.autoDispose<_BusyGroups, List<Chat>>(_BusyGroups.new);

class _BusyGroups extends Notifier<List<Chat>> {
  @override
  List<Chat> build() {
    final chats = watchAttentionChats(ref) ?? const [];
    final waiting = ref.watch(nowRoundProvider)?.queue.waiting ?? const [];
    final asked = {for (final chat in waiting) chat.id};
    final kept = ref.watch(nowKeptFromAiProvider);
    final leftOut = nowLeftOut(ref, ref.watch(clockProvider)());
    final busy = [
      for (final chat in chats)
        if (chat.isGroup &&
            chat.unreadCount >= kNowBusyGroup &&
            !chat.archived &&
            !chat.muted &&
            !chat.isPendingRequest &&
            !asked.contains(chat.id) &&
            !kept(_idsOf(chat)) &&
            !leftOut(chat))
          chat,
    ]..sort((a, b) => b.unreadCount.compareTo(a.unreadCount));
    return busy.take(_groups).toList();
  }

  @override
  bool updateShouldNotify(List<Chat> previous, List<Chat> next) =>
      !Chat.sameContentList(previous, next);
}

/// Suggested answers and lines about groups, while the start tab is in view.
///
/// Its only gates are the ones the app has: a model that is set up and
/// unlocked, the switch for suggested replies, the chats kept from AI, and
/// the choice about encrypted chats that background learning goes by. Without
/// a model nothing here does anything.
class NowAssistNotifier extends Notifier<NowAssist> {
  @override
  NowAssist build() {
    final desk = ref.watch(_deskProvider);
    final work = desk.work..addListener(ref.invalidateSelf);
    final foreground = ref.watch(appInForegroundProvider)
      ..addListener(ref.invalidateSelf);
    ref.onDispose(() {
      work.removeListener(ref.invalidateSelf);
      foreground.removeListener(ref.invalidateSelf);
    });

    final jobs = <NowJob>[];
    final help = _help(desk, jobs);
    final (:groups, :offer) = _goodToKnow(desk, jobs);

    // Out of view, on another tab or under a chat, nothing goes on.
    work.want(foreground.value ? jobs : const []);
    ref
      ..onCancel(() => work.want(const []))
      ..onResume(() => work.want(foreground.value ? jobs : const []));
    return NowAssist(help: help, groups: groups, offer: offer);
  }

  @override
  bool updateShouldNotify(NowAssist previous, NowAssist next) =>
      previous != next;

  /// With the rooms: an answer written while somebody else was merged into the
  /// chat is not one for whoever is left.
  static String _key(Chat chat) =>
      'reply ${chat.id} ${_roomsOf(chat)} ${chat.lastMessage!.eventId}';

  /// Asks for suggestions about [chat]'s message, where that waits for a tap.
  void suggest(Chat chat) {
    final desk = ref.read(_deskProvider);
    desk.asked.add(_key(chat));
    if (desk.work[_key(chat)] == _locked) desk.work.forget(_key(chat));
    ref.invalidateSelf();
  }

  NowHelp _help(_Desk desk, List<NowJob> jobs) {
    final round = ref.watch(nowRoundProvider);
    final front = round?.front;
    final kept = ref.watch(nowKeptFromAiProvider);
    if (front == null ||
        !ref.watch(aiComposerChipsProvider) ||
        kept(_idsOf(front))) {
      return const NowHelp(NowHelpState.none);
    }
    final encryptedToo = ref.watch(
      personMemorySettingsProvider.select((p) => p.encryptedChats),
    );
    final free = ref.watch(aiAbilitiesProvider).freeRequests;
    bool waits(Chat chat) =>
        !desk.asked.contains(_key(chat)) &&
        (free ||
            (chat.lastMessage!.encrypted && !encryptedToo) ||
            desk.work[_key(chat)] == _locked);
    NowJob job(Chat chat, {required bool urgent}) {
      final tapped = desk.asked.contains(_key(chat));
      return NowJob(
        _key(chat),
        (cancel) =>
            desk.suggest(chat, cancel, encryptedToo: encryptedToo || tapped),
        urgent: urgent,
      );
    }

    // Ahead for the next card, so its answers are there when it comes.
    final next = round!.queue.waiting.elementAtOrNull(1);
    final ahead =
        next != null &&
        !waits(next) &&
        !kept(_idsOf(next)) &&
        (ref.watch(nowExtrasAllowedProvider).value ?? false);
    if (waits(front)) {
      if (ahead) jobs.add(job(next, urgent: false));
      return const NowHelp(NowHelpState.onTap);
    }
    jobs.add(job(front, urgent: true));
    if (ahead) jobs.add(job(next, urgent: false));
    if (!desk.work.isDone(_key(front))) {
      return const NowHelp(NowHelpState.thinking);
    }
    final replies = desk.work[_key(front)];
    return NowHelp(
      NowHelpState.done,
      replies is List<String> ? replies : const [],
    );
  }

  ({List<NowGroup> groups, bool offer}) _goodToKnow(
    _Desk desk,
    List<NowJob> jobs,
  ) {
    const nothing = (groups: <NowGroup>[], offer: false);
    final endpoint = ref.watch(autoReplyEndpointProvider);
    if (endpoint == null || ref.watch(aiAbilitiesProvider).freeRequests) {
      return nothing;
    }
    const feature = AiFeatureSwitch.goodToKnow;
    final on = ref.watch(aiFeatureOnProvider(feature));
    if (!on && ref.watch(aiFeatureSwitchedOffProvider(feature))) return nothing;
    final encryptedToo = ref.watch(
      personMemorySettingsProvider.select((p) => p.encryptedChats),
    );
    final busy = [
      for (final chat in ref.watch(nowBusyGroupsProvider))
        if (encryptedToo || !(chat.lastMessage?.encrypted ?? false)) chat,
    ];
    if (!on) return (groups: const [], offer: busy.isNotEmpty);

    final now = ref.watch(clockProvider)();
    final extras = ref.watch(nowExtrasAllowedProvider).value ?? false;
    final groups = <NowGroup>[];
    for (final chat in busy) {
      final known = desk.known[chat.id];
      if (known?.line case final line?) {
        groups.add((chat: chat, summary: line));
      }
      // Not again for every message in a group that never stops.
      final stale =
          known == null ||
          chat.unreadCount < known.unread ||
          (chat.unreadCount - known.unread >= kNowBusyGroup &&
              now.difference(known.at) >= const Duration(minutes: 30));
      if (!stale || !extras) continue;
      final key = 'group ${chat.id}';
      desk.work.forget(key);
      jobs.add(
        NowJob(key, (cancel) async {
          var stopped = false;
          cancel.whenComplete(() => stopped = true).ignore();
          final line = await desk.summary(
            chat,
            cancel,
            encryptedToo: encryptedToo,
          );
          if (!stopped) {
            desk.known[chat.id] = (
              line: line,
              unread: chat.unreadCount,
              at: now,
            );
          }
          return line;
        }),
      );
    }
    return (groups: groups, offer: false);
  }
}

final nowAssistProvider =
    NotifierProvider.autoDispose<NowAssistNotifier, NowAssist>(
      NowAssistNotifier.new,
    );

/// Turns "Good to know" on, or away for good, from its offer.
void answerGoodToKnow(WidgetRef ref, {required bool on}) {
  AiFeatureSwitch.goodToKnow.write(ref.read(storesProvider).settings, on: on);
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// What the user already told the same person that may answer [message], or
/// null. Looked up on this device alone; see [findOwnWords].
///
/// Only the rooms this chat is made of now, so also a chat that was merged
/// with it, and no longer one that was taken out again. Never another chat.
///
/// Part of the suggested replies: without them, or for a chat kept from AI,
/// there is none.
final nowFoundProvider = FutureProvider.autoDispose
    .family<NowFound?, ({String chatId, String message})>((ref, about) async {
      final kept = ref.watch(nowKeptFromAiProvider);
      if (!ref.watch(aiComposerChipsProvider)) return null;
      final repository = ref.watch(chatRepositoryProvider);
      // Asked again when chats are merged or taken apart.
      ref.watch(
        chatsProvider.select((chats) {
          final chat = ChatContent.find(chats.value, about.chatId)?.chat;
          return chat == null ? null : (_roomsOf(chat), chat.title);
        }),
      );
      final chats = ref.read(chatsProvider).value ?? const [];
      final own = ChatContent.find(chats, about.chatId)?.chat;
      if (own == null || kept(_idsOf(own))) return null;
      final here = own.roomIds.toSet();
      final hidden = ref.read(hiddenFromAllProvider);
      final me = ref.read(ownUserIdProvider);
      try {
        final engine = ref.read(searchEngineProvider);
        return await findOwnWords(
          about.message,
          chatIds: _idsOf(own).toSet(),
          chatTitle: own.title,
          search: engine.search,
          isOwn: repository is MatrixChatRepository
              ? repository.isOwnSender
              : (sender) => sender == me,
          // By its room: the chat it is filed under may be one that somebody
          // else was merged into at the time.
          allowed: (message) =>
              here.contains(message.roomId) &&
              !kept([message.chatId]) &&
              !hidden.contains(message.network),
          now: ref.read(clockProvider)(),
        );
      } on Object catch (error) {
        // No index in the demo or in Sennit Web.
        debugPrint('weft: start tab: ${error.runtimeType}');
        return null;
      }
    });
