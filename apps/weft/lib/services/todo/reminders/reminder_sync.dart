import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sync/todo_list_sync.dart';
import '../sync/todo_plan.dart';
import '../todo_store.dart';
import 'apple_reminders.dart';

/// Where the connection to Apple Reminders is kept.
///
/// Under `reminders.`, which device sync does not carry: the permission, the
/// list's id and what was last seen in it belong to one device. All of them
/// are left out of backups too (`kSettingsExcludedFromBackup`).
abstract final class ReminderKeys {
  static const String enabled = 'reminders.enabled';

  /// `{id, title, account}` of the chosen list.
  static const String list = 'reminders.list';

  /// To-do id → [EntryLink.toJson].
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

/// Keeps Sennit's to-dos and one list in Apple Reminders the same: see
/// [TodoListSync]. Runs only while the app does: EventKit has no way to wake
/// it.
class ReminderSync extends TodoListSync<ReminderProblem> {
  ReminderSync({
    required this.api,
    required super.settings,
    required super.applyTodos,
    required super.onChanged,
    super.now,
    super.settle,
    super.missingFor,
    super.unknownFor,
    super.retryAfter,
  });

  /// What Sennit's own list is called.
  static const String ownListTitle = 'Sennit';

  final AppleReminders api;
  StreamSubscription<void>? _changes;

  @override
  bool get enabled => settings.getBool(ReminderKeys.enabled);

  RemindersList? get list {
    final json = settings.getJson(ReminderKeys.list);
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

  @override
  void dispose() {
    super.dispose();
    unawaited(_changes?.cancel());
  }

  /// Asks for access if it was never asked for, finds or makes the "Sennit"
  /// list, and starts. False, with [problem] saying why, when it cannot.
  Future<bool> enable() => next(() async {
    var access = await api.access();
    if (access == RemindersAccess.notAsked) access = await api.requestAccess();
    if (access != RemindersAccess.full) {
      report(ReminderProblem.noAccess);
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
    await round();
    return true;
  }, orElse: false);

  /// Switches off. [removeReminders] also takes Sennit's to-dos out of the
  /// list, and tells the user's other devices why they went.
  Future<void> disable({required bool removeReminders}) => next(() async {
    try {
      if (removeReminders) await _clearList();
    } finally {
      _disconnect();
    }
  });

  /// Moves to the list [to], or to a new "Sennit" list when null.
  /// [removeReminders] is about the list left behind.
  Future<void> useList(RemindersList? to, {required bool removeReminders}) =>
      next(() async {
        if (removeReminders) await _clearList();
        _keepList(to ?? await api.createList(ownListTitle));
        _connect();
        await round();
      });

  /// After [ReminderProblem.emptied]: puts the open to-dos back on the list.
  Future<void> addAgain() => next(() async {
    _connect();
    await round();
  });

  void _keepList(RemindersList list) => settings.setJson(ReminderKeys.list, {
    'id': list.id,
    'title': list.title,
    'account': ?list.account,
  });

  /// Starts with nothing known about the list. What it already holds is
  /// matched by the links in it, so a list that was kept is not doubled.
  void _connect() {
    settings.setBool(ReminderKeys.enabled, value: true);
    settings.remove(ReminderKeys.links);
    _followCleared();
    lookAfresh();
    report(null, always: true);
  }

  void _disconnect() {
    settings.setBool(ReminderKeys.enabled, value: false);
    settings.remove(ReminderKeys.links);
    _followCleared();
    stopTimer();
    report(null, always: true);
  }

  void _followCleared() {
    final mark = settings.getString(ReminderKeys.cleared);
    if (mark == null) {
      settings.remove(ReminderKeys.clearedSeen);
    } else {
      settings.setString(ReminderKeys.clearedSeen, mark);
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
      for (final todo in TodoStore.read(settings)) todo.id,
    };
    final linkedIds = {for (final link in links.values) ?link.externalId};
    // The mark first: it has to reach the other devices before iCloud does.
    settings.setString(ReminderKeys.cleared, now().toUtc().toIso8601String());
    _followCleared();
    await api.write(from.id, [
      for (final reminder in reminders)
        if (known.contains(reminder.todoId) ||
            linkedIds.contains(reminder.externalId))
          DeleteEntry(reminder.id),
    ]);
    if (from.title == ownListTitle) {
      await api.deleteListIfEmpty(from.id);
      settings.remove(ReminderKeys.list);
    }
  }

  @override
  @protected
  Future<void> round() async {
    if (disposed) return;
    if (!enabled) {
      // Access given in the system settings after a refusal.
      if (problem == ReminderProblem.noAccess &&
          await api.access() == RemindersAccess.full) {
        report(null);
      }
      return;
    }
    if (_clearedElsewhere) return _disconnect();
    if (await api.access() != RemindersAccess.full) {
      return report(ReminderProblem.noAccess);
    }
    final reminders = await _readList();
    if (reminders == null) return report(ReminderProblem.listGone);
    if (disposed || !enabled) return;
    if (_clearedElsewhere) return _disconnect();

    final plan = compare(reminders, _readLinks(), levels: true);
    if (plan.emptied) return report(ReminderProblem.emptied);

    // Sennit's side first. If Reminders then refuses its part, the links stay
    // as they were and the next round finds the same differences again.
    if (plan.putTodos.isNotEmpty || plan.removeTodos.isNotEmpty) {
      applyTodos(changed: plan.putTodos, removed: plan.removeTodos);
    }
    if (plan.writes.isNotEmpty) await api.write(list!.id, plan.writes);
    if (disposed) return;
    keep(ReminderKeys.links, TodoListSync.linksToJson(plan.links));
    report(null);

    followUp(plan);
  }

  /// The reminders were removed on another device: this one stops as well,
  /// rather than writing them all back or taking them for deleted to-dos.
  bool get _clearedElsewhere {
    final mark = settings.getString(ReminderKeys.cleared);
    return mark != null && mark != settings.getString(ReminderKeys.clearedSeen);
  }

  /// The chosen list's reminders. A list that lost its id — iCloud was set up
  /// again — is found by its name when only one has it.
  Future<List<ListEntry>?> _readList() async {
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

  Map<String, EntryLink> _readLinks() =>
      TodoListSync.linksFrom(settings.getJson(ReminderKeys.links));

  @override
  ({ReminderProblem problem, Duration? retry}) onError(Object error) =>
      (problem: ReminderProblem.failed, retry: enabled ? retryAfter : null);
}
