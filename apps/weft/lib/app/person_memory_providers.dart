import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show MatrixNotificationSession;
import 'package:weft_merge/weft_merge.dart' show IdentityGraph, MergedTimeline;
import 'package:weft_store/weft_store.dart';

import '../data/room_history.dart';
import '../services/ai/auto_reply_service.dart' show AutoReplyEndpoint;
import '../services/ai/conversation_context.dart' show kAiContextMessages;
import '../services/ai/event_title.dart'
    show messageWords, recentConversationTranscript, transcriptLength;
import '../services/ai/voice_transcripts.dart';
import '../services/ai/memory_learner.dart';
import '../services/ai/person_memory.dart';
import '../services/ai/writing_style.dart';
import '../services/status/status_feed.dart' show isStatusBroadcastChat;
import 'ai_features.dart';
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'memory_places.dart';
import 'providers.dart';
import 'search_providers.dart' show appInForegroundProvider;
import 'session_providers.dart';
import 'stores.dart';
import 'transcription_service.dart';

/// The three switches of personal memory, read out of the settings store.
///
/// The master switch and automatic learning on once an AI is set up unless
/// the user chose otherwise — see [aiFeatureOn] — and the encrypted-chat one
/// off unless set; every one read per use rather than captured, so turning the memory
/// off affects the next reply chip and not the next launch.
@immutable
class PersonMemorySettings {
  const PersonMemorySettings({
    this.useInAi = false,
    this.autoLearn = true,
    this.encryptedChats = false,
  });

  factory PersonMemorySettings.fromStore(SettingsStore settings) {
    final abilities = AiAbilities.of(settings);
    return PersonMemorySettings(
      useInAi: aiFeatureOn(settings, AiFeatureSwitch.personMemory, abilities),
      autoLearn: aiFeatureOn(
        settings,
        AiFeatureSwitch.memoryLearning,
        abilities,
      ),
      encryptedChats: settings.getBool(WeftSettings.personMemoryEncryptedChats),
    );
  }

  /// The master switch: whether memory is ever sent to the model, with
  /// anything. Off means no memory in any prompt and nothing learned.
  final bool useInAi;

  /// Whether the memory keeps itself up to date in the background, on top of
  /// the "Learn now" button that always learns when asked. See
  /// `MemoryLearner`.
  final bool autoLearn;

  /// Whether learning runs on its own now: both switches on.
  bool get learnsAutomatically => useInAi && autoLearn;

  /// Whether an end-to-end encrypted conversation may be sent to learn from.
  final bool encryptedChats;

  /// Whether a conversation may be sent to propose facts from, given whether
  /// any of it is [encrypted].
  bool mayLearnFrom({required bool encrypted}) =>
      useInAi && (!encrypted || encryptedChats);

  /// Stores what differs from what [settings] say now — only that, so a
  /// switch left alone keeps following its default (see [aiFeatureOn])
  /// rather than being pinned by a change to another one.
  void writeTo(SettingsStore settings) {
    final current = PersonMemorySettings.fromStore(settings);
    if (useInAi != current.useInAi) {
      AiFeatureSwitch.personMemory.write(settings, on: useInAi);
    }
    if (autoLearn != current.autoLearn) {
      AiFeatureSwitch.memoryLearning.write(settings, on: autoLearn);
    }
    if (encryptedChats != current.encryptedChats) {
      settings.setBool(
        WeftSettings.personMemoryEncryptedChats,
        value: encryptedChats,
      );
    }
  }

  PersonMemorySettings copyWith({
    bool? useInAi,
    bool? autoLearn,
    bool? encryptedChats,
  }) => PersonMemorySettings(
    useInAi: useInAi ?? this.useInAi,
    autoLearn: autoLearn ?? this.autoLearn,
    encryptedChats: encryptedChats ?? this.encryptedChats,
  );
}

final personMemorySettingsProvider = Provider<PersonMemorySettings>((ref) {
  ref.watch(settingsRevisionProvider);
  try {
    return PersonMemorySettings.fromStore(ref.read(storesProvider).settings);
  } on Object {
    // Stores not bootstrapped: everything off, the direction a gate fails in.
    return const PersonMemorySettings();
  }
});

