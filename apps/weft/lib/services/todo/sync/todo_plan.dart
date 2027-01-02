import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../todo_item.dart';
import '../todo_marks.dart';

/// One entry of the list the to-dos are kept the same with: a reminder in
/// Apple Reminders, an item of a Home Assistant to-do list.
@immutable
class ListEntry {
  const ListEntry({
    required this.id,
    required this.externalId,
    required this.title,
    required this.createdAt,
    this.modifiedAt,
    this.due,
    this.done = false,
    this.doneAt,
    this.todoId,
    this.linkable = true,
    this.repeating = false,
    this.level,
  });

  /// Names it on this device, for writes.
  final String id;

  /// The same on every device that reads the list.
  final String externalId;

  final String title;
  final DateTime createdAt;

  /// When it last changed, as far as the list says. A list that keeps no
  /// times gives the last moment it is known to have been unchanged, or null
  /// when it was never read before: then Sennit's own change wins.
  final DateTime? modifiedAt;

  /// The day it is due, date only. A time set in the list stays there.
  final DateTime? due;
  final bool done;
  final DateTime? doneAt;

  /// The to-do it is known to belong to.
  final String? todoId;

  /// Whether the link has a place to go in the entry itself: false when it
  /// carries another app's URL, which is left alone, and for lists that keep
  /// the link elsewhere.
  final bool linkable;

  /// One that repeats. Sennit's to-dos do not, so these stay with the list.
  final bool repeating;

  /// The priority set in the list, or null for none.
  final TodoImportance? level;
}

/// One change to the list.
@immutable
sealed class EntryWrite {
  const EntryWrite();
}

class CreateEntry extends EntryWrite {
  const CreateEntry({
    required this.todoId,
    required this.title,
    this.due,
    this.level,
  });

  final String todoId;
  final String title;
  final DateTime? due;
  final TodoImportance? level;
}

/// Changes only what is set: an entry's notes, time and alarms are the user's.
class UpdateEntry extends EntryWrite {
  const UpdateEntry({
    required this.id,
    this.title,
    this.due,
    this.setDue = false,
    this.done,
    this.doneAt,
    this.linkTo,
    this.level,
    this.setLevel = false,
  });

  final String id;
  final String? title;

  /// The new day, or null to clear it; only with [setDue].
  final DateTime? due;
  final bool setDue;
  final bool? done;
  final DateTime? doneAt;

  /// The to-do to link it to.
  final String? linkTo;

  /// The new priority, or null for none; only with [setLevel].
  final TodoImportance? level;
  final bool setLevel;
}

class DeleteEntry extends EntryWrite {
  const DeleteEntry(this.id);

  final String id;
}

/// What a to-do and its entry both said when they were last the same.
///
/// The third side of the comparison: whichever of the two differs from it is
/// the one that changed, and a side that is gone was deleted rather than
/// never there.
@immutable
class EntryLink {
  const EntryLink({
    required this.title,
    this.externalId,
    this.due,
    this.done = false,
    this.dated = true,
    this.assumed = false,
    this.level,
    this.levelled = false,
  });

  final String title;
  final DateTime? due;
  final bool done;

  /// The priority set by hand, or null for none.
  final TodoImportance? level;

  /// False for a link from before priorities were compared, and for a list
  /// that has none: [level] then says nothing about it.
  final bool levelled;

  /// The entry's [ListEntry.externalId], once one was read. Finds an entry
  /// again that does not name its to-do.
  final String? externalId;

  /// False when the list had no due dates, so [due] says nothing about it.
  final bool dated;

  /// True for a pair another device linked and this one has not compared yet:
  /// they belong together, but which side changed is not known.
  final bool assumed;

  EntryLink withExternalId(String? id) => EntryLink(
    title: title,
    externalId: id,
    due: due,
    done: done,
    dated: dated,
    assumed: assumed,
    level: level,
    levelled: levelled,
  );

  Map<String, Object?> toJson() => {
    'title': title,
    if (due != null) 'due': formatTodoDate(due!),
    if (done) 'done': true,
    'ext': ?externalId,
    if (!dated) 'dated': false,
    if (levelled) 'level': level?.name ?? '',
  };

