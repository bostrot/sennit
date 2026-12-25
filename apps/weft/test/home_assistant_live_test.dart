/// The to-do list against a real Home Assistant in a container of your own.
///
/// Only runs when told where it is, and only on this machine:
///
/// `SENNIT_HA_LIVE_URL=http://127.0.0.1:18123 SENNIT_HA_LIVE_TOKEN=… \
///  flutter test test/home_assistant_live_test.dart`
///
/// It empties the lists `todo.household` (Local To-do) and
/// `todo.shopping_list` first, so never point it at anybody's own.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/integrations/home_assistant.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_list.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_todo_sync.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';

void main() {
  final url = Uri.tryParse(Platform.environment['SENNIT_HA_LIVE_URL'] ?? '');
  final token = Platform.environment['SENNIT_HA_LIVE_TOKEN'] ?? '';
  final here = url != null && url.host == '127.0.0.1' && token.isNotEmpty;

  for (final (entity, dates) in [
    ('todo.household', true),
    ('todo.shopping_list', false),
  ]) {
    test(
      'both ways with $entity',
      () async {
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        final settings = stores.settings;
        HomeAssistantLists lists({String? as}) => RemoteHomeAssistantLists(
          client: HomeAssistantClient(baseUrl: url!, token: as ?? token),
        );
        // Somebody else in the house, with a connection of their own.
        final other = lists();
        addTearDown(other.close);
        for (final item in (await other.read(entity)).items) {
          await other.call('remove_item', entity, {
            'item': [item.uid],
          });
        }
        await other.call('add_item', entity, {'item': 'Take out the bins'});
        await other.call('add_item', entity, {'item': 'Buy bulbs'});

        final sync = HomeAssistantTodoSync(
          api: lists(),
          settings: settings,
          settle: const Duration(milliseconds: 50),
          missingFor: const Duration(seconds: 1),
          onChanged: () {},
          madeHere: (_) => true,
          otherDevices: () => false,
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
        List<TodoItem> todos() => TodoStore.read(settings);
        Set<String> titles() => {for (final todo in todos()) todo.title};
        TodoItem todo(String title) =>
            todos().singleWhere((t) => t.title == title);
        void put(String id, String title, {DateTime? due}) => TodoStore.put(
          settings,
          TodoItem(id: id, title: title, createdAt: DateTime.now(), due: due),
        );
        Future<List<HomeAssistantItem>> items() async =>
            (await other.read(entity)).items;
        Future<HomeAssistantItem> item(String title) async =>
            (await items()).singleWhere((i) => i.title == title);
        Future<void> until(bool Function() reached) async {
          final watch = Stopwatch()..start();
          while (!reached() && watch.elapsed < const Duration(seconds: 6)) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(reached(), isTrue);
          // ignore: avoid_print
          print('$entity: arrived after ${watch.elapsedMilliseconds} ms');
        }

        // First connection: together, no copy.
        put('a', 'Buy bulbs');
        put('b', 'Water the plants', due: DateTime(2026, 12, 30));
        await sync.connect(entity, 'List');
        expect(sync.problem, isNull);
        expect(sync.features!.dates, dates);
        expect(titles(), {
          'Buy bulbs',
          'Water the plants',
          'Take out the bins',
        });
        expect(await items(), hasLength(3));
        expect(
          (await item('Water the plants')).due,
          dates ? '2026-12-30' : null,
        );

        // From there, without being asked: done, renamed, new, reopened.
        await other.call('update_item', entity, {
          'item': 'Water the plants',
          'status': 'completed',
        });
        await until(() => todo('Water the plants').done);
        await other.call('update_item', entity, {
          'item': 'Water the plants',
          'status': 'needs_action',
          'rename': 'Water the ferns',
        });
        await until(() => titles().contains('Water the ferns'));
        expect(todo('Water the ferns').done, isFalse);
        expect(todo('Water the ferns').id, 'b');
        await other.call('add_item', entity, {
          'item': 'See the dentist',
          if (dates) 'due_datetime': '2026-12-31 15:30:00',
          if (dates) 'description': 'Bring the card',
        });
        await until(() => titles().contains('See the dentist'));

        // From here: done, renamed, another day, deleted.
        final dentist = todo('See the dentist');
        TodoStore.put(
          settings,
          dentist.copyWith(title: 'See the doctor', due: DateTime(2027, 7, 5)),
        );
        TodoStore.put(settings, todo('Buy bulbs').copyWith(done: true));
        TodoStore.remove(settings, 'b');
        await sync.run();
        expect(sync.problem, isNull);
        expect((await item('Buy bulbs')).done, isTrue);
        expect((await items()).map((i) => i.title), isNot(contains('b')));
        expect(await items(), hasLength(3));
        final doctor = await item('See the doctor');
        if (dates) {
          expect(doctor.day, DateTime(2027, 7, 5));
          expect(doctor.time, '15:30:00');
        }

        // Deleted there.
        await other.call('remove_item', entity, {
          'item': ['Take out the bins'],
        });
        await until(() => !titles().contains('Take out the bins'));

        // Nothing left to do.
        final before = settings.all()..remove(HomeAssistantTodoKeys.base);
        await sync.run();
        expect(settings.all()..remove(HomeAssistantTodoKeys.base), before);

        // Off again: only what Sennit added goes.
        put('n', 'Wrap the presents');
        await sync.run();
        expect(await items(), hasLength(3));
        await sync.disconnect(removeOurs: true);
        expect((await items()).map((i) => i.title), {
          'Buy bulbs',
          'See the doctor',
        });

        // A wrong token and a list that is not there.
        final wrong = lists(as: 'wrong');
        await expectLater(wrong.read(entity), throwsA(isA<Exception>()));
        await expectLater(
          other.read('todo.not_there'),
          throwsA(
            isA<ListUnreadable>().having(
              (e) => e.trouble,
              'trouble',
              ListTrouble.gone,
            ),
          ),
        );
      },
      skip: here ? false : 'needs a Home Assistant of its own',
    );
  }
}
