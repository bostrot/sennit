import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/todo/reminders/apple_reminders.dart';
import 'package:weft/services/todo/reminders/reminder_sync.dart';
import 'package:weft/services/todo/sync/todo_plan.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';

/// The to-do list against the real EventKit, through `RemindersChannel.swift`.
///
/// On an iPhone, with Reminders allowed for Sennit beforehand. It makes the
/// list "Sennit" and removes it again, so not on one where the to-do list is
/// already connected, nor on a Mac whose Reminders are somebody's.
///
/// `cd apps/weft && flutter test integration_test/apple_reminders_test.dart -d <id>`
///
/// Skipped off iOS, as on CI's Linux.
///
/// `Runner` does not build for the simulator. There, `RemindersChannel.swift`
/// and `services/todo/` go into an empty Flutter app, and
/// `xcrun simctl privacy <udid> grant reminders <bundle id>` answers the prompt.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a to-do goes to Reminders and comes back',
    (tester) async {
      final api = ChannelAppleReminders();
      expect(await api.access(), RemindersAccess.full);
      final stores = WeftStores.inMemory();
      final settings = stores.settings;
      var changes = 0;
      final listening = api.changes.listen((_) => changes++);
      final sync = ReminderSync(
        api: api,
        settings: settings,
        missingFor: Duration.zero,
        onChanged: () {},
        applyTodos: ({changed = const [], removed = const []}) {
          for (final item in changed) {
            TodoStore.put(settings, item);
          }
          for (final id in removed) {
            TodoStore.remove(settings, id);
          }
        },
      );
      addTearDown(sync.dispose);
      addTearDown(listening.cancel);

      TodoItem todo(String id) =>
          TodoStore.read(settings).singleWhere((t) => t.id == id);
      Future<ListEntry> reminder(String title) async => (await api.reminders(
        sync.list!.id,
      ))!.singleWhere((r) => r.title == title);

      TodoStore.put(
        settings,
        TodoItem(
          id: 'plants',
          title: 'Water the plants',
          createdAt: DateTime.now(),
          due: DateTime(2027, 1, 4),
        ),
      );
      TodoStore.put(
        settings,
        TodoItem(id: 'bulbs', title: 'Buy bulbs', createdAt: DateTime.now()),
      );
      expect(await sync.enable(), isTrue, reason: '${sync.problem}');
      final list = sync.list!.id;
      expect(sync.list!.title, 'Sennit');

      final plants = await reminder('Water the plants');
      expect(plants.due, DateTime(2027, 1, 4));
      expect(plants.todoId, 'plants');
      expect(plants.done, isFalse);
      expect((await reminder('Buy bulbs')).due, isNull);

      // Ticked and moved in Reminders.
      await api.write(list, [
        UpdateEntry(id: plants.id, done: true, doneAt: DateTime(2027, 1, 3)),
        UpdateEntry(
          id: (await reminder('Buy bulbs')).id,
          due: DateTime(2027, 3, 28),
          setDue: true,
        ),
      ]);
      await sync.run();
      expect(todo('plants').done, isTrue);
      expect(todo('plants').doneAt, DateTime(2027, 1, 3));
      expect(todo('bulbs').due, DateTime(2027, 3, 28));

      // Opened again, renamed and its day taken away in Sennit.
      TodoStore.put(settings, todo('plants').copyWith(done: false));
      TodoStore.put(
        settings,
        todo('bulbs').copyWith(title: 'Buy tulips', clearDue: true),
      );
      await sync.run();
      expect((await reminder('Water the plants')).done, isFalse);
      expect((await reminder('Buy tulips')).due, isNull);

      // Nothing left to do, and nothing doubled.
      final before = await api.reminders(list);
      await sync.run();
      expect(before, hasLength(2));
      expect((await api.reminders(list))!.map((r) => r.modifiedAt), [
        for (final r in before!) r.modifiedAt,
      ]);

      // Deleted in Reminders, then in Sennit.
      await api.write(list, [DeleteEntry(plants.id)]);
      await sync.run();
      await sync.run();
      expect(TodoStore.read(settings).single.id, 'bulbs');
      TodoStore.remove(settings, 'bulbs');
      await sync.run();
      expect(await api.reminders(list), isEmpty);

      // Off, with the list Sennit made.
      await sync.disable(removeReminders: true);
      expect(sync.enabled, isFalse);
      expect(await api.reminders(list), isNull);
      expect((await api.lists()).where((l) => l.title == 'Sennit'), isEmpty);
      expect(changes, greaterThan(0), reason: 'EKEventStoreChanged arrives');
    },
    skip: defaultTargetPlatform != TargetPlatform.iOS,
  );
}