/// Writes [settings] and tells every reader.
void savePersonMemorySettings(WidgetRef ref, PersonMemorySettings settings) {
  settings.writeTo(ref.read(storesProvider).settings);
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Every note, learned fact, waiting fact and dismissal, as the keychain
/// holds them.
///
/// Published first and written second, unlike the settings-table notifiers:
/// the keychain is a channel call, and the editor should not wait on it to
/// show what was typed. A write that fails leaves this run's state ahead of
/// the disk, which the next save catches up.
class PersonMemoryNotifier extends Notifier<MemoryBook> {
  @override
  MemoryBook build() {
    final stored = watchStored(ref, (stores) => stores.personMemory);
    // Without stores what there is in memory is all there is.
    if (storesOrNull(ref) == null) return stateOrNull ?? MemoryBook.empty;
    return MemoryBook.decode(stored);
  }

  void _publish(MemoryBook next) {
    state = next;
    try {
      final stores = ref.read(storesProvider);
      unawaited(
        stores.setPersonMemory(next.isEmpty ? null : next.encode()).catchError((
          Object error,
        ) {
          // The type only: the message of a keychain error can quote what
          // it was asked to store.
          debugPrint('weft: person memory: not saved: ${error.runtimeType}');
        }),
      );
    } on Object {
      // No stores — a widget test pumping a screen directly. In memory only.
    }
  }

  /// The current book, for a caller holding the notifier across an await.
  MemoryBook get book => state;

  void saveNote(List<String> keys, String note) =>
      _publish(state.withNote(keys, note));

  /// [update] written into the memory of the chat filed under [chatKeys] and
  /// of its [people] — see [MemoryBook.applyLearning]. Returns how much it
  /// changed.
  int learn(
    MemoryUpdate update, {
    required List<String> chatKeys,
    required List<MemoryPerson> people,
    required List<NumberedFact> numbered,
    List<String>? ownStyleKeys,
    Set<String>? rooms,
    Set<String>? read,
    DateTime? now,
  }) {
    final result = state.applyLearning(
      update,
      chatKeys: chatKeys,
      people: people,
      numbered: numbered,
      ownStyleKeys: ownStyleKeys,
      rooms: rooms,
      read: read,
      now: now ?? DateTime.now(),
    );
    final changed = result.added + result.updated + result.dropped;
    if (changed > 0) _publish(result.book);
    return changed;
  }

  /// What older versions kept for the direct chat under [chatKeys] moved
  /// into its person's memory — see [MemoryBook.foldChatInto]. Nothing is
  /// written when there is nothing to move.
  void fold(List<String> chatKeys, List<String> personKeys) {
    final next = state.foldChatInto(chatKeys, personKeys);
    if (!identical(next, state)) _publish(next);
  }

  /// Every direct chat's memory moved into its person's, once — see
  /// [MemoryBook.mergeDirectChats].
  void mergeDirectChats(
    Iterable<({List<String> chatKeys, List<String> personKeys})> chats,
  ) {
    final next = state.mergeDirectChats(chats);
    if (!identical(next, state)) _publish(next);
  }

  /// The old facts of the people in [alone] given their one room, see
  /// [MemoryBook.placed].
  void place(
    Iterable<({List<String> keys, String room})> alone, {
    required DateTime since,
  }) {
    final next = state.placed(alone, since: since);
    if (!identical(next, state)) _publish(next);
  }

  /// What came from a room that was [replaced] carried over to the new one,
  /// see [MemoryBook.withRoomsReplaced].
  void replaceRooms(Map<String, String> replaced) {
    final next = state.withRoomsReplaced(replaced);
    if (!identical(next, state)) _publish(next);
  }

  /// Temporary facts whose day has passed at [now] gone, or turned into what
  /// they became. Returns how many changed.
  int expire(DateTime now) {
    final result = state.expire(now);
    if (result.changed > 0) _publish(result.book);
    return result.changed;
  }

  /// What the model said of facts learned before facts were sorted — see
  /// [MemoryBook.classify].
  void classify(
    Map<String, FactClass> sorted, {
    required List<LearnedFact> asked,
    required DateTime now,
  }) => _publish(state.classify(sorted, asked: asked, now: now));

  void editLearned(List<String> keys, LearnedFact fact, String text) =>
      _publish(state.editLearned(keys, fact, text, now: DateTime.now()));

  void pinLearned(
    List<String> keys,
    LearnedFact fact, {
    required bool pinned,
  }) => _publish(state.pinLearned(keys, fact, pinned: pinned));

  void deleteLearned(List<String> keys, LearnedFact fact) =>
      _publish(state.deleteLearned(keys, fact));

  /// Takes back the last automatic update.
  void undoAutomatic() => _publish(state.undoAutomatic());

  void accept(List<String> keys, String fact) =>
      _publish(state.accept(keys, fact));

  void promote(List<String> chatKeys, List<String> personKeys, String fact) =>
      _publish(state.promote(chatKeys, personKeys, fact));

  void dismiss(List<String> keys, String fact) =>
      _publish(state.dismiss(keys, fact));

  void forget(List<String> keys) => _publish(state.forget(keys));

  void forgetAll() => _publish(MemoryBook.empty);

  /// Notes from a restored archive: under the keys that have none here, or,
  /// for a restore that [replace]s, instead of everything — the same two
  /// rules the archive's tables are restored by.
  void restore(MemoryBook archived, {bool replace = false}) =>
      _publish(replace ? archived : state.mergedWith(archived));
}

final personMemoryProvider = NotifierProvider<PersonMemoryNotifier, MemoryBook>(
  PersonMemoryNotifier.new,
);

/// The keys the person [chat] is with is filed under — see
/// [personMemoryKeys]. Empty for a group.
List<String> personMemoryKeysFor(IdentityGraph graph, Chat chat) {
  if (chat.isGroup) return const [];
  return personMemoryKeys(
    chat: chat,
    handles: chat.contactId == null
        ? const []
        : graph.handlesInContact(chat.contactId!),
  );
}

/// The keys the one memory shown for [chat] is filed under: for a direct
/// chat the person's — what was the chat's is folded into it, see
/// [MemoryBook.foldChatInto] — and for a group the group's own.
List<String> aboutKeysFor(IdentityGraph graph, Chat chat) =>
    chat.isGroup ? chatMemoryKeys(chat) : personMemoryKeysFor(graph, chat);

/// How many people of a group have their memory considered for one prompt.
const int kAiMemoryPeople = 8;

/// The people of [chat] whose memory a prompt may carry, most relevant first.
///
/// A direct chat has one: the person it is with, under the chat's title. A
/// group has whoever wrote in [recent], the latest speaker first — the one a
/// reply is most likely for — and at most [kAiMemoryPeople] of them. The user's
/// own messages and bridge notices are nobody.
List<MemoryPerson> memoryPeopleFor(
  IdentityGraph graph,
  Chat chat,
  Iterable<WeftMessage> recent,
) {
  if (!chat.isGroup) {
    final keys = personMemoryKeysFor(graph, chat);
    return keys.isEmpty ? const [] : [(name: chat.title, keys: keys)];
  }
  List<NetworkHandle> handlesOf(String matrixUserId) {
    final contact = graph.contactIdForUser(matrixUserId);
    return contact == null ? const [] : graph.handlesInContact(contact);
  }

  final seen = <String>{};
  final people = <MemoryPerson>[];
  final newestFirst = recent.toList()
    ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
  for (final m in newestFirst) {
    if (m.isOwn ||
        m.isBridgeNotice ||
        m.isNetworkNotice ||
        !seen.add(m.senderId)) {
      continue;
    }
    people.add((
      name: m.senderName,
      keys: personKeysForSender(m.senderId, handlesOf),
    ));
    if (people.length >= kAiMemoryPeople) break;
  }
  return people;
}

/// What the prompts for [chat] are told, from [book]: the chat's memory and
/// the memory of [people], notes and learned facts, and how everyone writes —
/// the style profiles, and the user's habits and [ownMessages] here. Null when
/// there is none.
///
/// A direct chat's is one memory, its person's — with whatever is still
/// filed under the chat's rooms, until that is folded in.
///
/// [AiMemory.here] is the part a suggestion may use: only what was learned
/// from the rooms [chat] is made of now, and the user's own notes and pins.
/// Of a group's people it has only what was learned in the group itself, not
/// their notes or pins, which are of the chat with each of them. The usual
/// style is in it only when the user checked it, and for a group when they
/// wrote it: a model made it from other chats, with their typical phrases.
AiMemory? aiMemoryFrom(
  MemoryBook book,
  Chat chat,
  List<MemoryPerson> people, {
  Iterable<WeftMessage> ownMessages = const [],
}) {
  final chatKeys = chatMemoryKeys(chat);
  final rooms = chat.roomIds.toSet();
  final direct = chat.isGroup ? null : people.firstOrNull;
  AiMemory build({required bool only, AiMemory? here}) {
    final examples = ownStyleExamples([
      for (final m in ownMessages)
        if (!only || rooms.contains(m.roomId)) m,
    ]);
    final usual = book.styleFor(const [kOwnStyleKey]);
    final mayUse =
        !only ||
        (usual != null &&
            (chat.isGroup
                ? usual.edited || usual.learnedIn(rooms)
                : usual.pinned));
    return AiMemory(
      chat: book.memoryFor(
        [...?direct?.keys, ...chatKeys],
        rooms: rooms,
        only: only,
      ),
      about: direct?.name,
      people: [
        if (direct == null)
          for (final person in people)
            if (only
                    ? _learnedHere(book, person.keys, rooms)
                    : book.memoryFor(person.keys)
                case final note when note.isNotEmpty)
              (name: person.name, note: note),
      ],
      style: AiStyle(
        mine: book.styleFor(chatKeys, rooms: rooms, only: only)?.text ?? '',
        usual: mayUse ? usual?.text ?? '' : '',
        habits: measureWritingHabits(examples)?.describe() ?? '',
        examples: examples,
        theirs: [
          for (final person in people)
            if (only && direct == null
                    ? _styleLearnedHere(book, person.keys, rooms)
                    : book.styleFor(person.keys, rooms: rooms, only: only)
                case final style?)
              (name: person.name, style: style.text),
        ],
      ),
      here: here,
    );
  }

  final memory = build(only: false, here: build(only: true));
  return memory.isEmpty ? null : memory;
}

/// What was learned about the person under [keys] in a group made of [rooms],
/// and nothing they said elsewhere.
String _learnedHere(MemoryBook book, List<String> keys, Set<String> rooms) => [
  for (final f in book.learnedFor(keys, rooms: rooms, only: true))
    if (!f.style && f.learnedIn(rooms)) '- ${f.text}',
].join('\n');

LearnedFact? _styleLearnedHere(
  MemoryBook book,
  List<String> keys,
  Set<String> rooms,
) => book
    .learnedFor(keys, rooms: rooms, only: true)
    .where((f) => f.style && f.learnedIn(rooms))
    .lastOrNull;

/// The user's messages seen per chat this run, for the reply chips on a
/// notification, which arrive with little of the conversation. See
/// [OwnMessageCache].
final ownMessageCacheProvider = Provider<OwnMessageCache>(
  (ref) => OwnMessageCache(),
);

/// What to send with a prompt written for [chat], given the [recent]
/// messages the prompt is written from, or null.
///
/// The one gate every AI feature goes through: null while the master switch
/// is off, and null when nothing is noted. Untrimmed — the composers trim to
/// their endpoint's budget, in `memoryPromptBlock`.
///
/// The user's own messages in [recent], with those seen earlier this run, are
/// the examples of how they write — minus an encrypted chat's while learning
/// from those is off: older messages are more than the feature itself sends.
/// Nor any from a room that was merged into the chat and is out of it again.
final aiMemoryForPromptProvider =
    Provider<AiMemory? Function(Chat chat, Iterable<WeftMessage> recent)>((
      ref,
    ) {
      return (chat, recent) {
        final settings = ref.read(personMemorySettingsProvider);
        if (!settings.useInAi) return null;
        final graph = ref.read(chatRepositoryProvider).identityGraph;
        final rooms = chat.roomIds.toSet();
        return aiMemoryFrom(
          ref.read(personMemoryProvider),
          chat,
          memoryPeopleFor(graph, chat, recent),
          ownMessages: ref
              .read(ownMessageCacheProvider)
              .remember(chat.id, [
                for (final m in recent)
                  if (settings.mayLearnFrom(encrypted: m.encrypted)) m,
              ])
              .where((m) => rooms.contains(m.roomId)),
        );
      };
    });

/// How asking the model about a conversation ended.
enum PersonFactsOutcome {
  /// The memory was updated; how many facts changed is
  /// [PersonFactsResult.changed].
  learned,

  /// The model answered, with nothing that is not already remembered.
  nothingNew,

  /// The memory switch is off. Nothing was sent.
  memoryOff,

  /// The conversation is end-to-end encrypted and learning from encrypted
  /// chats is off. Nothing was sent.
  encrypted,

  /// No endpoint, or no Pro. Nothing was sent.
  noEndpoint,

  /// A conversation with nothing to learn from. Nothing was sent.
  nothingToSend,

  /// The request failed: the server could not be reached, or answered with an
  /// error status, which is [PersonFactsResult.status].
  failed,

  /// The model did not answer in the time it is given.
  timedOut,

  /// The model used its whole budget before it wrote an answer.
  cutOff,

  /// The model answered, but with no changes in a shape that could be read.
  unreadable,
}

typedef PersonFactsResult = ({
  PersonFactsOutcome outcome,

  /// How many facts were added, rewritten or dropped.
  int changed,

  /// The HTTP status a [PersonFactsOutcome.failed] request was answered with.
  int? status,
});

/// [timeline]'s messages, paged back until there are [wanted] of them, the
/// history runs out, or [patience] is up — whichever comes first.
///
/// The time cap is for a chat on a slow homeserver: "Learn from chat" should
/// read what it could fetch in a few seconds rather than keep the user
/// waiting for the five-hundredth message.
///
/// With [since], [wanted] of them from before that day, and [most] in all.
Future<List<WeftMessage>> loadHistoryForAi(
  MergedTimeline timeline,
  int wanted, {
  DateTime? since,
  int? most,
  Duration patience = const Duration(seconds: 10),
}) async {
  final stop = DateTime.now().add(patience);
  var messages = timeline.view().messages;
  bool enough() {
    if (since == null) return messages.length >= wanted;
    return messages.length >= (most ?? wanted) ||
        messages.where((m) => m.timestamp.isBefore(since)).length >= wanted;
  }

  while (!enough() &&
      timeline.hasMoreHistory &&
      DateTime.now().isBefore(stop)) {
    try {
      // A page can hold nothing to show; [stop] is what ends this.
      await timeline
          .loadMore(
            count: since == null
                ? (wanted - messages.length).clamp(30, 100)
                : 100,
          )
          .timeout(stop.difference(DateTime.now()));
    } on Object catch (error) {
      debugPrint('weft: learn facts: history stopped: ${error.runtimeType}');
      break;
    }
    messages = timeline.view().messages;
  }
  return messages;
}

/// The most requests one tap on "Learn now" makes.
const int kLearnNowPasses = 6;

/// How long "Learn now" loads history for when it looks for old facts.
const Duration kLearnNowPatience = Duration(seconds: 40);

/// [messages] in parts that each fit one learning request, oldest first: the
/// newest, and those before it back to what the facts from [learnedOn] were
/// learned from — [maxMessages] before the first of those days. Without any,
/// everything in one part, which is cut to the newest that fit.
///
/// At most [kLearnNowPasses]. Where that is not enough for all, the newest
/// part and those that end on such a day, then the ones after them.
List<List<WeftMessage>> learningParts(
  List<WeftMessage> messages, {
  required int maxMessages,
  required int maxChars,
  List<DateTime> learnedOn = const [],
}) {
  if (learnedOn.isEmpty || messages.isEmpty) return [messages];
  final days = [...learnedOn]..sort();

  /// How many messages were there on [day].
  int until(DateTime day) {
    final i = messages.indexWhere((m) => !m.timestamp.isBefore(day));
    return i < 0 ? messages.length : i;
  }

  final first = math.max(0, until(days.first) - maxMessages);
  final parts = <({int start, int end})>[];
  var end = messages.length;
  while (end > first) {
    var start = end;
    var chars = 0;
    while (start > first && end - start < maxMessages) {
      final m = messages[start - 1];
      chars += transcriptLength(m);
      // The line that says which day it was, where another one starts.
      if (start == end ||
          messages[start].timestamp.toLocal().day !=
              m.timestamp.toLocal().day) {
        chars += 32;
      }
      if (chars > maxChars && start < end) break;
      start--;
    }
    parts.add((start: start, end: end));
    end = start;
  }
  if (parts.isEmpty) return [messages];
  final wanted = {
    0,
    for (final day in days.reversed)
      parts.indexWhere((p) => p.start < math.max(1, until(day))),
    for (var i = 0; i < parts.length; i++) i,
  }.where((i) => i >= 0).take(kLearnNowPasses).toList()..sort();
  return [
    for (final i in wanted.reversed)
      messages.sublist(parts[i].start, parts[i].end),
  ];
}

/// "Learn now": [learnPersonFacts] over what [load] brings, and where the
/// chat has facts nobody knows the room of, further back, to where they were
/// learned. Only when the user asks for it, since each part is a request.
///
/// The older parts only add: what they say of a plan or an address may be out
/// of date. The newest comes last, and may correct them.
Future<PersonFactsResult> learnNow({
  required PersonMemorySettings settings,
  required AutoReplyEndpoint? endpoint,
  required PersonMemoryNotifier memory,
  required Chat chat,
  required List<MemoryPerson> people,
  required LoadHistory load,
  VoiceTranscripts? voices,
  LlmClient? client,
}) async {
  final room = endpoint?.budget.forFeature(AiFeature.learnFacts);
  final wanted = room?.maxMessages ?? kAiContextMessages;
  final keys = chat.isGroup
      ? chatMemoryKeys(chat)
      : people.firstOrNull?.keys ?? chatMemoryKeys(chat);
  final learnedOn = {for (final f in memory.book.unplacedFor(keys)) f.at};
  final messages = await load(
    wanted,
    since: learnedOn.fold<DateTime?>(
      null,
      (a, b) => a == null || b.isBefore(a) ? b : a,
    ),
  );
  final parts = learningParts(
    messages,
    maxMessages: wanted,
    maxChars: room?.transcriptChars ?? 1 << 30,
    learnedOn: [...learnedOn],
  );
  var changed = 0;
  PersonFactsResult? last;
  for (final part in parts) {
    last = await learnPersonFacts(
      settings: settings,
      endpoint: endpoint,
      memory: memory,
      chat: chat,
      people: people,
      messages: part,
      client: client,
      voices: voices,
      older: !identical(part, parts.last),
    );
    changed += last.changed;
    final goOn = switch (last.outcome) {
      PersonFactsOutcome.learned ||
      PersonFactsOutcome.nothingNew ||
      PersonFactsOutcome.nothingToSend ||
      // This part is; another may not be.
      PersonFactsOutcome.encrypted ||
      PersonFactsOutcome.unreadable => true,
      _ => false,
    };
    if (!goOn) break;
  }
  return changed == 0
      ? last!
      : (outcome: PersonFactsOutcome.learned, changed: changed, status: null);
}

/// Loads a chat's history, see [loadHistoryForAi].
typedef LoadHistory =
    Future<List<WeftMessage>> Function(int wanted, {DateTime? since});

/// Asks the model what to change in what is remembered about [chat] from its
/// [messages], and writes the answer into the chat's and its [people]'s
/// memory.
///
/// Never touches a note the user wrote or a fact they pinned:
/// [PersonMemoryNotifier.learn] only adds, rewrites and drops learned facts,
/// and the last update can be undone. Every gate is checked here, before
/// anything is sent, so the two ways in — the "Learn now" button and the
/// background `MemoryLearner` — cannot disagree about what may leave the
/// device: the master switch, the encrypted-chat switch, and the endpoint
/// (which is also the Pro gate). How much of the conversation goes is the
/// model's: its window's share for learning (see `LlmBudget`), up to hundreds
/// of messages on a big one.
///
/// [older] messages than the chat's newest only add facts.
Future<PersonFactsResult> learnPersonFacts({
  required PersonMemorySettings settings,
  required AutoReplyEndpoint? endpoint,
  required PersonMemoryNotifier memory,
  required Chat chat,
  required List<MemoryPerson> people,
  required Iterable<WeftMessage> messages,
  VoiceTranscripts? voices,
  LlmClient? client,
  Future<void>? cancel,
  DateTime? now,
  bool background = false,
  bool older = false,
}) async {
  PersonFactsResult done(
    PersonFactsOutcome outcome, {
    int changed = 0,
    int? status,
  }) => (outcome: outcome, changed: changed, status: status);
  if (!settings.useInAi) return done(PersonFactsOutcome.memoryOff);
  final roomKeys = chatMemoryKeys(chat);
  if (roomKeys.isEmpty) return done(PersonFactsOutcome.nothingToSend);
  // A direct chat learns into its person's memory, the one it shows.
  final direct = chat.isGroup ? null : people.firstOrNull;
  final keys = direct?.keys ?? roomKeys;
  if (!settings.mayLearnFrom(encrypted: messages.any((m) => m.encrypted))) {
    return done(PersonFactsOutcome.encrypted);
  }
  if (endpoint == null) return done(PersonFactsOutcome.noEndpoint);
  // Voice notes read as what was said: stored transcripts throughout, and
  // the newest ones transcribed now where transcription is set up.
  final recent = await heardMessages(voices, messages);
  final room = endpoint.budget.forFeature(AiFeature.learnFacts);
  final transcript = recentConversationTranscript(
    recent,
    maxMessages: room.maxMessages,
    maxChars: room.transcriptChars,
    // Which day "tomorrow" was said on decides when a temporary fact goes.
    dayMarker: (day) => '--- ${promptDay(day)} ---',
  );
  if (transcript.isEmpty) {
    debugPrint(
      'weft: learn facts: ${recent.length} messages loaded, none in words',
    );
    return done(PersonFactsOutcome.nothingToSend);
  }

  if (direct != null) memory.fold(roomKeys, direct.keys);
  final book = memory.book;
  final memoryChars = endpoint.budget.memoryChars;
  // The rooms it is made of now, and those of what is read here: what is
  // learned is used only in a chat that has them.
  final rooms = chat.roomIds.toSet();
  final read = {
    for (final m in recent)
      if (messageWords(m) != null) m.roomId,
  };
  final numbered = book.numberedFacts(
    keys,
    people,
    maxChars: memoryChars,
    rooms: rooms,
  );
  final style = styleLearningFor(book, chat, people, recent);
  Object? failure;
  final update = await requestMemoryUpdate(
    baseUrl: endpoint.baseUrl,
    model: endpoint.model,
    apiKey: endpoint.apiKey,
    transcript: transcript,
    chatTitle: chat.title,
    people: [for (final p in people) p.name],
    fixed: fixedMemoryText(
      book,
      keys,
      people,
      maxChars: memoryChars,
      rooms: rooms,
    ),
    numbered: numbered,
    style: style,
    today: now ?? DateTime.now(),
    budget: endpoint.budget,
    client: client,
    cancel: cancel,
    onError: (error) => failure = error,
    promptTemplate: endpoint.prompts[AiPrompt.memoryLearning],
    background: background,
  );
  if (failure != null || update == null) {
    debugPrint(
      'weft: learn facts: ${recent.length} messages loaded, '
      '${transcript.length} sent, failed: '
      '${failure is PersonFactsFailure ? failure : failure.runtimeType}',
    );
    return switch (failure) {
      PersonFactsFailure(error: PersonFactsError.cutOff) => done(
        PersonFactsOutcome.cutOff,
      ),
      PersonFactsFailure(error: PersonFactsError.unreadable) => done(
        PersonFactsOutcome.unreadable,
      ),
      PersonFactsFailure(:final status) => done(
        PersonFactsOutcome.failed,
        status: status,
      ),
      TimeoutException() => done(PersonFactsOutcome.timedOut),
      _ => done(PersonFactsOutcome.failed),
    };
  }
  final changed = memory.learn(
    // A profile only for someone who wrote enough here to have one.
    older ? MemoryUpdate(adds: update.adds) : update.withStyles(style.mayLearn),
    chatKeys: keys,
    people: people,
    // Numbered against the book as it was sent; an edit made meanwhile is
    // found by its text, or the change to it is skipped.
    numbered: numbered,
    ownStyleKeys: roomKeys,
    rooms: rooms,
    read: read,
    now: now,
  );
  debugPrint(
    'weft: learn facts: ${recent.length} messages loaded, '
    '${transcript.length} sent, $update, $changed changed',
  );
  return changed > 0
      ? done(PersonFactsOutcome.learned, changed: changed)
      : done(PersonFactsOutcome.nothingNew);
}

/// What the learning prompt is told about how everyone in [chat] writes: the
/// style profiles in [book] so far, and the habits measured in [messages] —
/// the user's own, and each of [people]'s.
///
/// In a direct chat the person is whoever is not the user; in a group, the
/// sender of that name.
///
/// Only profiles from the rooms of [chat] are told, so that none of the
/// phrases of another chat gets into this one's. The usual style is of all
/// chats: unless the user checked it, or it came from this chat alone, it
/// stays as it is.
StyleLearning styleLearningFor(
  MemoryBook book,
  Chat chat,
  List<MemoryPerson> people,
  Iterable<WeftMessage> messages,
) {
  final list = messages.toList();
  String habitsOf(bool Function(WeftMessage m) whose) =>
      measureWritingHabits(wordsOf(list.where(whose)))?.describe() ?? '';
  final theirHabits = <String, String>{};
  for (final person in people) {
    final habits = habitsOf(
      (m) =>
          !m.isOwn &&
          !m.isBridgeNotice &&
          !m.isNetworkNotice &&
          (!chat.isGroup || m.senderName == person.name),
    );
    if (habits.isNotEmpty) theirHabits[person.name] = habits;
  }
  final rooms = chat.roomIds.toSet();
  final usual = book.styleFor(const [kOwnStyleKey]);
  final kept = usual != null && !usual.usableIn(rooms);
  return StyleLearning(
    mine:
        book.styleFor(chatMemoryKeys(chat), rooms: rooms, only: true)?.text ??
        '',
    usual: kept ? '' : usual?.text ?? '',
    usualKept: kept,
    theirs: {
      for (final person in people)
        if (book.styleFor(person.keys, rooms: rooms, only: true)
            case final style?)
          person.name: style.text,
    },
    myHabits: habitsOf((m) => m.isOwn),
    theirHabits: theirHabits,
  );
}

/// What the user wrote and pinned about the chat under [chatKeys] and its
/// [people], for the learning prompt to leave alone: the notes and the pinned
/// facts, each cut to a share of [maxChars].
///
/// Given the [rooms] of a group, nothing about its people that was not learned
/// there: repeated into the group's memory, it would pass for the group's.
String fixedMemoryText(
  MemoryBook book,
  List<String> chatKeys,
  List<MemoryPerson> people, {
  required int maxChars,
  Set<String>? rooms,
}) {
  String fixed(List<String> keys, int chars, {bool hereOnly = false}) {
    final pinned = [
      for (final f in book.learnedFor(keys, rooms: rooms))
        if (f.pinned && (!hereOnly || f.learnedIn(rooms!))) '- ${f.text}',
    ];
    final text = [
      if (!hereOnly) book.noteFor(keys),
      if (pinned.isNotEmpty) pinned.join('\n'),
    ].where((t) => t.isNotEmpty).join('\n');
    return trimPersonMemory(text, maxChars: chars);
  }

  // A direct chat's memory is its person's: one, under their name.
  final chatId = chatKeys.join('\u0000');
  final direct = people
      .where((p) => p.keys.join('\u0000') == chatId)
      .firstOrNull;
  final others = [
    for (final p in people)
      if (p != direct) p,
  ];
  final share = others.isEmpty ? maxChars : maxChars ~/ 2;
  final parts = [
    if (fixed(chatKeys, share) case final chat when chat.isNotEmpty)
      direct == null
          ? 'About this group:\n$chat'
          : 'About ${direct.name}:\n$chat',
    for (final p in others)
      if (fixed(
            p.keys,
            math.max(160, share ~/ others.length),
            hereOnly: rooms != null,
          )
          case final note when note.isNotEmpty)
        'About ${p.name}:\n$note',
  ];
  return parts.join('\n\n');
}

/// Where [MemoryLearner] keeps its per-chat counts: how many messages arrived
/// since each chat was last read, and when. Counts and times only, never
/// anything a message said.
const String kMemoryLearnLogSetting = 'ai.person_memory_learn_log';

/// The background learner, or null when this build cannot have one — demo
/// mode, or before the session is up. Whether it *acts* is
/// [PersonMemorySettings.learnsAutomatically] and an endpoint, read per check.
final memoryLearnerProvider = Provider<MemoryLearner?>((ref) {
  if (kDemoMode) return null;
  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;

  final repository = ref.watch(chatRepositoryProvider);
  final settings = storesOrNull(ref)?.settings;
  final learner = MemoryLearner(
    incoming: MatrixNotificationSession.forClient(
      session.client,
    ).incomingMessages,
    chatForRoom: repository.chatForRoom,
    chatById: (id) => (ref.read(chatsProvider).value ?? const <Chat>[])
        .where((c) => c.id == id)
        .firstOrNull,
    isServiceChat: repository.serviceChatIds.contains,
    isBroadcast: isStatusBroadcastChat,
    enabled: () =>
        ref.read(personMemorySettingsProvider).learnsAutomatically &&
        ref.read(autoReplyEndpointProvider) != null,
    learn: (chat, state) => learnInBackground(ref, chat, state),
    load: () => {
      for (final MapEntry(:key, :value)
          in (settings?.getJson(kMemoryLearnLogSetting) ??
                  const <String, Object?>{})
              .entries)
        key: MemoryLearnState.fromJson(value),
    },
    save: settings == null
        ? null
        : (states) => settings.setJson(kMemoryLearnLogSetting, {
            for (final MapEntry(:key, :value) in states.entries)
              key: value.toJson(),
          }),
    foreground: ref.watch(appInForegroundProvider),
  );
  ref.onDispose(() => unawaited(learner.dispose()));
  return learner;
});

/// One background pass over [chat]: its recent history, as much as the model
/// has room for on the first pass and what arrived since the last one (with
/// some of what led up to it) after that, through [learnPersonFacts] and its
/// gates. True when the pass went through, whatever it learned.
Future<bool> learnInBackground(
  Ref ref,
  Chat chat,
  MemoryLearnState state,
) async {
  final endpoint = ref.read(autoReplyEndpointProvider);
  if (endpoint == null) return false;
  final repository = ref.read(chatRepositoryProvider);
  final most = endpoint.budget.forFeature(AiFeature.learnFacts).maxMessages;
  final wanted = state.lastLearned == null
      ? most
      : (state.newMessages + kAiContextMessages).clamp(
          kAiContextMessages,
          most,
        );
  final messages = await loadHistoryForAi(
    await repository.timelineFor(chat.id),
    wanted,
  );
  final settings = ref.read(personMemorySettingsProvider);
  // What the chips on this chat's next notification can show as the user's
  // voice, under the same gate as learning from it.
  ref.read(ownMessageCacheProvider).remember(chat.id, [
    for (final m in messages)
      if (settings.mayLearnFrom(encrypted: m.encrypted)) m,
  ]);
  final result = await learnPersonFacts(
    voices: ref.read(transcriptionServiceProvider),
    settings: settings,
    endpoint: endpoint,
    memory: ref.read(personMemoryProvider.notifier),
    chat: chat,
    people: memoryPeopleFor(repository.identityGraph, chat, messages),
    // The newest [wanted]: a chat already open has more loaded than that.
    messages: messages.length > wanted
        ? messages.sublist(messages.length - wanted)
        : messages,
    background: true,
  );
  debugPrint('weft: memory pass: ${result.outcome.name} ${result.changed}');
  return switch (result.outcome) {
    PersonFactsOutcome.failed ||
    PersonFactsOutcome.timedOut ||
    PersonFactsOutcome.cutOff ||
    PersonFactsOutcome.unreadable ||
    PersonFactsOutcome.noEndpoint ||
    PersonFactsOutcome.memoryOff => false,
    _ => true,
  };
}

/// How often temporary facts are checked for having passed while Sennit
/// runs; also on every start and every return to the front.
const Duration kMemoryExpiryTick = Duration(hours: 1);

/// Keeps personal memory tidy on the device, with no server: moves each
/// direct chat's memory into its person's, once the chats are known (see
/// [MemoryBook.mergeDirectChats]), and lets temporary facts go when their day
/// has passed ([MemoryBook.expire]).
///
/// And once, the facts learned before facts were sorted into lasting and
/// temporary are sorted — through the model, so only while automatic
/// learning is on and there is an endpoint, [kClassifyBatch] at a time, one
/// request after the other. A batch that fails is tried again on the next
/// start or return to the front.
class MemoryHousekeeper {
  MemoryHousekeeper({
    required PersonMemoryNotifier Function() memory,
    required bool Function() mayAsk,
    required AutoReplyEndpoint? Function() endpoint,
    Map<String, String> Function()? replacedRooms,
    Future<void> Function()? placeOldFacts,
    ValueListenable<bool>? foreground,
    DateTime Function()? now,
  }) : _memory = memory,
       _replacedRooms = replacedRooms,
       _placeOldFacts = placeOldFacts,
       _mayAsk = mayAsk,
       _endpoint = endpoint,
       _foreground = foreground,
       _now = now ?? DateTime.now;

  final PersonMemoryNotifier Function() _memory;
  final bool Function() _mayAsk;
  final AutoReplyEndpoint? Function() _endpoint;
  final Map<String, String> Function()? _replacedRooms;
  final Future<void> Function()? _placeOldFacts;
  final ValueListenable<bool>? _foreground;
  final DateTime Function() _now;

  Map<String, String> _carriedOver = const {};
  Timer? _ticker;
  bool _sorting = false;
  bool _started = false;
  bool _disposed = false;
  bool _merged = false;
  List<({List<String> chatKeys, List<String> personKeys})>? _waiting;

  void start() {
    if (_started) return;
    _started = true;
    _foreground?.addListener(_onForeground);
    _ticker = Timer.periodic(kMemoryExpiryTick, (_) => tidy());
    if (_waiting case final chats?) directChatsKnown(chats);
    tidy();
  }

  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _foreground?.removeListener(_onForeground);
  }

  void _onForeground() {
    if (_foreground?.value ?? true) tidy();
  }

  /// The direct chats, each as its rooms' keys and its person's, for the
  /// move — held until [start] when they come before it. Once a run: the
  /// run after the one that moved them finds the book moved and drops its
  /// backup, and a chat missed is folded when it is opened or learned from.
  void directChatsKnown(
    List<({List<String> chatKeys, List<String> personKeys})> chats,
  ) {
    if (_disposed) return;
    if (!_started) {
      _waiting = chats;
      return;
    }
    _carryOver();
    if (_merged) return;
    _waiting = null;
    _merged = true;
    try {
      _memory().mergeDirectChats(chats);
    } on Object catch (error) {
      debugPrint('weft: memory merge failed: ${error.runtimeType}');
    }
    unawaited(
      Future.sync(() => _placeOldFacts?.call()).catchError((Object error) {
        debugPrint('weft: placing old facts failed: ${error.runtimeType}');
      }),
    );
  }

  /// What was learned in a room that was replaced since, for the new one.
  void _carryOver() {
    final replaced = _replacedRooms?.call() ?? const {};
    if (mapEquals(replaced, _carriedOver)) return;
    _carriedOver = replaced;
    _memory().replaceRooms(replaced);
  }

  /// Lets what has passed go, then sorts what was never sorted.
  void tidy() {
    if (_disposed) return;
    final changed = _memory().expire(_now());
    if (changed > 0) debugPrint('weft: memory: $changed facts expired');
    unawaited(sortOldFacts());
  }

  /// Sorts the facts learned before they were sorted as they are learned,
  /// a batch at a time, until none are left or a batch fails.
  Future<void> sortOldFacts() async {
    if (_sorting || _disposed) return;
    _sorting = true;
    try {
      while (!_disposed && _mayAsk()) {
        final endpoint = _endpoint();
        if (endpoint == null) return;
        final memory = _memory();
        final batch = memory.book.unchecked.take(kClassifyBatch).toList();
        if (batch.isEmpty) return;
        final sorted = await requestFactClasses(
          baseUrl: endpoint.baseUrl,
          model: endpoint.model,
          apiKey: endpoint.apiKey,
          facts: batch,
          today: _now(),
          budget: endpoint.budget,
        );
        if (sorted == null || _disposed) return;
        memory.classify(sorted, asked: batch, now: _now());
      }
    } on Object catch (error) {
      debugPrint('weft: sort facts failed: ${error.runtimeType}');
    } finally {
      _sorting = false;
    }
  }
}

