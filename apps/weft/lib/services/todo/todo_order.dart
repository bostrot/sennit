import 'package:flutter/foundation.dart';

import 'todo_groups.dart';
import 'todo_item.dart';
import 'todo_marks.dart';
import 'todo_stats.dart' show dateOnly;

/// The orders the to-do list can have.
enum TodoOrder {
  /// Late, today, high, then by day.
  smart,
  day,
  chat,

  /// As the user dragged them.
  mine;

  /// Whether to-dos can be moved in it.
  bool get movable => this == smart || this == mine;

  /// The order outside the list, where there is one row per to-do and none
  /// per chat.
  TodoOrder get elsewhere => this == chat ? smart : this;

  static TodoOrder from(String? value) =>
      values.where((order) => order.name == value).firstOrNull ?? smart;
}

/// What a heading in the list stands for.
enum TodoSectionKind {
  overdue,
  today,
  important,
  soon,
  later,
  noDate,
  chat,
  all,
}

/// A part of the list under one heading. [chat] is the chat's id, null for
/// what the user typed.
typedef TodoSection = ({TodoSectionKind kind, String? chat});

/// A to-do and the heading it is under.
typedef TodoPlaced = ({TodoItem item, TodoSection section});

// ---- places --------------------------------------------------------------------
//
// A place is a string of digits compared as text, the greater one first. A
// to-do nobody moved has one made of the time it was added, so new ones are
// on top; one that was moved gets a string between its neighbours', and no
// other to-do has to change. Two devices that move two to-dos at once
// therefore write two different rows, and both moves stay.

/// The place [item] has before anybody moves it.
String todoKeyOf(TodoItem item) =>
    _key(item.createdAt.millisecondsSinceEpoch, item.id);

String _key(int ms, String id) =>
    '${ms.clamp(0, 999999999999999).toString().padLeft(15, '0')}${_salt(id)}';

