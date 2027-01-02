import 'dart:async';

import 'package:weft/services/todo/reminders/apple_reminders.dart';
import 'package:weft/services/todo/sync/todo_plan.dart';
import 'package:weft/services/todo/todo_marks.dart';

/// One iCloud account's reminders, as every device signed in to it sees them.
class FakeICloud {
  FakeICloud({Map<String, String>? lists})
    : lists = {...?lists, 'private': 'Private'};

  /// List id → title. "Private" is the user's own and must stay untouched.
  final Map<String, String> lists;

  /// List id → its reminders.
  final Map<String, List<ListEntry>> stored = {};
  final StreamController<void> changes = StreamController.broadcast();
  DateTime Function() now = DateTime.now;
  int _next = 1;

  /// Every list anybody read or wrote.
  final Set<String> touched = {};

  List<ListEntry> of(String title) => stored[idOf(title)] ?? const [];

  String? idOf(String title) =>
      lists.entries.where((e) => e.value == title).firstOrNull?.key;

  ListEntry add(
    String list,
    String title, {
    DateTime? due,
    String? todoId,
    bool repeating = false,
    bool linkable = true,
    bool done = false,
    TodoImportance? level,
  }) {
    final id = 'rem-${_next++}';
    final reminder = ListEntry(
      id: id,
      externalId: 'ext-$id',
      title: title,
      createdAt: now(),
      modifiedAt: now(),
      due: due,
      done: done,
      todoId: todoId,
      linkable: linkable,
      repeating: repeating,
      level: level,
    );
    (stored[list] ??= []).add(reminder);
    changes.add(null);
    return reminder;
  }

  /// Changes a reminder the way the Reminders app does.
  void edit(
    String id, {
    String? title,
    DateTime? due,
    bool setDue = false,
    bool? done,
    DateTime? doneAt,
    String? todoId,
    TodoImportance? level,
    bool setLevel = false,
  }) {
    for (final list in stored.values) {
      final at = list.indexWhere((r) => r.id == id);
      if (at < 0) continue;
      final old = list[at];
      final nowDone = done ?? old.done;
      list[at] = ListEntry(
        id: old.id,
        externalId: old.externalId,
        title: title ?? old.title,
        createdAt: old.createdAt,
        modifiedAt: now(),
        due: setDue ? due : old.due,
        done: nowDone,
        doneAt: nowDone ? (doneAt ?? old.doneAt ?? now()) : null,
        todoId: todoId ?? old.todoId,
        linkable: old.linkable,
        repeating: old.repeating,
        level: setLevel ? level : old.level,
      );
    }
    changes.add(null);
  }

  void remove(String id) {
    for (final list in stored.values) {
      list.removeWhere((r) => r.id == id);
    }
    changes.add(null);
  }
}

/// [AppleReminders] on one device of a [FakeICloud].
class FakeAppleReminders implements AppleReminders {
  FakeAppleReminders({
    FakeICloud? cloud,
    this.accessNow = RemindersAccess.notAsked,
    this.answer = RemindersAccess.full,
    this.supported = true,
  }) : cloud = cloud ?? FakeICloud();

  final FakeICloud cloud;
  RemindersAccess accessNow;

  /// What the user answers when asked.
  RemindersAccess answer;
  int requests = 0;
  int settingsOpened = 0;

  /// Refuses every write, as a list on a server that is not reachable.
  bool refuse = false;
  final List<EntryWrite> writes = [];

  @override
  final bool supported;

  @override
  Stream<void> get changes => cloud.changes.stream;

  @override
  Future<RemindersAccess> access() async => accessNow;

  @override
  Future<RemindersAccess> requestAccess() async {
    requests++;
    return accessNow = answer;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  void _needAccess() {
    if (accessNow != RemindersAccess.full) throw StateError('no access');
  }

  @override
  Future<List<RemindersList>> lists() async {
    _needAccess();
    return [
      for (final MapEntry(key: id, value: title) in cloud.lists.entries)
        RemindersList(id: id, title: title, account: 'iCloud'),
    ];
  }

  @override
  Future<RemindersList> createList(String title) async {
    _needAccess();
    final id = 'list-${cloud.lists.length}-$title';
    cloud.lists[id] = title;
    return RemindersList(id: id, title: title, account: 'iCloud');
  }

  @override
  Future<List<ListEntry>?> reminders(String listId) async {
    _needAccess();
    if (!cloud.lists.containsKey(listId)) return null;
    cloud.touched.add(listId);
    return [...?cloud.stored[listId]];
  }

  @override
  Future<void> write(String listId, List<EntryWrite> writes) async {
    _needAccess();
    if (refuse) throw StateError('refused');
    cloud.touched.add(listId);
    this.writes.addAll(writes);
    final inList = {for (final r in cloud.stored[listId] ?? const []) r.id};
    for (final write in writes) {
      switch (write) {
        case CreateEntry():
          cloud.add(
            listId,
            write.title,
            due: write.due,
            todoId: write.todoId,
            level: write.level,
          );
        case UpdateEntry():
          if (!inList.contains(write.id)) continue;
          cloud.edit(
            write.id,
            title: write.title,
            due: write.due,
            setDue: write.setDue,
            done: write.done,
            doneAt: write.doneAt,
            todoId: write.linkTo,
            level: write.level,
            setLevel: write.setLevel,
          );
        case DeleteEntry():
          if (inList.contains(write.id)) cloud.remove(write.id);
      }
    }
  }

  @override
  Future<void> deleteListIfEmpty(String listId) async {
    if (cloud.stored[listId]?.isEmpty ?? true) cloud.lists.remove(listId);
  }
}
