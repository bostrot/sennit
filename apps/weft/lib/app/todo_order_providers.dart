import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/todo/todo_item.dart';
import '../services/todo/todo_marks.dart';
import '../services/todo/todo_order.dart';
import '../services/todo/todo_priority.dart';
import '../services/todo/todo_store.dart';
import 'providers.dart' show chatsProvider, clockProvider;
import 'session_providers.dart' show kDemoMode;
import 'stores.dart' show watchStored;
import 'todo_providers.dart';

/// The chat a to-do is from, as far as its priority and its heading go.
typedef TodoOrigin = ({String chatId, String title, bool group, bool close});

/// Today, read again with every sync, so nothing is still "due today" the
/// next morning.
final _todayProvider = Provider<String>((ref) {
  ref.watch(chatsProvider);
  return formatTodoDate(ref.watch(clockProvider)());
});

/// Compared by what is in it: every sync hands out new chats, and hardly any
/// changes a thing about the to-dos.
@immutable
class _Origins {
  const _Origins(this.byId);
  final Map<String, TodoOrigin> byId;

  @override
  bool operator ==(Object other) =>
      other is _Origins && mapEquals(other.byId, byId);

  @override
  int get hashCode => Object.hashAllUnordered(byId.values);
}

/// By to-do id. Found by the chat's own id, or by the room of the message
/// when the chat was merged since.
final _originsProvider = Provider<_Origins>((ref) {
  final todos = ref.watch(todoListProvider);
  final wanted = {
    for (final todo in todos) ...[?todo.chatId, ?todo.latestSource?.roomId],
  };
  if (wanted.isEmpty) return const _Origins({});
  final byRoom = <String, TodoOrigin>{};
  for (final chat in ref.watch(chatsProvider).value ?? const []) {
    for (final id in [chat.id, ...chat.roomIds]) {
      if (!wanted.contains(id)) continue;
      byRoom[id] = (
        chatId: chat.id,
        title: chat.title,
        group: chat.isGroup,
        close: chat.pinned && !chat.isGroup,
      );
    }
  }
  return _Origins({
    for (final todo in todos)
      todo.id: ?byRoom[todo.latestSource?.roomId] ?? byRoom[todo.chatId],
  });
});

/// Where each to-do is from, by its id; missing for one typed by hand and
/// for a chat the account no longer has.
final todoOriginsProvider = Provider<Map<String, TodoOrigin>>(
  (ref) => ref.watch(_originsProvider).byId,
);

/// How pressing each open to-do is, by its id.
final todoPrioritiesProvider = Provider<Map<String, TodoPriority>>((ref) {
  ref.watch(_todayProvider);
  final now = ref.watch(clockProvider)();
  final origins = ref.watch(todoOriginsProvider);
  final automatic = ref.watch(
    todoPreferencesProvider.select((p) => p.autoPriority),
  );
  return {
    for (final todo in ref.watch(todoListProvider))
      if (!todo.done)
        todo.id: judgeTodo(
          todo,
          now: now,
          close: origins[todo.id]?.close ?? false,
          automatic: automatic,
        ),
  };
});

/// What the rules say about [todo] if it were due on [due], whatever the user
/// set.
TodoPriority automaticTodoPriority(
  WidgetRef ref,
  TodoItem todo, {
  required DateTime? due,
}) => judgeTodo(
  todo.copyWith(
    due: due,
    clearDue: due == null,
    marks: TodoMarks(signals: todo.marks.signals),
  ),
  now: ref.read(clockProvider)(),
  close: ref.read(todoOriginsProvider)[todo.id]?.close ?? false,
  automatic: ref.read(todoPreferencesProvider).autoPriority,
);

/// The open to-dos in an order, with the heading each is under. The one place
/// that sorts them: the list, the Now page and the companion all read this.
final todosInOrderProvider = Provider.family<List<TodoPlaced>, TodoOrder>((
  ref,
  order,
) {
  ref.watch(_todayProvider);
  final priorities = ref.watch(todoPrioritiesProvider);
  final origins = ref.watch(todoOriginsProvider);
  return sortTodos(
    ref.watch(todoListProvider),
    order,
    now: ref.watch(clockProvider)(),
    levelOf: (todo) => priorities[todo.id]?.level ?? TodoImportance.normal,
    chatOf: (todo) => origins[todo.id]?.chatId ?? todo.chatId,
  );
});

/// The first day a list could start out sorted. One with to-dos from before
/// looked different, and its owner may want that back.
final DateTime _sortedSince = DateTime(2027, 1, 10);

/// Whether to say, once, that the list is sorted now and where to change it:
/// to somebody who had to-dos before it was and has not chosen an order.
final todoOrderNoteProvider = Provider<bool>((ref) {
  final chosen = watchStored(ref, (stores) {
    final settings = stores.settings;
    return settings.getString(TodoStore.order) != null ||
        settings.getBool(TodoStore.orderNoteClosed);
  });
  if (kDemoMode || (chosen ?? true)) return false;
  final todos = ref.watch(todoListProvider);
  return todos.where((todo) => !todo.done).length > 1 &&
      todos.any((todo) => todo.createdAt.isBefore(_sortedSince));
});

/// The open to-dos in the order everything but the list itself shows them.
final todosByOrderProvider = Provider<List<TodoItem>>((ref) {
  final order = ref.watch(todoPreferencesProvider.select((p) => p.order));
  return [
    for (final (:item, section: _) in ref.watch(
      todosInOrderProvider(order.elsewhere),
    ))
      item,
  ];
});
