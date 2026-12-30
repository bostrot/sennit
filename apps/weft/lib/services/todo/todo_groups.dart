import 'todo_item.dart';
import 'todo_stats.dart' show dateOnly;

/// How many days ahead still counts as soon.
const int kTodoSoonDays = 14;

/// When an open to-do is due, in the order the list shows them.
enum TodoGroup { overdue, soon, later, noDate }

/// The group of something [due] as of [now].
TodoGroup todoGroupOf(DateTime? due, {required DateTime now}) {
  if (due == null) return TodoGroup.noDate;
  final day = dateOnly(due);
  final today = dateOnly(now);
  if (day.isBefore(today)) return TodoGroup.overdue;
  // By calendar day rather than by hours, so a clock change moves nothing.
  final last = DateTime(today.year, today.month, today.day + kTodoSoonDays);
  return day.isAfter(last) ? TodoGroup.later : TodoGroup.soon;
}

/// [items] by group, only the groups that have any. Inside a group they keep
/// the order they came in.
Map<TodoGroup, List<TodoItem>> groupTodos(
  Iterable<TodoItem> items, {
  required DateTime now,
}) {
  final groups = {for (final group in TodoGroup.values) group: <TodoItem>[]};
  for (final item in items) {
    groups[todoGroupOf(item.due, now: now)]!.add(item);
  }
  return groups..removeWhere((_, items) => items.isEmpty);
}