/// The [MemoryHousekeeper], or null in demo mode. Started with the session,
/// like the learner.
final memoryHousekeeperProvider = Provider<MemoryHousekeeper?>((ref) {
  if (kDemoMode) return null;
  final keeper = MemoryHousekeeper(
    memory: () => ref.read(personMemoryProvider.notifier),
    mayAsk: () => ref.read(personMemorySettingsProvider).learnsAutomatically,
    endpoint: () => ref.read(autoReplyEndpointProvider),
    replacedRooms: () => switch (ref.read(chatRepositoryProvider)) {
      final RoomHistory rooms => rooms.replacedRooms,
      _ => const {},
    },
    placeOldFacts: () => _placeOldFacts(ref),
    foreground: ref.watch(appInForegroundProvider),
  );
  ref.listen(chatsProvider, (_, next) {
    final chats = next.value;
    if (chats == null || chats.isEmpty) return;
    final graph = ref.read(chatRepositoryProvider).identityGraph;
    keeper.directChatsKnown([
      for (final chat in chats)
        if (!chat.isGroup)
          (
            chatKeys: chatMemoryKeys(chat),
            personKeys: personMemoryKeysFor(graph, chat),
          ),
    ]);
  }, fireImmediately: true);
  ref.onDispose(keeper.dispose);
  return keeper;
});

/// [placeOldFacts] with what this device has, unless it was done: once, and
/// again only for facts that came since.
Future<void> _placeOldFacts(Ref ref) async {
  final rooms = ref.read(chatRepositoryProvider);
  final settings = storesOrNull(ref)?.settings;
  final since = settings?.getInt(WeftSettings.reviewFirstSeenMs);
  if (rooms is! RoomHistory || settings == null || since == null) return;
  final done = settings.getInt(WeftSettings.memoryPlacedMs) ?? 0;
  final now = DateTime.now().millisecondsSinceEpoch;
  final log = settings.getJson(kMemoryLearnLogSetting) ?? const {};
  final complete = await placeOldFacts(
    memory: () => ref.read(personMemoryProvider.notifier),
    graph: () => ref.read(chatRepositoryProvider).identityGraph,
    chats: () => ref.read(chatsProvider).value ?? const [],
    rooms: rooms as RoomHistory,
    readRooms: [
      for (final MapEntry(:key, :value) in log.entries)
        if (MemoryLearnState.fromJson(value).lastLearned != null) key,
    ],
    since: DateTime.fromMillisecondsSinceEpoch(math.max(since, done)),
  );
  if (complete) settings.setInt(WeftSettings.memoryPlacedMs, now);
}