  static EntryLink? fromJson(Object? json) {
    if (json is! Map || json['title'] is! String) return null;
    return EntryLink(
      title: json['title'] as String,
      due: json['due'] is String ? parseTodoDate(json['due'] as String) : null,
      done: json['done'] == true,
      externalId: json['ext'] is String ? json['ext'] as String : null,
      dated: json['dated'] != false,
      level: TodoImportance.from(json['level']),
      levelled: json['level'] is String,
    );
  }
}

/// What one round has to do.
@immutable
class ListPlan {
  const ListPlan({
    this.putTodos = const [],
    this.removeTodos = const [],
    this.writes = const [],
    this.links = const {},
    this.missing = const {},
    this.unknown = const {},
    this.gone = const {},
  });

  final List<TodoItem> putTodos;
  final List<String> removeTodos;
  final List<EntryWrite> writes;

  /// The links to keep once [writes] went through.
  final Map<String, EntryLink> links;

  /// To-dos whose entry is gone, not acted on until confirmed.
  final Set<String> missing;

  /// Entries that wait before they become a to-do, by the id it would get:
  /// device sync may be about to bring the to-do itself.
  final Set<String> unknown;

  /// Not empty when too many entries are gone at once, with their to-dos.
  /// Nothing is done about it: that is a list being emptied or an account
  /// being reset, not someone working through their to-dos.
  final Set<String> gone;

  bool get emptied => gone.isNotEmpty;
}

/// The to-do id an entry made in the list gets. From the id it has on every
/// device, so two devices that both find it make one to-do.
String importedTodoId(String externalId) => 'r${_digest(externalId)}';

/// [importedTodoId] for an item of the Home Assistant list [entity].
String importedHomeAssistantId(String entity, String key) =>
    'h${_digest('$entity\n$key')}';

String _digest(String text) =>
    sha256.convert(utf8.encode(text)).toString().substring(0, 20);

/// From how many linked entries on "all gone" reads as [ListPlan.emptied].
const int kEmptiedAtLeast = 3;

