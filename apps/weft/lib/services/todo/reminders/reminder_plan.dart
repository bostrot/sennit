import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../todo_item.dart';
import 'apple_reminders.dart';

/// What a to-do and its reminder both said when they were last the same.
///
/// The third side of the comparison: whichever of the two differs from it is
/// the one that changed, and a side that is gone was deleted rather than
/// never there.
@immutable
class ReminderLink {
  const ReminderLink({
    required this.title,
    this.externalId,
    this.due,
    this.done = false,
  });

  final String title;
  final DateTime? due;
  final bool done;

  /// The reminder's [AppleReminder.externalId], once one was read. Finds a
  /// reminder again whose link was removed.
  final String? externalId;

  Map<String, Object?> toJson() => {
    'title': title,
    if (due != null) 'due': formatTodoDate(due!),
    if (done) 'done': true,
    'ext': ?externalId,
  };

  static ReminderLink? fromJson(Object? json) {
    if (json is! Map || json['title'] is! String) return null;
    return ReminderLink(
      title: json['title'] as String,
      due: json['due'] is String ? parseTodoDate(json['due'] as String) : null,
      done: json['done'] == true,
      externalId: json['ext'] is String ? json['ext'] as String : null,
    );
  }
}

/// What one round has to do.
@immutable
class ReminderPlan {
  const ReminderPlan({
    this.putTodos = const [],
    this.removeTodos = const [],
    this.writes = const [],
    this.links = const {},
    this.missing = const {},
    this.unknown = const {},
    this.emptied = false,
  });

  final List<TodoItem> putTodos;
  final List<String> removeTodos;
  final List<ReminderWrite> writes;

  /// The links to keep once [writes] went through.
  final Map<String, ReminderLink> links;

  /// To-dos whose reminder is gone, not acted on until confirmed.
  final Set<String> missing;

  /// Reminders linked to a to-do this device does not have, not acted on
  /// until confirmed.
  final Set<String> unknown;

  /// Every reminder is gone at once. Nothing is done about it: that is a list
  /// being emptied or an account being reset, not someone ticking through
  /// their to-dos.
  final bool emptied;
}

/// The to-do id a reminder typed by hand gets. From the id iCloud gives it on
/// every device, so two devices that both find it make one to-do.
String importedTodoId(String externalId) =>
    'r${sha256.convert(utf8.encode(externalId)).toString().substring(0, 20)}';

/// From how many linked reminders on "all gone" reads as [ReminderPlan.emptied].
const int kEmptiedAtLeast = 3;

