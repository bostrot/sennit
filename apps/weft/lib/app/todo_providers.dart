import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart' show AiPrompt;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../services/integrations/home_assistant.dart';
import '../services/status/status_feed.dart' show isStatusBroadcastChat;
import '../services/todo/home_assistant/home_assistant_todo_sync.dart';
import '../services/todo/todo_agent.dart';
import '../services/todo/todo_assistant.dart';
import '../services/todo/todo_difficulty.dart';
import '../services/todo/todo_item.dart';
import '../services/todo/todo_marks.dart';
import '../services/todo/todo_order.dart';
import '../services/todo/todo_sources.dart' show todoAskedAgain;
import '../services/todo/todo_store.dart';
import '../services/todo/todo_words.dart' show readTodoSignals;
import 'ai_features.dart';
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'home_assistant_providers.dart';
import 'person_memory_providers.dart' show aiMemoryForPromptProvider;
import 'providers.dart';
import 'session_providers.dart';
import 'stores.dart';
import 'todo_gamification_providers.dart' show todoGamificationProvider;
import 'transcription_service.dart';

/// The to-do list's settings keys.
///
/// Kept beside the feature rather than in `WeftSettings`: nothing outside the
/// list reads them, and the store takes any key.
abstract final class TodoSettings {
  /// One row per entry under this prefix — see [TodoStore].
  static const String itemPrefix = TodoStore.itemPrefix;

  /// Whether the assistant may read conversations to keep the list. Unset,
  /// on whenever an AI is set up — see [AiFeatureSwitch.todo].
  static const String aiEnabled = 'todo.ai_enabled';

  /// Whether entries are also added to a Home Assistant to-do list, one way
  /// only. From before [HomeAssistantTodoSync], and still followed where it
  /// was on until the user turns it off or the sync on.
  static const String homeAssistantSync = HomeAssistantTodoSync.oneWaySwitch;

  /// The `todo.*` entity they are added to.
  static const String homeAssistantEntity = 'todo.ha_entity';

  /// The chats the assistant never reads for to-dos, one row each — see
  /// [TodoStore.readExcluded]. Under `ai.`, with the other AI choices.
  static const String excludedPrefix = TodoStore.excludedPrefix;

  /// The order of the list, a [TodoOrder]'s name.
  static const String order = TodoStore.order;

  /// Whether levels are worked out where the user set none. Unset, on.
  static const String autoPriority = TodoStore.autoPriority;
}

/// The switches, read together.
@immutable
class TodoPreferences {
  const TodoPreferences({
    this.aiEnabled = false,
    this.homeAssistantSync = false,
    this.homeAssistantEntity,
    this.homeAssistantList = false,
    this.excludedChats = const {},
    this.order = TodoOrder.smart,
    this.autoPriority = true,
  });

  final bool aiEnabled;
  final bool homeAssistantSync;
  final String? homeAssistantEntity;

  /// Whether the list is kept the same with one in Home Assistant, which
  /// leaves nothing for [mirrorEntity] to do.
  final bool homeAssistantList;

  /// Chats whose messages never reach the model for the list. Their open
  /// entries stay; the assistant just neither adds nor ticks off any more.
  final Set<String> excludedChats;

  final TodoOrder order;
  final bool autoPriority;

  bool isExcluded(String chatId) => excludedChats.contains(chatId);

  /// The entity to mirror into, or null when mirroring is off or unaimed.
  String? get mirrorEntity {
    final entity = homeAssistantEntity?.trim() ?? '';
    return homeAssistantSync && !homeAssistantList && entity.isNotEmpty
        ? entity
        : null;
  }
}

final todoPreferencesProvider = Provider<TodoPreferences>((ref) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return const TodoPreferences();
  return TodoPreferences(
    // Unset, on: the assistant still needs a model to act, and is on the
    // moment there is one.
    aiEnabled: AiFeatureSwitch.todo.choiceIn(stores.settings) ?? true,
    homeAssistantSync: stores.settings.getBool(TodoSettings.homeAssistantSync),
    homeAssistantEntity: stores.settings.getString(
      TodoSettings.homeAssistantEntity,
    ),
    homeAssistantList:
        stores.settings.getString(HomeAssistantTodoKeys.list) != null,
    excludedChats: readTodoExcludedChats(stores.settings),
    order: TodoOrder.from(stores.settings.getString(TodoSettings.order)),
    autoPriority:
        stores.settings.getString(TodoSettings.autoPriority) != 'false',
  );
});