/// Three digits of [id], so two to-dos dropped into the same gap on two
/// devices, or added in the same moment, never get the same place.
String _salt(String id) {
  var hash = 0x811c9dc5;
  for (final unit in id.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  final number = hash % 900;
  return '${number ~/ 9 ~/ 10}${number ~/ 9 % 10}${number % 9 + 1}';
}

/// A place for the to-do [id] under [above] and over [below]; null for the
/// end of the list on that side.
String todoKeyBetween(String? above, String? below, {required String id}) {
  if (above != null && below != null && below.compareTo(above) < 0) {
    return '${_between(below, above)}${_salt(id)}';
  }
  int ms(String key) => int.parse(key.padRight(15, '0').substring(0, 15));
  if (below != null) return _key(ms(below) + 1, id);
  if (above != null) return _key(ms(above) - 1, id);
  return _key(0, id);
}

/// Digits that sort after [low] and before [high] whatever follows them.
String _between(String low, String high) {
  final out = StringBuffer();
  var open = false;
  for (var i = 0; ; i++) {
    final a = i < low.length ? low.codeUnitAt(i) - 48 : 0;
    final b = open || i >= high.length ? 10 : high.codeUnitAt(i) - 48;
    if (b - a > 1) {
      out.write((a + b) ~/ 2);
      return '$out';
    }
    out.write(a);
    if (b > a) open = true;
  }
}

// ---- sorting -------------------------------------------------------------------

/// What a to-do sorts by: its own, or what it was dropped beside.
typedef _Slot = ({DateTime? due, TodoImportance level, String key});

_Slot _slotOf(TodoItem item, TodoImportance level, {bool pins = true}) {
  final pin = pins ? item.marks.pin : null;
  return pin != null
      ? (due: pin.due, level: pin.level, key: pin.key)
      : (
          due: item.due == null ? null : dateOnly(item.due!),
          level: level,
          key: todoKeyOf(item),
        );
}

TodoSectionKind _byDay(DateTime? due, DateTime now) =>
    due != null && dateOnly(due) == dateOnly(now)
    ? TodoSectionKind.today
    : switch (todoGroupOf(due, now: now)) {
        TodoGroup.overdue => TodoSectionKind.overdue,
        TodoGroup.soon => TodoSectionKind.soon,
        TodoGroup.later => TodoSectionKind.later,
        TodoGroup.noDate => TodoSectionKind.noDate,
      };

TodoSectionKind _smart(_Slot slot, DateTime now) {
  final day = _byDay(slot.due, now);
  return slot.level == TodoImportance.high &&
          day != TodoSectionKind.overdue &&
          day != TodoSectionKind.today
      ? TodoSectionKind.important
      : day;
}

int _compare(_Slot a, _Slot b, TodoSectionKind section) {
  // Under one of these two everything presses. Only what can wait goes last;
  // high and normal are the same there, or one that was dropped beside
  // another while neither was due would lose it on the day.
  final pressing =
      section == TodoSectionKind.overdue || section == TodoSectionKind.today;
  int rank(TodoImportance level) =>
      level == TodoImportance.low ? 2 : (pressing ? 0 : level.index);
  final byLevel = rank(a.level).compareTo(rank(b.level));
  if (pressing && byLevel != 0) return byLevel;
  final byDay = switch ((a.due, b.due)) {
    (null, null) => 0,
    (null, _) => 1,
    (_, null) => -1,
    (final x?, final y?) => x.compareTo(y),
  };
  if (byDay != 0) return byDay;
  return byLevel != 0 ? byLevel : b.key.compareTo(a.key);
}

/// The open ones of [items] in [order].
///
/// [levelOf] is what each counts as, [chatOf] the chat it belongs to as the
/// account has it now, null for none.
List<TodoPlaced> sortTodos(
  Iterable<TodoItem> items,
  TodoOrder order, {
  required DateTime now,
  required TodoImportance Function(TodoItem item) levelOf,
  String? Function(TodoItem item)? chatOf,
}) {
  final open = [
    for (final item in items)
      if (!item.done) item,
  ];
  if (order == TodoOrder.mine) {
    final keyed =
        [
          for (final item in open)
            (item: item, key: item.marks.place ?? todoKeyOf(item)),
        ]..sort((a, b) {
          final byKey = b.key.compareTo(a.key);
          return byKey != 0 ? byKey : a.item.id.compareTo(b.item.id);
        });
    return [
      for (final (:item, key: _) in keyed)
        (item: item, section: (kind: TodoSectionKind.all, chat: null)),
    ];
  }

  final rows =
      [
        for (final item in open)
          () {
            final slot = _slotOf(
              item,
              levelOf(item),
              pins: order != TodoOrder.day,
            );
            return (
              item: item,
              slot: slot,
              kind: order == TodoOrder.day
                  ? _byDay(slot.due, now)
                  : _smart(slot, now),
            );
          }(),
      ]..sort((a, b) {
        final byKind = a.kind.index.compareTo(b.kind.index);
        if (byKind != 0) return byKind;
        final bySlot = _compare(a.slot, b.slot, a.kind);
        return bySlot != 0 ? bySlot : a.item.id.compareTo(b.item.id);
      });
  if (order != TodoOrder.chat) {
    return [
      for (final row in rows)
        (item: row.item, section: (kind: row.kind, chat: null)),
    ];
  }
  // The chat with the most pressing to-do first, and inside each the same
  // order as in the smart list.
  final byChat = <String?, List<TodoItem>>{};
  for (final row in rows) {
    (byChat[chatOf?.call(row.item) ?? row.item.chatId] ??= []).add(row.item);
  }
  return [
    for (final MapEntry(key: chat, value: items) in byChat.entries)
      for (final item in items)
        (item: item, section: (kind: TodoSectionKind.chat, chat: chat)),
  ];
}

/// Where [item] goes in the smart order when it is dropped under [above] and
/// over [below], the neighbours under the same heading.
///
/// It takes over the day and the level of the one it was dropped on, so it
/// moves on together with it: on top of what is due on Friday, it is on top
/// of what is late on Saturday.
TodoPin pinBetween(
  TodoItem item, {
  required TodoItem? above,
  required TodoItem? below,
  required TodoImportance Function(TodoItem item) levelOf,
}) {
  final over = above == null ? null : _slotOf(above, levelOf(above));
  final under = below == null ? null : _slotOf(below, levelOf(below));
  final next = under ?? over ?? _slotOf(item, levelOf(item), pins: false);
  final alike =
      over != null &&
      under != null &&
      over.due == under.due &&
      over.level == under.level;
  return TodoPin(
    due: next.due,
    level: next.level,
    key: todoKeyBetween(
      under == null || alike ? over?.key : null,
      under?.key,
      id: item.id,
    ),
  );
}

// ---- holding still ----------------------------------------------------------------

/// The list as it stands on the screen.
///
/// Levels change by themselves, at midnight, when somebody asks again, when
/// another device says so. What the user is looking at must not move for any
/// of that, so the order is taken once, when the list comes into view, and
/// kept until it does again. Only what the user moves themselves goes to its
/// new place, and what is new slots in.
@immutable
class TodoArrangement {
  const TodoArrangement._(this._rows);

  factory TodoArrangement.of(List<TodoPlaced> sorted) => TodoArrangement._([
    for (final (:item, :section) in sorted) (id: item.id, section: section),
  ]);

  final List<({String id, TodoSection section})> _rows;

  /// The to-dos that are in [sorted], in the order they have here.
  List<TodoPlaced> show(List<TodoPlaced> sorted) {
    final byId = {for (final row in sorted) row.item.id: row.item};
    return [
      for (final (:id, :section) in _rows)
        if (byId[id] case final item?) (item: item, section: section),
    ];
  }

  /// With everything new in [sorted], and those of [moved], where [sorted]
  /// has them; the others stay as they are to each other. One that was
  /// ticked off keeps its place, should the user take that back.
  TodoArrangement settle(
    List<TodoPlaced> sorted, {
    Set<String> moved = const {},
  }) {
    final known = {
      for (final row in _rows)
        if (!moved.contains(row.id)) row.id,
    };
    if (sorted.every((row) => known.contains(row.item.id))) return this;
    final rows = [
      for (final row in _rows)
        if (!moved.contains(row.id)) row,
    ];
    for (final (index, (:item, :section)) in sorted.indexed) {
      if (known.contains(item.id)) continue;
      rows.insert(_placeFor(rows, sorted, index), (
        id: item.id,
        section: section,
      ));
      known.add(item.id);
    }
    return TodoArrangement._(rows);
  }

  static int _placeFor(
    List<({String id, TodoSection section})> rows,
    List<TodoPlaced> sorted,
    int index,
  ) {
    final section = sorted[index].section;
    // Under the nearest one before it that stands under the same heading.
    for (var i = index - 1; i >= 0 && sorted[i].section == section; i--) {
      final at = rows.indexWhere(
        (row) => row.id == sorted[i].item.id && row.section == section,
      );
      if (at >= 0) return at + 1;
    }
    final first = rows.indexWhere((row) => row.section == section);
    if (first >= 0) return first;
    // A heading that was not there: after the last one before it that is.
    for (var i = index - 1; i >= 0; i--) {
      final at = rows.lastIndexWhere((row) => row.section == sorted[i].section);
      if (at >= 0) return at + 1;
    }
    return 0;
  }

  /// With [id] under [above], or on top of its heading [section] when null.
  TodoArrangement move(
    String id, {
    required String? above,
    required TodoSection section,
  }) {
    final rows = [
      for (final row in _rows)
        if (row.id != id) row,
    ];
    final at = above == null
        ? rows.indexWhere((row) => row.section == section)
        : rows.indexWhere((row) => row.id == above) + 1;
    rows.insert(at < 0 ? rows.length : at, (id: id, section: section));
    return TodoArrangement._(rows);
  }
}
