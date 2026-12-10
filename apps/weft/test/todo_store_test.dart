import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  late WeftStores stores;
  SettingsStore settings() => stores.settings;

  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  TodoItem item(
    String id,
    String title, {
    DateTime? created,
    bool done = false,
    String? chatId,
  }) => TodoItem(
    id: id,
    title: title,
    createdAt: created ?? DateTime(2026, 12),
    done: done,
    chatId: chatId,
    fromAi: chatId != null,
  );

  group('stableId', () {
    test('the same chat and title give the same id, whatever the spacing '
        'and case', () {
      expect(
        TodoStore.stableId('!a:x', 'Bring the cake'),
        TodoStore.stableId('!a:x', '  bring  THE cake '),
      );
    });

    test('another chat or another title give another id', () {
      final id = TodoStore.stableId('!a:x', 'Bring the cake');
      expect(TodoStore.stableId('!b:x', 'Bring the cake'), isNot(id));
      expect(TodoStore.stableId('!a:x', 'Bring the cups'), isNot(id));
      expect(TodoStore.stableId(null, 'Bring the cake'), isNot(id));
    });
  });

  group('rows', () {
    test('read newest first, and skip a row this build cannot read', () {
      TodoStore.put(settings(), item('a', 'Old', created: DateTime(2026, 1)));
      TodoStore.put(settings(), item('b', 'New', created: DateTime(2026, 6)));
      settings()
        ..setString('${TodoStore.itemPrefix}broken', 'not json')
        ..setString('${TodoStore.itemPrefix}empty', '{}');

      expect(
        [for (final i in TodoStore.read(settings())) i.title],
        ['New', 'Old'],
      );
    });

    test('a removed entry leaves no row', () {
      TodoStore.put(settings(), item('a', 'Buy milk'));
      TodoStore.remove(settings(), 'a');
      expect(TodoStore.read(settings()), isEmpty);
      expect(settings().getString('${TodoStore.itemPrefix}a'), isNull);
    });
  });

  group('migrate', () {
    test('splits the old blob into rows once, and removes it', () {
      settings().setJson(TodoStore.legacyItems, {
        'items': TodoItem.listToJson([
          item('1', 'Buy milk'),
          item('2', 'Bring the cake', chatId: '!a:x', done: true),
        ]),
      });

      expect(TodoStore.migrate(settings()), isTrue);
      expect(TodoStore.migrate(settings()), isFalse);

      final rows = TodoStore.read(settings());
      expect(rows, hasLength(2));
      expect(settings().getString(TodoStore.legacyItems), isNull);
      final cake = rows.firstWhere((i) => i.title == 'Bring the cake');
      expect(cake.id, TodoStore.stableId('!a:x', 'Bring the cake'));
      expect(cake.done, isTrue);
      expect(cake.fromAi, isTrue);
    });

    test('the same entry twice on one device becomes one, the open one', () {
      settings().setJson(TodoStore.legacyItems, {
        'items': TodoItem.listToJson([
          item('1', 'Bring the cake', chatId: '!a:x', done: true),
          item('2', 'bring the cake', chatId: '!a:x'),
        ]),
      });
      TodoStore.migrate(settings());

      final rows = TodoStore.read(settings());
      expect(rows.single.done, isFalse);
    });

    test('a row another device already shared is kept as it is', () {
      final id = TodoStore.stableId('!a:x', 'Bring the cake');
      TodoStore.put(
        settings(),
        item(id, 'Bring the cake', chatId: '!a:x', done: true),
      );
      settings().setJson(TodoStore.legacyItems, {
        'items': TodoItem.listToJson([
          item('1', 'Bring the cake', chatId: '!a:x'),
        ]),
      });
      TodoStore.migrate(settings());

      expect(TodoStore.read(settings()).single.done, isTrue);
    });

    test('excluded chats from the old list become rows, and the list stays '
        'for 1.0.34', () {
      settings().setJson(TodoStore.legacyExcluded, {
        'chats': ['!a:x', '!b:x'],
      });
      expect(TodoStore.migrate(settings()), isTrue);
      expect(TodoStore.migrate(settings()), isFalse);

      expect(settings().getString('${TodoStore.excludedPrefix}!a:x'), 'true');
      expect(settings().getString('${TodoStore.excludedPrefix}!b:x'), 'true');
      expect(settings().getJson(TodoStore.legacyExcluded), isNotNull);
    });
  });

  group('excluded chats', () {
    test('a toggle writes the row and keeps the old list in step', () {
      TodoStore.setExcluded(settings(), '!a:x', excluded: true);
      TodoStore.setExcluded(settings(), '!b:x', excluded: true);
      TodoStore.setExcluded(settings(), '!a:x', excluded: false);

      expect(TodoStore.readExcluded(settings()), {'!b:x'});
      expect(settings().getJson(TodoStore.legacyExcluded)?['chats'], ['!b:x']);
    });

    test('a chat only 1.0.34 left out is still left out', () {
      settings().setJson(TodoStore.legacyExcluded, {
        'chats': ['!old:x'],
      });
      TodoStore.setExcluded(settings(), '!new:x', excluded: true);
      expect(TodoStore.readExcluded(settings()), {'!old:x', '!new:x'});
      expect(settings().getJson(TodoStore.legacyExcluded)?['chats'], [
        '!new:x',
        '!old:x',
      ]);
    });
  });
}
