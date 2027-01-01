import 'package:flutter/foundation.dart';

import 'todo_item.dart';
import 'todo_marks.dart';
import 'todo_stats.dart' show dateOnly;
import 'todo_words.dart';

export 'todo_marks.dart' show TodoImportance;

/// Why a to-do has the level it has, in the order they are named when they
/// weigh the same.
enum TodoWhyKind {
  overdue,
  today,
  tomorrow,
  soon,

  /// Words named a last day: [TodoWhy.day].
  by,

  /// Somebody asked [TodoWhy.count] times.
  asked,

  /// Somebody asked, days ago.
  waiting,
  urgent,
  promised,
  official,

  /// From somebody the user has pinned.
  close,
  noRush,

  /// On the list for weeks, and nobody asked.
  old,

  /// The user's AI model thought so.
  model,
}

@immutable
class TodoWhy {
  const TodoWhy(this.kind, {this.count = 0, this.day});

  final TodoWhyKind kind;
  final int count;
  final DateTime? day;

  @override
  bool operator ==(Object other) =>
      other is TodoWhy &&
      other.kind == kind &&
      other.count == count &&
      other.day == day;

  @override
  int get hashCode => Object.hash(kind, count, day);

  @override
  String toString() => 'TodoWhy(${kind.name})';
}

/// How pressing a to-do is, and why.
@immutable
class TodoPriority {
  const TodoPriority(
    this.level, {
    this.why = const [],
    this.byHand = false,
    this.dayOnly = false,
  });

  final TodoImportance level;

  /// The two reasons that weigh most, the first one first. Empty for a
  /// [TodoImportance.normal] nothing speaks for, and for one set by hand.
  final List<TodoWhy> why;

  final bool byHand;

  /// Whether it is high for its day alone, which the list shows already.
  final bool dayOnly;

  @override
  bool operator ==(Object other) =>
      other is TodoPriority &&
      other.level == level &&
      other.byHand == byHand &&
      other.dayOnly == dayOnly &&
      listEquals(other.why, why);

  @override
  int get hashCode => Object.hash(level, byHand, dayOnly, Object.hashAll(why));

  @override
  String toString() => 'TodoPriority(${level.name}, $why)';
}

/// How long nobody has to do anything about a to-do before it counts as old.
const Duration kTodoOldAfter = Duration(days: 30);

/// How long after somebody asked they are waiting.
const Duration kTodoWaitingAfter = Duration(days: 2);

const int _enough = 3;

/// The level of [item] at [now]: the one set by hand, or by these rules, on
/// this device and without asking a model.
///
/// Each thing that speaks for or against a to-do has a weight; three is
/// [TodoImportance.high], below nothing [TodoImportance.low]. Late, today, "urgent", "by
/// Monday" and being asked twice are enough alone. A bill, somebody waiting,
/// a promise, a day that is near and a [close] person need each other.
///
/// The user's model only has a say where the rules come to
/// [TodoImportance.normal]: it cannot make what is due today wait. [automatic] is
/// off when the user wants no levels but their own.
TodoPriority judgeTodo(
  TodoItem item, {
  required DateTime now,
  bool close = false,
  bool automatic = true,
}) {
  if (item.marks.level case final level?) {
    return TodoPriority(level, byHand: true);
  }
  if (!automatic) return const TodoPriority(TodoImportance.normal);

  final signals = item.marks.signals;
  final title = _titleOf(item);
  final weights = <TodoWhy, int>{};
  void add(int weight, TodoWhyKind kind, {int count = 0, DateTime? day}) =>
      weights[TodoWhy(kind, count: count, day: day)] = weight;

  final today = dateOnly(now);
  final ahead = item.due == null ? null : _days(today, item.due!);
  switch (ahead) {
    case final d? when d < 0:
      add(4, TodoWhyKind.overdue);
    case 0:
      add(4, TodoWhyKind.today);
    case 1:
      add(2, TodoWhyKind.tomorrow);
    case 2 || 3:
      add(1, TodoWhyKind.soon, day: item.due);
    case null:
      // Only without a day of its own, which is what the user went by.
      if (title.by ?? signals.by case final by?
          when _days(today, by).abs() <= 7) {
        add(3, TodoWhyKind.by, day: by);
      }
  }

  final times = signals.timesAsked;
  final waited = times == 0 ? Duration.zero : now.difference(signals.asks.last);
  if (times > 1) {
    add(3, TodoWhyKind.asked, count: times);
  } else if (times == 1) {
    waited >= kTodoWaitingAfter
        ? add(2, TodoWhyKind.waiting)
        : add(1, TodoWhyKind.asked, count: 1);
  }
  if (signals.promised case final at?) {
    add(now.difference(at) >= kTodoWaitingAfter ? 2 : 1, TodoWhyKind.promised);
  }

  // Its own title over what was said around it.
  switch (title.tone ?? signals.tone) {
    case TodoTone.urgent:
      add(3, TodoWhyKind.urgent);
    // A day that has come does not wait, whatever was said before.
    case TodoTone.relaxed when ahead == null || ahead > 0:
      add(-3, TodoWhyKind.noRush);
    case TodoTone.relaxed || null:
      break;
  }
  if (title.official) {
    // What an office wants by a day is late the day after.
    final near = ahead != null && ahead <= 7;
    add(near ? 3 : 2, TodoWhyKind.official);
  }
  if (close) add(1, TodoWhyKind.close);
  if (item.due == null &&
      times == 0 &&
      signals.promised == null &&
      now.difference(item.touchedAt) >= kTodoOldAfter) {
    add(-1, TodoWhyKind.old);
  }

  final sum = weights.values.fold(0, (a, b) => a + b);
  final level = sum >= _enough
      ? TodoImportance.high
      : sum < 0
      ? TodoImportance.low
      : TodoImportance.normal;
  if (level == TodoImportance.normal) {
    return switch (signals.model) {
      final model? when model != TodoImportance.normal => TodoPriority(
        model,
        why: const [TodoWhy(TodoWhyKind.model)],
      ),
      _ => const TodoPriority(TodoImportance.normal),
    };
  }
  // The reasons for the level it has, not those that spoke against it.
  final low = level == TodoImportance.low;
  final why =
      [
        for (final MapEntry(key: why, value: weight) in weights.entries)
          if (low ? weight < 0 : weight > 0) (why, weight.abs()),
      ]..sort((a, b) {
        final byWeight = b.$2.compareTo(a.$2);
        return byWeight != 0
            ? byWeight
            : a.$1.kind.index.compareTo(b.$1.kind.index);
      });
  return TodoPriority(
    level,
    why: List.unmodifiable([for (final (why, _) in why.take(2)) why]),
    dayOnly: ahead != null && ahead <= 0 && sum - 4 < _enough,
  );
}

int _days(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// Titles as read before: the list is judged again with every change, and a
/// title is looked at in eight languages. Far more than a list has open, or
/// every change would read a long one again from the start.
final _titles = <(String, DateTime), TodoReading>{};

TodoReading _titleOf(TodoItem item) {
  if (_titles.length > 20000) _titles.clear();
  return _titles[(item.title, item.createdAt)] ??= readTodoWords(
    item.title,
    at: item.createdAt,
    title: true,
  );
}
