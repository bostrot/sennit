import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../todo_item.dart';
import '../todo_store.dart';
import 'todo_plan.dart';

/// Keeps Sennit's to-dos and one list somewhere else the same.
///
/// The comparing is [planList]; this decides when to compare and waits before
/// believing that something is gone. What the list is, and how it is read and
/// written, is the subclass's: `ReminderSync`, `HomeAssistantTodoSync`.
///
/// Several can run at once. Each compares the to-do list with its own list
/// and its own links, so a change from one reaches the other as a change made
/// in Sennit, and comes to rest there. [P] says what is wrong.
abstract class TodoListSync<P extends Enum> {
  TodoListSync({
    required this.settings,
    required this.applyTodos,
    required this.onChanged,
    DateTime Function()? now,
    this.settle = const Duration(seconds: 1),
    this.missingFor = const Duration(seconds: 30),
    this.unknownFor = const Duration(minutes: 2),
    this.retryAfter = const Duration(minutes: 1),
  }) : now = now ?? DateTime.now;

  @protected
  final SettingsStore settings;

  /// Writes what changed in the list to the to-dos.
  final void Function({List<TodoItem> changed, List<String> removed})
  applyTodos;

  /// The switch, the list or the problem changed.
  final VoidCallback onChanged;

  @protected
  final DateTime Function() now;

  /// How long a burst of changes is left to finish.
  final Duration settle;

  /// How long an entry has to stay gone before its to-do goes too: a list
  /// still arriving, or a removal another device has already explained, is
  /// not the user deleting to-dos.
  final Duration missingFor;

  /// How long an entry of a to-do this device does not have waits for device
  /// sync to bring the to-do itself, which knows its chat.
  final Duration unknownFor;
  final Duration retryAfter;

  final Map<String, DateTime> _missingSince = {};
  final Map<String, DateTime> _unknownSince = {};
  Timer? _timer;
  Future<void> _tail = Future.value();

  @protected
  bool get disposed => _disposed;
  bool _disposed = false;

  P? get problem => _problem;
  P? _problem;

  bool get enabled;

  /// Compares once and evens out. Never called while another is running.
  @protected
  Future<void> round();

  /// What to say after [error], and when to try again, or null for not on
  /// its own.
  @protected
  ({P problem, Duration? retry}) onError(Object error);

  /// A round shortly, folding a burst of changes into one.
  void soon([Duration? after]) {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(after ?? settle, () => unawaited(run()));
  }

  /// Compares and evens out, after whatever is already running.
  Future<void> run() => next(round);

  /// The app is in front again. What looked gone before it slept is looked at
  /// afresh, so device sync gets its turn first.
  void resumed() {
    lookAfresh();
    soon();
  }

  @mustCallSuper
  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }

  @protected
  void lookAfresh() {
    _missingSince.clear();
    _unknownSince.clear();
  }

  @protected
  void stopTimer() => _timer?.cancel();

  /// [planList] over the to-dos as they are now, with what has been missing
  /// or unknown for long enough. Read after the wait for the list, so nothing
  /// written meanwhile is lost.
  @protected
  ListPlan compare(
    List<ListEntry> entries,
    Map<String, EntryLink> links, {
    String Function(String externalId) importId = importedTodoId,
    bool dates = true,
    bool levels = false,
    bool holdLookalikes = false,
    bool askAtHalf = false,
    bool goneConfirmed = false,
  }) {
    final todos = TodoStore.read(settings);
    final readable = {for (final todo in todos) todo.id};
    final removed = <String>{};
    final unreadable = <String>{};
    for (final MapEntry(:key, :value) in settings.all().entries) {
      if (!key.startsWith(TodoStore.itemPrefix)) continue;
      final id = key.substring(TodoStore.itemPrefix.length);
      if (readable.contains(id)) continue;
      (TodoStore.removedAt(value) == null ? unreadable : removed).add(id);
    }
    final at = now();
    final plan = planList(
      todos: todos,
      entries: entries,
      links: links,
      confirmedMissing: goneConfirmed
          ? links.keys.toSet()
          : _longEnough(_missingSince, missingFor, at),
      confirmedUnknown: _longEnough(_unknownSince, unknownFor, at),
      removed: removed,
      unreadable: unreadable,
      importId: importId,
      dates: dates,
      levels: levels,
      holdLookalikes: holdLookalikes,
      askAtHalf: askAtHalf,
      goneConfirmed: goneConfirmed,
    );
    if (plan.emptied) return plan;
    _track(_missingSince, plan.missing, at);
    _track(_unknownSince, plan.unknown, at);
    return plan;
  }

  /// The next round for what [plan] left waiting.
  @protected
  void followUp(ListPlan plan) {
    if (plan.missing.isNotEmpty) {
      soon(missingFor);
    } else if (plan.unknown.isNotEmpty) {
      soon(unknownFor);
    }
  }

  static Set<String> _longEnough(
    Map<String, DateTime> since,
    Duration atLeast,
    DateTime now,
  ) => {
    for (final MapEntry(key: id, value: at) in since.entries)
      if (now.difference(at) >= atLeast) id,
  };

  static void _track(
    Map<String, DateTime> since,
    Set<String> current,
    DateTime now,
  ) {
    since.removeWhere((id, _) => !current.contains(id));
    for (final id in current) {
      since.putIfAbsent(id, () => now);
    }
  }

  @protected
  static Map<String, EntryLink> linksFrom(Object? json) => {
    if (json is Map)
      for (final MapEntry(key: id, :value) in json.entries)
        if (id is String) id: ?EntryLink.fromJson(value),
  };

  @protected
  static Map<String, Object?> linksToJson(Map<String, EntryLink> links) => {
    for (final MapEntry(key: id, value: link) in links.entries)
      id: link.toJson(),
  };

  /// Writes [json] under [key] unless it is there already.
  @protected
  void keep(String key, Map<String, Object?> json) {
    if (jsonEncode(json) == settings.getString(key)) return;
    settings.setJson(key, json);
  }

  @protected
  void report(P? problem, {bool always = false}) {
    if (_problem == problem && !always) return;
    _problem = problem;
    if (!_disposed) onChanged();
  }

  /// Runs [action] after what is already running. A failure becomes a
  /// [problem] and another try later; it is logged by kind only, because an
  /// error can quote a title or an address.
  @protected
  Future<T> next<T>(Future<T> Function() action, {T? orElse}) {
    final result = _tail.then((_) async {
      try {
        return await action();
      } on Object catch (error) {
        debugPrint('weft: $runtimeType failed: ${error.runtimeType}');
        final (:problem, :retry) = onError(error);
        report(problem);
        if (retry != null) soon(retry);
        return orElse as T;
      }
    });
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }
}
