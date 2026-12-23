import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../todo_item.dart';
import '../todo_store.dart';
import 'apple_reminders.dart';
import 'reminder_plan.dart';

/// Where the connection to Apple Reminders is kept.
///
/// Under `reminders.`, which device sync does not carry: the permission, the
/// list's id and what was last seen in it belong to one device. All of them
/// are left out of backups too (`kSettingsExcludedFromBackup`).
abstract final class ReminderKeys {
  static const String enabled = 'reminders.enabled';

  /// `{id, title, account}` of the chosen list.
  static const String list = 'reminders.list';

  /// To-do id → [ReminderLink.toJson].
  static const String links = 'reminders.links';

  /// The [cleared] mark this device has already followed.
  static const String clearedSeen = 'reminders.cleared_seen';

  /// Set, with the time, when the user removed Sennit's reminders from the
  /// list. Under `todo.`, so it reaches the user's other devices: iCloud
  /// takes the reminders away there too, and without the mark that would read
  /// as every to-do having been deleted in Reminders.
  static const String cleared = 'todo.reminders_cleared';
}

/// Why the list is not being kept up to date.
enum ReminderProblem {
  /// Refused, or withdrawn in the system settings.
  noAccess,

  /// The chosen list no longer exists. The to-dos are kept.
  listGone,

  /// Every reminder disappeared at once. The to-dos are kept.
  emptied,

  /// Reminders refused the changes.
  failed,
}

/// Keeps Sennit's to-dos and one list in Apple Reminders the same.
///
/// The comparing is [planReminders]; this decides when to compare, waits
/// before believing that something is gone, and writes the answer to both
/// sides. Runs only while the app does: EventKit has no way to wake it.
class ReminderSync {
  ReminderSync({
    required this.api,
    required SettingsStore settings,
    required this.applyTodos,
    required this.onChanged,
    DateTime Function()? now,
    this.settle = const Duration(seconds: 1),
    this.missingFor = const Duration(seconds: 30),
    this.unknownFor = const Duration(minutes: 2),
    this.retryAfter = const Duration(minutes: 1),
  }) : _settings = settings,
       _now = now ?? DateTime.now;

  /// What Sennit's own list is called.
  static const String ownListTitle = 'Sennit';

  final AppleReminders api;
  final SettingsStore _settings;

  /// Writes what changed in Reminders to the to-do list.
  final void Function({List<TodoItem> changed, List<String> removed})
  applyTodos;

  /// The switch, the list or the problem changed.
  final VoidCallback onChanged;

  final DateTime Function() _now;

  /// How long a burst of changes is left to finish.
  final Duration settle;

  /// How long a reminder has to stay gone before its to-do goes too: a list
  /// still arriving from iCloud, or a removal another device has already
  /// explained, is not the user deleting to-dos.
  final Duration missingFor;

  /// How long a reminder of a to-do this device does not have waits for
  /// device sync to bring the to-do itself, which knows its chat.
  final Duration unknownFor;
  final Duration retryAfter;

  final Map<String, DateTime> _missingSince = {};
  final Map<String, DateTime> _unknownSince = {};
  StreamSubscription<void>? _changes;
  Timer? _timer;
  Future<void> _tail = Future.value();
  bool _disposed = false;

  ReminderProblem? get problem => _problem;
  ReminderProblem? _problem;

  bool get enabled => _settings.getBool(ReminderKeys.enabled);

  RemindersList? get list {
    final json = _settings.getJson(ReminderKeys.list);
    final id = json?['id'];
    final title = json?['title'];
    if (id is! String || title is! String) return null;
    return RemindersList(
      id: id,
      title: title,
      account: json?['account'] as String?,
    );
  }

  void start() {
    if (!api.supported || _changes != null) return;
    _changes = api.changes.listen((_) => soon());
    soon();
  }

  /// A round shortly, folding a burst of changes into one.
  void soon([Duration? after]) {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(after ?? settle, () => unawaited(run()));
  }

