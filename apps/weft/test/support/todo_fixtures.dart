import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_domain/weft_domain.dart';

import 'recording_repository.dart';

/// The day the to-do scenes play on: the demo fixtures' own.
final DateTime todoNow = DemoChatRepository.fixtureNow;

DateTime todoDay(int days) =>
    DateTime(todoNow.year, todoNow.month, todoNow.day + days);

/// Invented chats for the to-do scenes, one with a picture.
class TodoChatRepository extends RecordingChatRepository {
  TodoChatRepository(super.inner, {this.avatarUrl});

  /// Nora's picture.
  final String? avatarUrl;

  @override
  Stream<List<Chat>> watchChats() => Stream.value([
    Chat(
      id: '!nora:example.org',
      title: 'Nora Lind',
      avatarUrl: avatarUrl,
      sources: const [
        ChatSource(roomId: '!nora:example.org', network: ChatNetwork.signal),
      ],
    ),
    const Chat(
      id: '!choir:example.org',
      title: 'Choir',
      isGroup: true,
      sources: [
        ChatSource(roomId: '!choir:example.org', network: ChatNetwork.matrix),
      ],
    ),
  ]);
}

/// A list with every kind of row: each effort, none, typed and found, due
/// before, on and after [todoNow], and undated.
List<TodoItem> todoScene() {
  var minute = 0;
  TodoItem item(
    String id,
    String title, {
    int? difficulty,
    int? due,
    String? chatId,
    String? chatTitle,
  }) => TodoItem(
    id: id,
    title: title,
    // In this order on the list, which is newest first.
    createdAt: todoNow.subtract(Duration(days: 1, minutes: minute++)),
    difficulty: difficulty,
    due: due == null ? null : todoDay(due),
    chatId: chatId,
    chatTitle: chatTitle,
    fromAi: chatId != null,
  );
  return [
    item(
      'cake',
      'Tell Nora which cake to order',
      difficulty: 1,
      due: 0,
      chatId: '!nora:example.org',
      chatTitle: 'Nora Lind',
    ),
    item('voucher', 'Use the climbing voucher', difficulty: 2, due: 8),
    item('attic', 'Clear out the attic', difficulty: 3),
    item(
      'library',
      'Return the library books',
      difficulty: 1,
      due: -3,
      chatId: '!gone:example.org',
      chatTitle: 'Theo Falk',
    ),
    item(
      'songs',
      'Pick three songs for the summer concert and send them round',
      difficulty: 2,
      chatId: '!choir:example.org',
      chatTitle: 'Choir',
    ),
    item('move', 'Plan the move', difficulty: 5, due: 60),
    item('bulbs', 'Buy light bulbs'),
  ];
}

/// [items] on the list, and [points] earned on each of the last [streak]
/// days, today included.
WeftStores todoStores({List<TodoItem>? items, int streak = 3, int points = 5}) {
  final stores = WeftStores.inMemory();
  // These to-dos are from before the list was sorted, which it says once.
  stores.settings.setBool(TodoStore.orderNoteClosed, value: true);
  for (final item in items ?? todoScene()) {
    TodoStore.put(stores.settings, item);
  }
  for (var day = 0; day < streak; day++) {
    TodoStore.logCompletion(
      stores.settings,
      TodoItem(
        id: 'done-$day',
        title: 'Done',
        createdAt: todoDay(-day),
        done: true,
        doneAt: todoDay(-day).add(const Duration(hours: 9)),
        difficulty: points,
      ),
    );
  }
  return stores;
}