/// Compares the list with Sennit's to-dos and [links], and says what to do.
///
/// Pure, so every order in which two devices, the list and device sync can
/// deliver a change is a test. [confirmedMissing] and [confirmedUnknown] are
/// the ids an earlier round reported and that stayed so for long enough;
/// [removed] are to-dos known to have been deleted; [unreadable] rows are from
/// a newer build and left alone on both sides.
///
/// [dates] is false for a list without due dates: they are then neither
/// compared nor written. [levels] is true for a list with priorities, which
/// then go both ways; only those set by hand, because one Sennit worked out
/// changes with the day and is nobody's decision. [holdLookalikes] lets an entry that says the same as
/// a to-do already linked wait like an unknown one: it may be a second copy
/// another device is about to take back. [askAtHalf] also stops when half of
/// the open to-dos are gone at once, and [goneConfirmed] is the user's word
/// that they may go.
ListPlan planList({
  required List<TodoItem> todos,
  required List<ListEntry> entries,
  required Map<String, EntryLink> links,
  Set<String> confirmedMissing = const {},
  Set<String> confirmedUnknown = const {},
  Set<String> removed = const {},
  Set<String> unreadable = const {},
  String Function(String externalId) importId = importedTodoId,
  bool dates = true,
  bool levels = false,
  bool holdLookalikes = false,
  bool askAtHalf = false,
  bool goneConfirmed = false,
}) {
  final putTodos = <TodoItem>[];
  final removeTodos = <String>[];
  final writes = <EntryWrite>[];
  final nextLinks = <String, EntryLink>{};
  final missing = <String>{};
  final unknown = <String>{};

  final todoById = {for (final todo in todos) todo.id: todo};
  final idByExternal = {
    for (final MapEntry(key: id, value: link) in links.entries)
      ?link.externalId: id,
  };
  String look(String title, DateTime? due, {required bool done}) =>
      '$done ${dates && due != null ? formatTodoDate(due) : ''} '
      '${_title(title)}';

  final groups = <String, List<ListEntry>>{};
  final repeating = <String>{};
  final loose = <ListEntry>[];
  for (final entry in entries) {
    final linked = entry.todoId ?? idByExternal[entry.externalId];
    if (entry.repeating) {
      if (linked != null) repeating.add(linked);
      continue;
    }
    final own = importId(entry.externalId);
    if (linked != null) {
      (groups[linked] ??= []).add(entry);
    } else if (todoById.containsKey(own)) {
      (groups[own] ??= []).add(entry);
    } else {
      loose.add(entry);
    }
  }

  // An entry and a to-do nobody linked yet that say the same are the same:
  // both lists were filled before they met, or the entry got a new id.
  final free = <String, List<String>>{};
  for (final todo in todos.reversed) {
    if (groups.containsKey(todo.id) || repeating.contains(todo.id)) continue;
    (free[look(todo.title, todo.due, done: todo.done)] ??= []).add(todo.id);
  }
  final linkedLooks = {
    if (holdLookalikes)
      for (final id in groups.keys)
        if (todoById[id] case final todo?)
          look(todo.title, todo.due, done: todo.done),
  };
  final lookalikes = <String>{};
  for (final entry in loose) {
    final says = look(entry.title, entry.due, done: entry.done);
    if (free[says] case final ids? when ids.isNotEmpty) {
      groups[ids.removeAt(0)] = [entry];
      if (holdLookalikes) linkedLooks.add(says);
      continue;
    }
    final own = importId(entry.externalId);
    (groups[own] ??= []).add(entry);
    if (linkedLooks.contains(says)) lookalikes.add(own);
  }

  // Two entries for one to-do: two devices wrote it before the list had
  // brought them together. All devices keep the same one.
  final kept = <String, ({ListEntry entry, ListEntry content})>{};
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
        writes.add(DeleteEntry(other.id));
        if (_later(other.modifiedAt, content.modifiedAt)) content = other;
      } else {
        // Copied in the list and renamed there: an entry of its own.
        final own = importId(other.externalId);
        kept[own] = (entry: other, content: other);
        relink.add(own);
      }
    }
    kept[id] = (entry: keep, content: content);
  }

  EntryLink linkOf(TodoItem todo, {String? externalId}) => EntryLink(
    title: todo.title,
    due: _day(todo.due),
    done: todo.done,
    externalId: externalId,
    dated: dates,
    level: levels ? todo.marks.level : null,
    levelled: levels,
  );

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
      } else if (todo.done ||
          (_title(todo.title) == _title(link.title) &&
              (!dates || !link.dated || _day(todo.due) == _day(link.due)) &&
              todo.done == link.done)) {
        removeTodos.add(id);
        continue;
      }
      writes.add(
        CreateEntry(
          todoId: id,
          title: todo.title,
          due: todo.due,
          level: levels ? todo.marks.level : null,
        ),
      );
      nextLinks[id] = linkOf(todo);
      continue;
    }

    final entry = found.entry;
    final content = found.content;
    final entryTitle = _title(content.title);

    if (todo == null) {
      if (link != null || removed.contains(id)) {
        writes.add(DeleteEntry(entry.id));
        continue;
      }
      if (entry.done || entryTitle.isEmpty) continue;
      // One another device made a to-do of is the same here right away; any
      // other link names a to-do with a chat, which device sync brings.
      final waits =
          lookalikes.contains(id) ||
          entry.todoId == id && id != importId(entry.externalId);
      if (waits && !confirmedUnknown.contains(id)) {
        unknown.add(id);
        continue;
      }
      final item = TodoItem(
        id: id,
        title: entryTitle,
        createdAt: entry.createdAt,
        due: content.due,
        changedAt: content.modifiedAt,
        marks: levels && content.level != null
            ? const TodoMarks().withLevel(
                content.level,
                at: content.modifiedAt ?? entry.createdAt,
              )
            : const TodoMarks(),
      );
      putTodos.add(item);
      nextLinks[id] = linkOf(item, externalId: entry.externalId);
      if (entry.todoId != id && (entry.linkable || relink.contains(id))) {
        writes.add(UpdateEntry(id: entry.id, linkTo: id));
      }
      continue;
    }

    // Both there: each field from the side that changed it, and from the
    // later of the two where both did.
    final entryWins = _later(content.modifiedAt, todo.touchedAt);
    final base = link == null || link.assumed ? null : link;
    T pick<T>(T ours, T theirs, T Function(EntryLink link) before) {
      if (ours == theirs) return ours;
      if (base != null) {
        if (ours == before(base)) return theirs;
        if (theirs == before(base)) return ours;
      }
      return entryWins ? theirs : ours;
    }

    final title = entryTitle.isEmpty
        ? todo.title
        : pick(_title(todo.title), entryTitle, (l) => _title(l.title));
    final due = !dates
        ? _day(todo.due)
        : link != null && !link.dated
        // The list has learnt dates since: an empty one was not taken away.
        ? _day(todo.due) ?? _day(content.due)
        : pick(_day(todo.due), _day(content.due), (l) => _day(l.due));
    final done =
        base == null &&
            !entryWins &&
            (content.modifiedAt == null || link != null)
        // Nothing says which is newer. A tick is a thing somebody did.
        ? todo.done || content.done
        : pick(todo.done, content.done, (l) => l.done);

    final level = levels ? _level(todo, content, base) : todo.marks.level;

    var next = todo;
    if (level != todo.marks.level) {
      next = todo.copyWith(
        // As when it is set in Sennit: it leaves the place it was dragged to.
        marks: todo.marks
            .withLevel(level, at: content.modifiedAt ?? todo.touchedAt)
            .withPin(null),
      );
    }
    if (title != _title(todo.title) ||
        due != _day(todo.due) ||
        done != todo.done) {
      next = next.copyWith(
        title: title,
        due: due,
        clearDue: due == null,
        done: done,
        doneAt: content.doneAt ?? content.modifiedAt,
        changedAt: entryWins ? content.modifiedAt : todo.touchedAt,
        marks: due == _day(todo.due) ? null : next.marks.withPin(null),
      );
    }
    if (!identical(next, todo)) putTodos.add(next);
    final setTitle = title != _title(entry.title);
    final setDue = dates && due != _day(entry.due);
    final setDone = done != entry.done;
    final setLink = entry.todoId != id && entry.linkable;
    final setLevel = levels && level != entry.level;
    if (setTitle || setDue || setDone || setLink || setLevel) {
      writes.add(
        UpdateEntry(
          id: entry.id,
          title: setTitle ? title : null,
          due: setDue ? due : null,
          setDue: setDue,
          done: setDone ? done : null,
          doneAt: setDone && done ? next.doneAt : null,
          linkTo: setLink ? id : null,
          level: setLevel ? level : null,
          setLevel: setLevel,
        ),
      );
    }
    nextLinks[id] = linkOf(next, externalId: entry.externalId);
  }

  final gone = {...missing, ...removeTodos};
  if (removeTodos.isNotEmpty && !goneConfirmed) {
    final stillThere = links.keys.any(
      (id) => kept.containsKey(id) || repeating.contains(id),
    );
    bool open(String id) => todoById[id]?.done == false;
    // Finished ones do not count here: clearing them away is routine.
    final openGone = gone.where(open).length;
    final many =
        askAtHalf &&
        openGone >= kEmptiedAtLeast &&
        (openGone * 2 >= links.keys.where(open).length || openGone >= 10);
    if (many || gone.length >= kEmptiedAtLeast && !stillThere) {
      return ListPlan(links: links, gone: gone);
    }
  }
  return ListPlan(
    putTodos: putTodos,
    removeTodos: removeTodos,
    writes: writes,
    links: nextLinks,
    missing: missing,
    unknown: unknown,
  );
}

/// The priority both sides end with: from the one that changed it, or from the
/// later of the two. Where nothing says what it was before, one that is set
/// wins over none.
TodoImportance? _level(TodoItem todo, ListEntry entry, EntryLink? base) {
  final ours = todo.marks.level;
  final theirs = entry.level;
  if (ours == theirs) return ours;
  if (base != null && base.levelled) {
    if (ours == base.level) return theirs;
    if (theirs == base.level) return ours;
  } else if (ours == null || theirs == null) {
    return ours ?? theirs;
  }
  return _later(entry.modifiedAt, todo.marks.levelAt) ? theirs : ours;
}

/// Titles compared as the to-do list keeps them, on one line.
String _title(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

DateTime? _day(DateTime? time) =>
    time == null ? null : DateTime(time.year, time.month, time.day);

/// Whether [a] is known to be later than [b].
bool _later(DateTime? a, DateTime? b) =>
    a != null && (b == null || a.isAfter(b));