  /// The app is in front again. What looked gone before it slept is looked at
  /// afresh, so device sync gets its turn first.
  void resumed() {
    _missingSince.clear();
    _unknownSince.clear();
    soon();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_changes?.cancel());
  }

  /// Compares and evens out, after whatever is already running.
  Future<void> run() => _next(_round);

  /// Asks for access if it was never asked for, finds or makes the "Sennit"
  /// list, and starts. False, with [problem] saying why, when it cannot.
  Future<bool> enable() => _next(() async {
    var access = await api.access();
    if (access == RemindersAccess.notAsked) access = await api.requestAccess();
    if (access != RemindersAccess.full) {
      _report(ReminderProblem.noAccess);
      return false;
    }
    final kept = list;
    final lists = await api.lists();
    if (kept == null || !lists.any((l) => l.id == kept.id)) {
      final own =
          lists.where((l) => l.title == ownListTitle).firstOrNull ??
          await api.createList(ownListTitle);
      _keepList(own);
    }
    _connect();
    await _round();
    return true;
  }, orElse: false);

  /// Switches off. [removeReminders] also takes Sennit's to-dos out of the
  /// list, and tells the user's other devices why they went.
  Future<void> disable({required bool removeReminders}) => _next(() async {
    try {
      if (removeReminders) await _clearList();
    } finally {
      _disconnect();
    }
  });

  /// Moves to the list [to], or to a new "Sennit" list when null.
  /// [removeReminders] is about the list left behind.
  Future<void> useList(RemindersList? to, {required bool removeReminders}) =>
      _next(() async {
        if (removeReminders) await _clearList();
        _keepList(to ?? await api.createList(ownListTitle));
        _connect();
        await _round();
      });

  /// After [ReminderProblem.emptied]: puts the open to-dos back on the list.
  Future<void> addAgain() => _next(() async {
    _connect();
    await _round();
  });

  void _keepList(RemindersList list) => _settings.setJson(ReminderKeys.list, {
    'id': list.id,
    'title': list.title,
    'account': ?list.account,
  });

  /// Starts with nothing known about the list. What it already holds is
  /// matched by the links in it, so a list that was kept is not doubled.
  void _connect() {
    _settings.setBool(ReminderKeys.enabled, value: true);
    _settings.remove(ReminderKeys.links);
    _followCleared();
    _missingSince.clear();
    _unknownSince.clear();
    _report(null, always: true);
  }

  void _disconnect() {
    _settings.setBool(ReminderKeys.enabled, value: false);
    _settings.remove(ReminderKeys.links);
    _followCleared();
    _timer?.cancel();
    _report(null, always: true);
  }

  void _followCleared() {
    final mark = _settings.getString(ReminderKeys.cleared);
    if (mark == null) {
      _settings.remove(ReminderKeys.clearedSeen);
    } else {
      _settings.setString(ReminderKeys.clearedSeen, mark);
    }
  }

  /// Takes the reminders that are also to-dos in Sennit out of the list, and
  /// the list itself when it is Sennit's own and nothing else is in it.
  Future<void> _clearList() async {
    final from = list;
    if (from == null) return;
    final reminders = await api.reminders(from.id);
    if (reminders == null) return;
    final links = _readLinks();
    final known = {
      ...links.keys,
      for (final todo in TodoStore.read(_settings)) todo.id,
    };
    final linkedIds = {for (final link in links.values) ?link.externalId};
    // The mark first: it has to reach the other devices before iCloud does.
    _settings.setString(ReminderKeys.cleared, _now().toUtc().toIso8601String());
    _followCleared();
    await api.write(from.id, [
      for (final reminder in reminders)
        if (known.contains(reminder.todoId) ||
            linkedIds.contains(reminder.externalId))
          DeleteReminder(reminder.id),
    ]);
    if (from.title == ownListTitle) {
      await api.deleteListIfEmpty(from.id);
      _settings.remove(ReminderKeys.list);
    }
  }

  Future<void> _round() async {
    if (_disposed) return;
    if (!enabled) {
      // Access given in the system settings after a refusal.
      if (_problem == ReminderProblem.noAccess &&
          await api.access() == RemindersAccess.full) {
        _report(null);
      }
      return;
    }
    if (_clearedElsewhere) return _disconnect();
    if (await api.access() != RemindersAccess.full) {
      return _report(ReminderProblem.noAccess);
    }
    final reminders = await _readList();
    if (reminders == null) return _report(ReminderProblem.listGone);
    // Read after the wait for Reminders, so nothing written meanwhile is lost.
    if (_disposed || !enabled) return;
    if (_clearedElsewhere) return _disconnect();

    final todos = TodoStore.read(_settings);
    final readable = {for (final todo in todos) todo.id};
    final removed = <String>{};
    final unreadable = <String>{};
    for (final MapEntry(:key, :value) in _settings.all().entries) {
      if (!key.startsWith(TodoStore.itemPrefix)) continue;
      final id = key.substring(TodoStore.itemPrefix.length);
      if (readable.contains(id)) continue;
      (TodoStore.removedAt(value) == null ? unreadable : removed).add(id);
    }
    final now = _now();
    final plan = planReminders(
      todos: todos,
      reminders: reminders,
      links: _readLinks(),
      confirmedMissing: _longEnough(_missingSince, missingFor, now),
      confirmedUnknown: _longEnough(_unknownSince, unknownFor, now),
      removed: removed,
      unreadable: unreadable,
    );
    if (plan.emptied) return _report(ReminderProblem.emptied);

    _track(_missingSince, plan.missing, now);
    _track(_unknownSince, plan.unknown, now);

    // Sennit's side first. If Reminders then refuses its part, the links stay
    // as they were and the next round finds the same differences again.
    if (plan.putTodos.isNotEmpty || plan.removeTodos.isNotEmpty) {
      applyTodos(changed: plan.putTodos, removed: plan.removeTodos);
    }
    if (plan.writes.isNotEmpty) await api.write(list!.id, plan.writes);
    if (_disposed) return;
    _writeLinks(plan.links);
    _report(null);

    if (plan.missing.isNotEmpty) {
      soon(missingFor);
    } else if (plan.unknown.isNotEmpty) {
      soon(unknownFor);
    }
  }

  /// The reminders were removed on another device: this one stops as well,
  /// rather than writing them all back or taking them for deleted to-dos.
  bool get _clearedElsewhere {
    final mark = _settings.getString(ReminderKeys.cleared);
    return mark != null &&
        mark != _settings.getString(ReminderKeys.clearedSeen);
  }

  /// The chosen list's reminders. A list that lost its id — iCloud was set up
  /// again — is found by its name when only one has it.
  Future<List<AppleReminder>?> _readList() async {
    final chosen = list;
    if (chosen == null) return null;
    final found = await api.reminders(chosen.id);
    if (found != null) return found;
    final same = [
      for (final other in await api.lists())
        if (other.title == chosen.title && other.account == chosen.account)
          other,
    ];
    if (same.length != 1) return null;
    _keepList(same.single);
    return api.reminders(same.single.id);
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

  Map<String, ReminderLink> _readLinks() {
    final json = _settings.getJson(ReminderKeys.links) ?? const {};
    return {
      for (final MapEntry(key: id, :value) in json.entries)
        id: ?ReminderLink.fromJson(value),
    };
  }

  void _writeLinks(Map<String, ReminderLink> links) {
    final json = {
      for (final MapEntry(key: id, value: link) in links.entries)
        id: link.toJson(),
    };
    if (jsonEncode(json) == _settings.getString(ReminderKeys.links)) return;
    _settings.setJson(ReminderKeys.links, json);
  }

  void _report(ReminderProblem? problem, {bool always = false}) {
    if (_problem == problem && !always) return;
    _problem = problem;
    if (!_disposed) onChanged();
  }

  /// Runs [action] after what is already running. A failure becomes
  /// [ReminderProblem.failed] and another try later; it is logged by kind
  /// only, because an EventKit error can quote a title.
  Future<T> _next<T>(Future<T> Function() action, {T? orElse}) {
    final result = _tail.then((_) async {
      try {
        return await action();
      } on Object catch (error) {
        debugPrint('weft: Apple Reminders failed: ${error.runtimeType}');
        _report(ReminderProblem.failed);
        if (enabled) soon(retryAfter);
        return orElse as T;
      }
    });
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }
}