/// The to-dos added on this device since it started. The other devices leave
/// putting these on a shared list to this one.
final todosMadeHereProvider = Provider<Set<String>>((ref) => {});

/// The excluded chats as stored; empty when none.
Set<String> readTodoExcludedChats(SettingsStore settings) =>
    TodoStore.readExcluded(settings);

/// Excludes [chatId] from the assistant, or includes it again when
/// [excluded] is false. Read and written in one go, so two toggles before a
/// rebuild do not undo each other.
void setTodoChatExcluded(
  SettingsStore settings,
  String chatId, {
  required bool excluded,
}) => TodoStore.setExcluded(settings, chatId, excluded: excluded);

/// [setTodoChatExcluded] from a widget, telling the providers that read it.
void writeTodoChatExcluded(
  WidgetRef ref,
  String chatId, {
  required bool excluded,
}) {
  setTodoChatExcluded(
    ref.read(storesProvider).settings,
    chatId,
    excluded: excluded,
  );
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Writes one of the switches and tells the providers that read them.
void writeTodoPreference(WidgetRef ref, String key, Object value) {
  final settings = ref.read(storesProvider).settings;
  switch (value) {
    case bool():
      settings.setBool(key, value: value);
    case String():
      settings.setString(key, value);
  }
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// The list itself, newest first.
///
/// One settings row per entry (see [TodoStore]), so device sync carries each
/// add, edit, tick and removal to the other devices on its own. Every change
/// is written before it is published, and mirrored into Home Assistant
/// afterwards — fire and forget, because a wall tablet being offline is no
/// reason to refuse a tick on the phone. What sync brings in from another
/// device is not mirrored again: that device already did.
class TodoList extends Notifier<List<TodoItem>> {
  final Random _random = Random();

  @override
  List<TodoItem> build() {
    // Re-read when device sync writes rows from another device.
    ref.watch(settingsRevisionProvider);
    try {
      final settings = ref.read(storesProvider).settings;
      TodoStore.migrate(settings);
      return List.unmodifiable(TodoStore.read(settings));
    } on Object {
      // Stores not bootstrapped — a widget test or a launch still starting.
      return const [];
    }
  }

  /// Writes [changed] and removes [removed], then publishes the list.
  ///
  /// A removed entry the assistant wrote leaves a marker behind (see
  /// [TodoStore.markRemoved]), so the assistant does not write it back.
  void _write({
    Iterable<TodoItem> changed = const [],
    Iterable<String> removed = const [],
  }) {
    final byId = {for (final i in state) i.id: i};
    for (final item in changed) {
      byId[item.id] = item;
    }
    final fromAi = {
      for (final id in removed)
        if (byId.remove(id)?.fromAi ?? false) id,
    };
    final before = {for (final i in state) i.id: i};
    var stored = false;
    try {
      final settings = ref.read(storesProvider).settings;
      for (final item in changed) {
        TodoStore.put(settings, item);
        // The statistics count a tick, forget an untick, and follow a
        // finished entry's difficulty when it is changed afterwards.
        if (item.done || (before[item.id]?.done ?? false)) {
          TodoStore.logCompletion(settings, item);
        }
      }
      for (final id in removed) {
        if (fromAi.contains(id)) {
          TodoStore.markRemoved(settings, id);
        } else {
          TodoStore.remove(settings, id);
        }
      }
      stored = true;
    } on Object {
      // In memory only.
    }
    state = List.unmodifiable(
      byId.values.toList()..sort(TodoStore.newestFirst),
    );
    // Tells device sync, which shares it a few seconds later. Not without a
    // store: the rebuild that follows would read an empty list.
    if (stored) ref.read(settingsRevisionProvider.notifier).bump();
  }

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_random.nextInt(1 << 30).toRadixString(36)}';

  /// Adds an entry at the top. Returns it, or null for an empty title.
  TodoItem? add(
    String title, {
    DateTime? due,
    String? chatId,
    String? chatTitle,
    bool fromAi = false,
    int? difficulty,
    List<TodoSource> sources = const [],
    TodoSignals signals = const TodoSignals(),
  }) {
    final trimmed = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (trimmed.isEmpty) return null;
    final item = TodoItem(
      // An entry the assistant found in a chat gets the id every other
      // device's assistant would give it, so both adds land on one row.
      id: fromAi && chatId != null
          ? TodoStore.stableId(chatId, trimmed)
          : _newId(),
      title: trimmed,
      createdAt: DateTime.now(),
      due: due,
      chatId: chatId,
      chatTitle: chatTitle,
      fromAi: fromAi,
      difficulty: todoDifficultyFrom(difficulty),
      sources: mergeTodoSources(const [], sources),
      marks: TodoMarks(signals: signals),
    );
    ref.read(todosMadeHereProvider).add(item.id);
    _write(changed: [item]);
    _mirror((ha, entity) => ha.addTodoItem(entity, item.title, due: item.due));
    if (item.difficulty == null) _rate(item);
    return item;
  }

  /// Asks the AI how much work [item] is, when points and the rating are
  /// both on, and sets it unless the user set one first.
  void _rate(TodoItem item) {
    final TodoDifficultyEstimator? estimate;
    try {
      if (!ref.read(todoGamificationProvider).enabled) return;
      if (!ref.read(aiFeatureOnProvider(AiFeatureSwitch.todoDifficulty))) {
        return;
      }
      estimate = ref.read(todoDifficultyEstimatorProvider);
    } on Object {
      return;
    }
    if (estimate == null) return;
    unawaited(
      estimate(item.title).then((difficulty) {
        if (difficulty == null || !ref.mounted) return;
        final current = state.where((i) => i.id == item.id).firstOrNull;
        if (current == null || current.difficulty != null) return;
        _write(changed: [current.copyWith(difficulty: difficulty)]);
      }),
    );
  }

  void setDone(String id, {required bool done}) {
    final item = state.where((i) => i.id == id).firstOrNull;
    if (item == null || item.done == done) return;
    _write(changed: [item.copyWith(done: done)]);
    _mirror((ha, entity) => ha.setTodoItemDone(entity, item.title, done: done));
  }

  void edit(
    String id, {
    required String title,
    DateTime? due,
    int? difficulty,
  }) {
    final trimmed = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    final item = state.where((i) => i.id == id).firstOrNull;
    if (trimmed.isEmpty || item == null) return;
    _write(
      changed: [
        item.copyWith(
          title: trimmed,
          due: due,
          clearDue: due == null,
          difficulty: todoDifficultyFrom(difficulty),
          // A place among to-dos of another day is not where it belongs now.
          marks: due == item.due ? null : item.marks.withPin(null),
        ),
      ],
    );
  }

  /// Sets how much work [id] is, by hand.
  void setDifficulty(String id, int difficulty) {
    final value = todoDifficultyFrom(difficulty);
    final item = state.where((i) => i.id == id).firstOrNull;
    if (value == null || item == null || item.difficulty == value) return;
    _write(changed: [item.copyWith(difficulty: value)]);
  }

  void _mark(String id, TodoMarks Function(TodoMarks marks) change) {
    final item = state.where((i) => i.id == id).firstOrNull;
    if (item == null) return;
    _write(changed: [item.copyWith(marks: change(item.marks))]);
  }

  /// Sets the priority of [id] by hand; null hands it back to the automatic,
  /// its place in the smart order with it.
  ///
  /// Either way it leaves the place it was dragged to: the last thing the
  /// user did is what counts.
  void setPriority(String id, TodoImportance? level) => _mark(
    id,
    (marks) =>
        (marks.level == level
                ? marks
                : marks.withLevel(level, at: DateTime.now()))
            .withPin(null),
  );

  /// Puts [id] at [pin] in the smart order, and nothing else anywhere.
  void pin(String id, TodoPin pin) => _mark(id, (marks) => marks.withPin(pin));

  /// Lets [id] fall where the smart order has it.
  void unpin(String id) => _mark(id, (marks) => marks.withPin(null));

  /// Puts [id] at [place] in "My order".
  void place(String id, String place) =>
      _mark(id, (marks) => marks.withPlace(place));

  /// Looks whether [message] asks for something already on the list, and
  /// notes when it did.
  void noticeAgain(Chat chat, WeftMessage message) {
    final again = todoAskedAgain(
      message,
      openFor(chat.id),
      chatTitle: chat.title,
    );
    if (again == null) return;
    final signals = again.marks.signals.merge(readTodoSignals([message]));
    if (signals == again.marks.signals) return;
    _mark(again.id, (marks) => marks.withSignals(signals));
  }

  void remove(String id) => _write(removed: [id]);

  /// What changed in Apple Reminders or Home Assistant, applied. An entry new from there is not
  /// rated by the AI: only its title is known, and it was typed elsewhere.
  void applyFromList({
    List<TodoItem> changed = const [],
    List<String> removed = const [],
  }) {
    final before = {for (final i in state) i.id: i.done};
    _write(changed: changed, removed: removed);
    for (final item in changed) {
      if ((before[item.id] ?? item.done) == item.done) continue;
      _mirror(
        (ha, entity) => ha.setTodoItemDone(entity, item.title, done: item.done),
      );
    }
  }

  /// Drops every finished entry; returns how many went.
  int clearDone() {
    final done = [
      for (final i in state)
        if (i.done) i.id,
    ];
    if (done.isNotEmpty) _write(removed: done);
    return done.length;
  }

  /// The open entries the assistant wrote for [chatId], oldest first — the
  /// numbered list the model is shown.
  List<TodoItem> openFor(String chatId) => [
    for (final i in state.reversed)
      if (!i.done && i.chatId == chatId) i,
  ];

  /// How many of a chat's finished entries the model is shown.
  static const int finishedShown = 10;

  /// The entries from [chatId] already done, most recently finished first —
  /// what the model is told not to add again.
  List<TodoItem> finishedFor(String chatId) {
    final done = [
      for (final i in state)
        if (i.done && i.chatId == chatId) i,
    ];
    DateTime at(TodoItem i) => i.doneAt ?? i.createdAt;
    done.sort((a, b) => at(b).compareTo(at(a)));
    return done.take(finishedShown).toList();
  }

  /// Whether the assistant has written the entry [id] before: on the list,
  /// open or done, or removed from it a short while ago.
  bool _knownId(String id) {
    if (state.any((i) => i.id == id)) return true;
    try {
      return TodoStore.known(ref.read(storesProvider).settings, id);
    } on Object {
      return false;
    }
  }

  /// What the assistant proposed, applied.
  ///
  /// Only to the chat's own entries: an id that is no longer on the list, or
  /// is from another chat, is skipped. An entry the assistant wrote once and
  /// that was since ticked off or removed — by the user or by the assistant —
  /// is never written back as new, whatever the model proposes.
  void applyChanges(Chat chat, TodoChanges changes) {
    TodoItem? ownEntry(String id) =>
        state.where((i) => i.id == id && i.chatId == chat.id).firstOrNull;

    final removed = [
      for (final id in changes.remove)
        if (ownEntry(id) case final item?) item.id,
    ];
    if (removed.isNotEmpty) _write(removed: removed);

    for (final MapEntry(key: id, value: change) in changes.edit.entries) {
      final item = ownEntry(id);
      if (item == null || item.done) continue;
      final title = change.title?.replaceAll(RegExp(r'\s+'), ' ').trim();
      _write(
        changed: [
          item.copyWith(
            title: title == null || title.isEmpty ? null : title,
            due: change.due,
            sources: mergeTodoSources(item.sources, change.sources),
            marks: item.marks.withSignals(
              item.marks.signals.merge(change.signals),
            ),
          ),
        ],
      );
    }

    for (final id in changes.complete) {
      if (ownEntry(id) == null) continue;
      setDone(id, done: true);
    }
    // A title that is open anywhere on the list — typed by hand, or from
    // another chat — is not added a second time.
    final open = {
      for (final i in state)
        if (!i.done) i.title.toLowerCase(),
    };
    for (final proposal in changes.add) {
      final title = proposal.title.replaceAll(RegExp(r'\s+'), ' ').trim();
      final id = TodoStore.stableId(chat.id, title);
      // Asked for again: not a second entry, but one more message it came
      // from, so the entry opens at the latest time it was asked.
      final again = ownEntry(id);
      if (again != null) {
        if (!again.done && proposal.sources.isNotEmpty) {
          final sources = mergeTodoSources(again.sources, proposal.sources);
          final signals = again.marks.signals.merge(proposal.signals);
          if (sources.length != again.sources.length ||
              sources.last != again.latestSource ||
              signals != again.marks.signals) {
            _write(
              changed: [
                again.copyWith(
                  sources: sources,
                  marks: again.marks.withSignals(signals),
                ),
              ],
            );
          }
        }
        continue;
      }
      if (_knownId(id)) continue;
      if (!open.add(proposal.title.toLowerCase())) continue;
      add(
        proposal.title,
        due: proposal.due,
        chatId: chat.id,
        chatTitle: chat.title,
        fromAi: true,
        difficulty: proposal.difficulty,
        sources: proposal.sources,
        signals: proposal.signals,
      );
    }
  }

  void _mirror(
    Future<void> Function(HomeAssistantClient ha, String entity) call,
  ) {
    final entity = ref.read(todoPreferencesProvider).mirrorEntity;
    if (entity == null) return;
    final HomeAssistantClient? ha;
    try {
      ha = ref.read(homeAssistantProvider);
    } on Object {
      return;
    }
    if (ha == null) return;
    unawaited(
      call(ha, entity).catchError(
        (Object error) =>
            debugPrint('weft: to-do mirror failed: ${error.runtimeType}'),
      ),
    );
  }
}

final todoListProvider = NotifierProvider<TodoList, List<TodoItem>>(
  TodoList.new,
);

/// Rates a to-do's title 1 to 5, or null when it cannot.
typedef TodoDifficultyEstimator = Future<int?> Function(String title);

/// The user's model as a [TodoDifficultyEstimator], or null without one —
/// no endpoint, or AI not unlocked. Read on each add, so a test can put a
/// model that answers at once in its place.
final todoDifficultyEstimatorProvider = Provider<TodoDifficultyEstimator?>((
  ref,
) {
  final endpoint = ref.watch(autoReplyEndpointProvider);
  if (endpoint == null) return null;
  return (title) => estimateTodoDifficulty(
    baseUrl: endpoint.baseUrl,
    model: endpoint.model,
    apiKey: endpoint.apiKey,
    title: title,
    budget: endpoint.budget,
    promptTemplate: endpoint.prompts[AiPrompt.todoDifficulty],
  );
});

/// Why the assistant's last review left the list alone, or null while it
/// works — what the list shows in a quiet line instead of just staying empty.
///
/// For this run only: an AI that was down yesterday says nothing about today,
/// and the next review that gets an answer clears it.
class TodoReviewProblem extends Notifier<TodoProblem?> {
  @override
  TodoProblem? build() => null;

  // A setter would read as a field; this is an event.
  // ignore: use_setters_to_change_properties
  void report(TodoProblem? problem) => state = problem;
}

final todoReviewProblemProvider =
    NotifierProvider<TodoReviewProblem, TodoProblem?>(TodoReviewProblem.new);

/// The assistant that keeps the list, or null when this build cannot have
/// one — demo mode, or before the session is up. Whether it *acts* is
/// [TodoPreferences.aiEnabled], read per message.
final todoAgentProvider = Provider<TodoAgent?>((ref) {
  if (kNoMatrix) return null;

  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;

  final repository = ref.watch(chatRepositoryProvider);
  final matrixSession = MatrixNotificationSession.forClient(session.client);

  final agent = TodoAgent(
    incoming: matrixSession.incomingMessages,
    chatForRoom: repository.chatForRoom,
    isServiceChat: repository.serviceChatIds.contains,
    isBroadcast: isStatusBroadcastChat,
    isExcluded: (chatId) =>
        ref.read(todoPreferencesProvider).isExcluded(chatId),
    enabled: () => ref.read(todoPreferencesProvider).aiEnabled,
    endpoint: () => ref.read(autoReplyEndpointProvider),
    openItemsFor: (chatId) =>
        ref.read(todoListProvider.notifier).openFor(chatId),
    finishedItemsFor: (chatId) =>
        ref.read(todoListProvider.notifier).finishedFor(chatId),
    apply: (chat, changes) =>
        ref.read(todoListProvider.notifier).applyChanges(chat, changes),
    memory: (chat, recent) => ref.read(aiMemoryForPromptProvider)(chat, recent),
    onReviewed: (problem) =>
        ref.read(todoReviewProblemProvider.notifier).report(problem),
    voices: () => ref.read(transcriptionServiceProvider),
    onMessage: (chat, message) {
      if (!ref.read(todoPreferencesProvider).autoPriority) return;
      ref.read(todoListProvider.notifier).noticeAgain(chat, message);
    },
  );

  ref.onDispose(() => unawaited(agent.dispose()));
  return agent;
});