/// Compares the list with Sennit's to-dos and [links], and says what to do.
///
/// Pure, so every order in which two devices, iCloud and device sync can
/// deliver a change is a test. [confirmedMissing] and [confirmedUnknown] are
/// the ids an earlier round reported and that stayed so for long enough;
/// [removed] are to-dos known to have been deleted; [unreadable] rows are from
/// a newer build and left alone on both sides.
ReminderPlan planReminders({
  required List<TodoItem> todos,
  required List<AppleReminder> reminders,
  required Map<String, ReminderLink> links,
  Set<String> confirmedMissing = const {},
  Set<String> confirmedUnknown = const {},
  Set<String> removed = const {},
  Set<String> unreadable = const {},
}) {
  final putTodos = <TodoItem>[];
  final removeTodos = <String>[];
  final writes = <ReminderWrite>[];
  final nextLinks = <String, ReminderLink>{};
  final missing = <String>{};
  final unknown = <String>{};

  final todoById = {for (final todo in todos) todo.id: todo};
  final idByExternal = {
    for (final MapEntry(key: id, value: link) in links.entries)
      ?link.externalId: id,
  };

  final groups = <String, List<AppleReminder>>{};
  final repeating = <String>{};
  for (final reminder in reminders) {
    final linked = reminder.todoId ?? idByExternal[reminder.externalId];
    if (reminder.repeating) {
      if (linked != null) repeating.add(linked);
      continue;
    }
    (groups[linked ?? importedTodoId(reminder.externalId)] ??= []).add(
      reminder,
    );
  }

  // Two reminders for one to-do: two devices wrote it before iCloud had
  // brought them together. All devices keep the same one.
  final kept = <String, ({AppleReminder reminder, AppleReminder content})>{};
  final relink = <String>{};
  for (final MapEntry(key: id, value: group) in groups.entries.toList()) {
    if (repeating.contains(id) || unreadable.contains(id)) continue;
    group.sort((a, b) {
      final byCreated = a.createdAt.compareTo(b.createdAt);
      return byCreated != 0 ? byCreated : a.externalId.compareTo(b.externalId);
    });
    final keep = group.first;
    var content = keep;
    final titles = {
      _title(keep.title),
      if (links[id] case final link?) _title(link.title),
      if (todoById[id] case final todo?) _title(todo.title),
    };
    for (final other in group.skip(1)) {
      if (titles.contains(_title(other.title))) {
        writes.add(DeleteReminder(other.id));
        if (other.modifiedAt.isAfter(content.modifiedAt)) content = other;
      } else {
        // Copied in Reminders and renamed there: a reminder of its own.
        final own = importedTodoId(other.externalId);
        kept[own] = (reminder: other, content: other);
        relink.add(own);
      }
    }
    kept[id] = (reminder: keep, content: content);
  }

  for (final id in {...todoById.keys, ...kept.keys, ...links.keys}) {
    final todo = todoById[id];
    final link = links[id];
    if (unreadable.contains(id) || repeating.contains(id)) {
      if (link != null) nextLinks[id] = link;
      continue;
    }
    final found = kept[id];

    if (found == null) {
      if (todo == null) continue;
      if (link == null) {
        // What was done before the switch went on stays out of the list.
        if (todo.done) continue;
      } else if (!confirmedMissing.contains(id)) {
        missing.add(id);
        nextLinks[id] = link;
        continue;
      } else if (todo.done || _sameAsLink(todo, link)) {
        removeTodos.add(id);
        continue;
      }
      writes.add(CreateReminder(todoId: id, title: todo.title, due: todo.due));
      nextLinks[id] = _linkOf(todo);
      continue;
    }

    final reminder = found.reminder;
    final content = found.content;
    final reminderTitle = _title(content.title);

    if (todo == null) {
      if (link != null || removed.contains(id)) {
        writes.add(DeleteReminder(reminder.id));
        continue;
      }
      if (reminder.done || reminderTitle.isEmpty) continue;
      // One another device made a to-do of is the same here right away; any
      // other link names a to-do with a chat, which device sync brings.
      if (reminder.todoId == id &&
          id != importedTodoId(reminder.externalId) &&
          !confirmedUnknown.contains(id)) {
        unknown.add(id);
        continue;
      }
      final item = TodoItem(
        id: id,
        title: reminderTitle,
        createdAt: reminder.createdAt,
        due: content.due,
        changedAt: content.modifiedAt,
      );
      putTodos.add(item);
      nextLinks[id] = _linkOf(item, externalId: reminder.externalId);
      if (reminder.todoId != id && (reminder.linkable || relink.contains(id))) {
        writes.add(UpdateReminder(id: reminder.id, linkTo: id));
      }
      continue;
    }

    // Both there: each field from the side that changed it, and from the
    // later of the two where both did.
    final reminderWins = content.modifiedAt.isAfter(todo.touchedAt);
    T pick<T>(T ours, T theirs, T Function(ReminderLink link) before) {
      if (ours == theirs) return ours;
      if (link != null) {
        if (ours == before(link)) return theirs;
        if (theirs == before(link)) return ours;
      }
      return reminderWins ? theirs : ours;
    }

    final title = reminderTitle.isEmpty
        ? todo.title
        : pick(_title(todo.title), reminderTitle, (l) => _title(l.title));
    final due = pick(_day(todo.due), _day(content.due), (l) => _day(l.due));
    final done = pick(todo.done, content.done, (l) => l.done);

    var next = todo;
    if (title != _title(todo.title) ||
        due != _day(todo.due) ||
        done != todo.done) {
      next = todo.copyWith(
        title: title,
        due: due,
        clearDue: due == null,
        done: done,
        doneAt: content.doneAt ?? content.modifiedAt,
        changedAt: content.modifiedAt,
      );
      putTodos.add(next);
    }
    final setTitle = title != _title(reminder.title);
    final setDue = due != _day(reminder.due);
    final setDone = done != reminder.done;
    final setLink = reminder.todoId != id && reminder.linkable;
    if (setTitle || setDue || setDone || setLink) {
      writes.add(
        UpdateReminder(
          id: reminder.id,
          title: setTitle ? title : null,
          due: setDue ? due : null,
          setDue: setDue,
          done: setDone ? done : null,
          doneAt: setDone && done ? next.doneAt : null,
          linkTo: setLink ? id : null,
        ),
      );
    }
    nextLinks[id] = _linkOf(next, externalId: reminder.externalId);
  }

  final gone = {...missing, ...removeTodos};
  final stillThere = links.keys.any(
    (id) => kept.containsKey(id) || repeating.contains(id),
  );
  if (removeTodos.isNotEmpty && gone.length >= kEmptiedAtLeast && !stillThere) {
    return ReminderPlan(links: links, emptied: true);
  }
  return ReminderPlan(
    putTodos: putTodos,
    removeTodos: removeTodos,
    writes: writes,
    links: nextLinks,
    missing: missing,
    unknown: unknown,
  );
}

/// Titles compared as the to-do list keeps them, on one line.
String _title(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

DateTime? _day(DateTime? time) =>
    time == null ? null : DateTime(time.year, time.month, time.day);

ReminderLink _linkOf(TodoItem todo, {String? externalId}) => ReminderLink(
  title: todo.title,
  due: _day(todo.due),
  done: todo.done,
  externalId: externalId,
);

bool _sameAsLink(TodoItem todo, ReminderLink link) =>
    _title(todo.title) == _title(link.title) &&
    _day(todo.due) == _day(link.due) &&
    todo.done == link.done;
