/// The to-do list in a Home Assistant list: devices with their own store, one
/// Home Assistant between them, and device sync played by copying the rows it
/// would copy.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/integrations/home_assistant_socket.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_list.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_todo_sync.dart';
import 'package:weft/services/todo/reminders/apple_reminders.dart';
import 'package:weft/services/todo/reminders/reminder_sync.dart';
import 'package:weft/services/todo/sync/todo_plan.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_store/weft_store.dart' show kSettingsExcludedFromBackup;
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/fake_apple_reminders.dart';
import 'support/fake_home_assistant.dart';

/// The time every device agrees on.
class _Clock {
  DateTime time = DateTime(2026, 12, 23, 10);

  DateTime call() => time;

  void pass(Duration by) => time = time.add(by);
}

class _Device {
  _Device(
    this.ha,
    this.clock, {
    String seed = 'phone',
    String url = 'http://ha.invalid:8123',
    String token = 'fake-token',
    FakeICloud? cloud,
    WeftStores? stores,
  }) : stores = stores ?? WeftStores.inMemory() {
    sync = HomeAssistantTodoSync(
      api: ha.forDevice(url: url, token: token, now: clock.call),
      settings: this.stores.settings,
      now: clock.call,
      onChanged: () => told++,
      madeHere: made.contains,
      otherDevices: () => shares,
      deviceSeed: seed,
      applyTodos: _apply,
    );
    addTearDown(sync.dispose);
    if (cloud != null) {
      apple = ReminderSync(
        api: FakeAppleReminders(cloud: cloud),
        settings: this.stores.settings,
        now: clock.call,
        onChanged: () {},
        applyTodos: _apply,
      );
      addTearDown(apple.dispose);
    }
  }

  void _apply({
    List<TodoItem> changed = const [],
    List<String> removed = const [],
  }) {
    for (final item in changed) {
      TodoStore.put(stores.settings, item);
      TodoStore.logCompletion(stores.settings, item);
    }
    for (final id in removed) {
      TodoStore.remove(stores.settings, id);
    }
  }

  final FakeHomeAssistant ha;
  final _Clock clock;
  final WeftStores stores;
  final Set<String> made = {};
  bool shares = false;
  int told = 0;
  late final HomeAssistantTodoSync sync;
  late final ReminderSync apple;

  List<TodoItem> get todos => TodoStore.read(stores.settings);
  Set<String> get titles => {for (final todo in todos) todo.title};
  TodoItem todo(String title) => todos.singleWhere((t) => t.title == title);
  int get points => TodoStore.readLog(stores.settings).length;

  void put(String id, String title, {DateTime? due, bool done = false}) {
    made.add(id);
    TodoStore.put(
      stores.settings,
      TodoItem(
        id: id,
        title: title,
        createdAt: clock(),
        due: due,
        done: done,
        doneAt: done ? clock() : null,
      ),
    );
  }

  void change(String id, {String? title, DateTime? due, bool? done}) {
    final item = todos.singleWhere((t) => t.id == id);
    final next = item.copyWith(
      title: title,
      due: due,
      done: done,
      doneAt: clock(),
      changedAt: clock(),
    );
    TodoStore.put(stores.settings, next);
    TodoStore.logCompletion(stores.settings, next);
  }

  void delete(String id) => TodoStore.remove(stores.settings, id);

  Future<void> connect([String entity = 'todo.household']) =>
      sync.connect(entity, 'Household');

  /// Runs until something missing or unknown has been waited out.
  Future<void> settle() async {
    await sync.run();
    clock.pass(const Duration(minutes: 3));
    await sync.run();
  }

  /// What device sync does: this device's shared rows onto [other].
  void shareWith(_Device other) {
    Map<String, String> shared(_Device d) => {
      for (final MapEntry(:key, :value) in d.stores.settings.all().entries)
        if (SyncPolicy.syncsSetting(key)) key: value,
    };
    final mine = shared(this);
    for (final key in shared(other).keys) {
      if (!mine.containsKey(key)) other.stores.settings.remove(key);
    }
    mine.forEach(other.stores.settings.setString);
  }
}

void main() {
  late _Clock clock;
  late FakeHomeAssistant ha;

  setUp(() {
    clock = _Clock();
    ha = FakeHomeAssistant();
  });

  _Device device({
    String seed = 'phone',
    String url = 'http://ha.invalid:8123',
    String token = 'fake-token',
    FakeICloud? cloud,
    WeftStores? stores,
  }) => _Device(
    ha,
    clock,
    seed: seed,
    url: url,
    token: token,
    cloud: cloud,
    stores: stores,
  );
  Map<String, Object?> item(String title, [String entity = 'todo.household']) =>
      ha.lists[entity]!.items.singleWhere((i) => i['summary'] == title);

  group('both ways', () {
    test('off until a list is chosen', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.run();
      expect(phone.sync.enabled, isFalse);
      expect(ha.touched, isEmpty);
      expect(ha.connections, 0);
    });

    test('sends title and day, and nothing about the chat', () async {
      final phone = device();
      TodoStore.put(
        phone.stores.settings,
        TodoItem(
          id: 's1',
          title: 'Send the photos',
          createdAt: clock(),
          due: DateTime(2026, 12, 24),
          chatId: '!nora:example.org',
          chatTitle: 'Nora Lind',
          fromAi: true,
          sources: [
            TodoSource(
              roomId: '!nora:example.org',
              eventId: r'$event',
              at: clock(),
            ),
          ],
        ),
      );
      await phone.connect();
      final (action, data) = ha.calls.single;
      expect(action, 'add_item');
      expect(data, {'item': 'Send the photos', 'due_date': '2026-12-24'});
    });

    test('new, done, changed and deleted go there', () async {
      final phone = device()
        ..put('a', 'Water the plants')
        ..put('b', 'Buy bulbs')
        ..put('c', 'Call the bank');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      phone
        ..change('a', done: true)
        ..change('b', title: 'Buy tulip bulbs', due: DateTime(2027, 1, 4))
        ..delete('c')
        ..put('d', 'Wrap the presents');
      await phone.sync.run();
      expect(ha.household.names, [
        'Water the plants',
        'Buy tulip bulbs',
        'Wrap the presents',
      ]);
      expect(item('Water the plants')['status'], 'completed');
      expect(item('Buy tulip bulbs')['due'], '2027-01-04');

      phone.change('a', done: false);
      await phone.sync.run();
      expect(item('Water the plants')['status'], 'needs_action');
      expect(phone.sync.problem, isNull);
    });

    test('new, done, changed, reopened and deleted come from there', () async {
      final phone = device()
        ..put('a', 'Water the plants', due: DateTime(2026, 12, 24))
        ..put('b', 'Buy bulbs')
        ..put('c', 'Call the bank');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      ha
        ..edit(item('Water the plants'), {'status': 'completed'})
        ..edit(item('Buy bulbs'), {
          'summary': 'Buy tulip bulbs',
          'due': '2027-01-01',
        })
        ..remove(item('Call the bank'))
        ..add('Pick up  the cake', due: '2026-12-30');
      await phone.sync.run();
      expect(phone.todo('Water the plants').done, isTrue);
      expect(phone.todo('Water the plants').doneAt, clock());
      expect(phone.todo('Buy tulip bulbs').due, DateTime(2027));
      expect(phone.todo('Pick up the cake').due, DateTime(2026, 12, 30));
      expect(phone.todos, hasLength(4), reason: 'not before it is certain');

      await phone.settle();
      expect(phone.titles, isNot(contains('Call the bank')));

      ha.edit(item('Water the plants'), {
        'status': 'needs_action',
        'due': null,
      });
      await phone.sync.run();
      expect(phone.todo('Water the plants').done, isFalse);
      expect(phone.todo('Water the plants').doneAt, isNull);
      expect(phone.todo('Water the plants').due, isNull);
    });

    test('a time and a note set there stay, also on another day', () async {
      final phone = device();
      ha.add(
        'See the dentist',
        due: '2026-12-30T15:30:00+01:00',
        note: 'Bring the card',
      );
      await phone.connect();
      final id = phone.todos.single.id;
      expect(phone.todos.single.due, DateTime(2026, 12, 30));
      expect(ha.calls, isEmpty);

      clock.pass(const Duration(minutes: 1));
      phone.change(id, due: DateTime(2027, 1, 4));
      await phone.sync.run();
      expect(item('See the dentist')['due'], '2027-01-04T15:30:00+01:00');
      expect(item('See the dentist')['description'], 'Bring the card');
    });

    test('settles: a second round writes nothing', () async {
      final phone = device()..put('a', 'Water', due: DateTime(2026, 12, 24));
      ha.add('Pick up the cake');
      await phone.connect();
      await phone.sync.run();
      ha.calls.clear();
      final rows = phone.stores.settings.all()
        ..remove(HomeAssistantTodoKeys.base);
      await phone.settle();
      expect(ha.calls, isEmpty);
      expect(
        phone.stores.settings.all()..remove(HomeAssistantTodoKeys.base),
        rows,
      );
    });

    test('never touches another list', () async {
      ha.add('A surprise', entity: 'todo.private');
      final phone = device()..put('a', 'Water the plants');
      await phone.connect();
      await phone.settle();
      expect(ha.touched, {'todo.household'});
      expect(phone.titles, {'Water the plants'});
    });
  });

  group('first connection', () {
    test('puts both sides together without copies or deletions', () async {
      ha
        ..add('Water the plants', due: '2026-12-24')
        ..add('Buy bulbs')
        ..add('Old news', done: true)
        ..add('Take out the bins');
      final phone = device()
        ..put('a', 'Water the plants', due: DateTime(2026, 12, 24))
        ..put('b', 'Buy bulbs', due: DateTime(2026, 12, 28))
        ..put('c', 'Finished long ago', done: true);
      await phone.connect();
      await phone.settle();
      expect(ha.household.names, [
        'Water the plants',
        'Buy bulbs',
        'Old news',
        'Take out the bins',
        'Buy bulbs',
      ], reason: 'the two about bulbs are for different days');
      expect(phone.titles, contains('Take out the bins'));
      expect(phone.titles, isNot(contains('Old news')));
      expect(phone.todos, hasLength(5));
      expect(ha.calls.where((c) => c.$1 != 'add_item'), isEmpty);
    });

    test('takes over what the one-way copy had put there', () async {
      final phone = device()
        ..put('a', 'Water the plants')
        ..put('b', 'Buy bulbs');
      phone.stores.settings.setBool(
        HomeAssistantTodoSync.oneWaySwitch,
        value: true,
      );
      ha
        ..add('Water the plants')
        ..add('Buy bulbs');
      await phone.connect();
      await phone.settle();
      expect(ha.household.items, hasLength(2));
      expect(phone.todos, hasLength(2));
      expect(
        phone.stores.settings.getBool(HomeAssistantTodoSync.oneWaySwitch),
        isFalse,
      );
    });
  });

  group('lists that can do less', () {
    test('without dates: they stay in Sennit, and nothing is lost', () async {
      ha.lists['todo.shop'] = FakeList('Shopping', features: kShoppingList);
      final phone = device()..put('a', 'Oats', due: DateTime(2026, 12, 24));
      await phone.connect('todo.shop');
      expect(item('Oats', 'todo.shop'), isNot(contains('due')));
      expect(phone.sync.features!.dates, isFalse);
      clock.pass(const Duration(minutes: 1));
      phone.change('a', due: DateTime(2026, 12, 26));
      ha.edit(item('Oats', 'todo.shop'), {'status': 'completed'});
      await phone.settle();
      expect(phone.todos.single.done, isTrue);
      expect(phone.todos.single.due, DateTime(2026, 12, 26));
      expect(phone.sync.problem, isNull);

      // The list learns dates: that it has none is not a change.
      ha.lists['todo.shop']!.features = kLocalTodo;
      await phone.settle();
      expect(phone.todos.single.due, DateTime(2026, 12, 26));
      expect(item('Oats', 'todo.shop')['due'], '2026-12-26');
    });

    test('that only take new ones: the rest stays, without copies', () async {
      ha.lists['todo.add'] = FakeList('Add only', features: 1);
      final phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk');
      await phone.connect('todo.add');
      clock.pass(const Duration(minutes: 1));
      phone
        ..change('a', done: true)
        ..delete('b');
      await phone.settle();
      await phone.settle();
      expect(ha.lists['todo.add']!.names, ['Oats', 'Milk']);
      expect(phone.todos.single.done, isTrue);
      expect(phone.sync.features!.complete, isFalse);
      expect(phone.sync.problem, isNull);
      expect(ha.calls, hasLength(2));
    });

    test('without ids: matched by name, never deleted or doubled', () async {
      ha.lists['todo.bare'] = FakeList('Bare', withIds: false);
      final phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk');
      await phone.connect('todo.bare');
      await phone.settle();
      final list = ha.lists['todo.bare']!;
      expect(list.names, ['Oats', 'Milk']);

      clock.pass(const Duration(minutes: 1));
      phone.change('a', title: 'Rolled oats');
      ha.edit(list.items[1], {'status': 'completed'});
      await phone.settle();
      expect(list.names, ['Rolled oats', 'Milk']);
      expect(phone.todos, hasLength(2));
      expect(phone.todo('Milk').done, isTrue);

      // Two of the same name cannot be told apart: left alone.
      ha
        ..add('Bread', entity: 'todo.bare')
        ..add('Bread', entity: 'todo.bare');
      await phone.settle();
      expect(phone.titles, {'Rolled oats', 'Milk'});
      phone.delete('a');
      await phone.settle();
      await phone.settle();
      expect(list.items, hasLength(4), reason: 'it cannot be deleted there');
      expect(phone.titles, {'Milk'}, reason: 'and does not come back');
      expect(phone.sync.problem, isNull);
    });

    test('ids that all change at once are matched again', () async {
      final phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk')
        ..put('c', 'Bread');
      await phone.connect();
      for (final (i, item) in ha.household.items.indexed) {
        item['uid'] = 'renewed-$i';
      }
      await phone.settle();
      expect(phone.sync.problem, isNull);
      expect({for (final t in phone.todos) t.id}, {'a', 'b', 'c'});
      expect(ha.household.items, hasLength(3));
    });

    test('that shorten a name do not get the to-do twice', () async {
      ha.household.shortens = 10;
      final phone = device()..put('a', 'Water all of the plants');
      await phone.connect();
      await phone.settle();
      await phone.settle();
      expect(ha.household.names, ['Water all']);
      expect(phone.todos.single.id, 'a');
    });

    test('that are slow to show a change do not undo it', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      ha.household.slow = true;
      clock.pass(const Duration(minutes: 1));
      phone
        ..change('a', done: true)
        ..put('b', 'Milk');
      await phone.sync.run();
      clock.pass(const Duration(seconds: 20));
      await phone.sync.run();
      await phone.sync.run();
      expect(phone.todo('Oats').done, isTrue);
      expect(ha.calls.where((c) => c.$1 == 'add_item'), hasLength(2));

      ha.household
        ..slow = false
        ..catchUp();
      await phone.settle();
      expect(phone.todo('Oats').done, isTrue);
      expect(ha.household.names, ['Oats', 'Milk']);
      expect(phone.todos, hasLength(2));
    });

    test('something else added just then is not taken for it', () async {
      final phone = device();
      await phone.connect();
      ha.household.slow = true;
      phone.put('a', 'Oats');
      await phone.sync.run();
      // Ours does not show yet; another one does.
      ha.household
        ..slow = false
        ..items.insert(0, {
          'summary': 'Bread',
          'uid': 'theirs',
          'status': 'needs_action',
        })
        ..catchUp();
      final ours = ha.household.items.removeLast();
      await phone.sync.run();
      expect(phone.titles, {'Oats', 'Bread'});
      ha.household.items.add(ours);
      await phone.settle();
      expect(phone.titles, {'Oats', 'Bread'});
      expect(phone.todos, hasLength(2));
      expect(ha.household.names, ['Bread', 'Oats']);
    });

    test('one refused entry does not hold up the others', () async {
      ha.household.refuses.add('Oats');
      final phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk');
      await phone.connect();
      expect(ha.household.names, ['Milk']);
      expect(phone.sync.problem, HomeAssistantTodoProblem.failed);
      ha.household.refuses.clear();
      await phone.sync.tryAgain();
      expect(ha.household.names, ['Milk', 'Oats']);
      expect(phone.sync.problem, isNull);
    });
  });

  group('an answer that is none costs no to-do', () {
    late _Device phone;
    setUp(() async {
      phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk')
        ..put('c', 'Bread');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
    });

    Future<void> keepsAll(HomeAssistantTodoProblem? problem) async {
      await phone.settle();
      await phone.settle();
      expect(phone.sync.problem, problem);
      expect(phone.todos, hasLength(3));
    }

    test('unavailable, which Home Assistant answers with nothing', () async {
      ha.household.unavailable = true;
      await keepsAll(HomeAssistantTodoProblem.notReady);
      ha.household.unavailable = false;
      await keepsAll(null);
      expect(ha.household.items, hasLength(3));
    });

    test('half of the items', () async {
      ha.household.partial = true;
      await keepsAll(null);
      expect(ha.household.items, hasLength(3));
    });

    test('the list removed', () async {
      ha.lists.remove('todo.household');
      await keepsAll(HomeAssistantTodoProblem.listGone);
    });

    test('offline, and back again', () async {
      ha
        ..offline = true
        ..drop();
      phone.put('d', 'Tea');
      await phone.settle();
      expect(phone.sync.problem, HomeAssistantTodoProblem.unreachable);
      ha.offline = false;
      await phone.sync.tryAgain();
      expect(phone.sync.problem, isNull);
      expect(ha.household.names, ['Oats', 'Milk', 'Bread', 'Tea']);
      expect(phone.todos, hasLength(4));
    });

    test('an expired token, which is not tried over and over', () async {
      ha
        ..token = 'renewed'
        ..drop();
      await phone.sync.run();
      expect(phone.sync.problem, HomeAssistantTodoProblem.refused);
      final tried = ha.signIns;
      phone.sync
        ..todosChanged()
        ..resumed();
      await pumpEventQueue();
      expect(ha.signIns, tried);
      expect(phone.todos, hasLength(3));
    });

    test('another server at another address', () async {
      final elsewhere = FakeHomeAssistant()
        ..add('Oats')
        ..add('Not mine');
      final moved = _Device(
        elsewhere,
        clock,
        url: 'http://other.invalid:8123',
        stores: phone.stores,
      );
      await moved.settle();
      expect(moved.sync.problem, HomeAssistantTodoProblem.otherServer);
      expect(moved.todos, hasLength(3));
      expect(elsewhere.calls, isEmpty);

      await moved.sync.useThisServer();
      await moved.settle();
      expect(moved.sync.problem, isNull);
      expect(moved.titles, {'Oats', 'Milk', 'Bread', 'Not mine'});
      expect(elsewhere.household.items, hasLength(4));
    });

    test('the same server at another address goes on', () async {
      final away = device(
        url: 'https://ha.invalid/house',
        stores: phone.stores,
      );
      await away.settle();
      expect(away.sync.problem, isNull);
      expect(away.sync.list!.url, 'https://ha.invalid/house');
      expect(ha.household.items, hasLength(3));
    });
  });

  group('many gone at once', () {
    late _Device phone;
    setUp(() async {
      phone = device();
      for (var i = 0; i < 6; i++) {
        phone.put('t$i', 'Task $i');
      }
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      ha.household.items.removeRange(0, 4);
      await phone.settle();
    });

    test('asks instead of deleting', () async {
      expect(phone.sync.problem, HomeAssistantTodoProblem.manyGone);
      expect(phone.sync.goneCount, 4);
      expect(phone.todos, hasLength(6));
      expect(ha.household.items, hasLength(2));
    });

    test('puts them back when told to', () async {
      await phone.sync.addAgain();
      await phone.settle();
      expect(phone.sync.problem, isNull);
      expect(phone.todos, hasLength(6));
      expect(ha.household.items, hasLength(6));
    });

    test('deletes them here when told to', () async {
      await phone.sync.removeGone();
      expect(phone.sync.problem, isNull);
      expect(phone.titles, {'Task 4', 'Task 5'});
    });
  });

  test('clearing the finished ones away there is not worth asking', () async {
    final phone = device();
    for (var i = 0; i < 6; i++) {
      phone.put('t$i', 'Task $i');
    }
    await phone.connect();
    for (final item in ha.household.items.take(4)) {
      item['status'] = 'completed';
    }
    await phone.sync.run();
    ha.household.items.removeWhere((i) => i['status'] == 'completed');
    await phone.settle();
    expect(phone.sync.problem, isNull);
    expect(phone.titles, {'Task 4', 'Task 5'});
    expect(phone.points, 4, reason: 'what was done stays counted');
  });

  group('conflicts', () {
    test('different parts changed on both sides both stay', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      phone.change('a', due: DateTime(2026, 12, 28));
      ha.edit(item('Oats'), {'status': 'completed'});
      await phone.sync.run();
      expect(phone.todos.single.done, isTrue);
      expect(item('Oats')['due'], '2026-12-28');
    });

    test('the later one wins when Home Assistant was seen to change', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      phone.change('a', title: 'Rolled oats');
      clock.pass(const Duration(minutes: 1));
      ha.edit(item('Oats'), {'summary': 'Oat milk'});
      await pumpEventQueue();
      await phone.sync.run();
      expect(phone.titles, {'Oat milk'});
      expect(ha.household.names, ['Oat milk']);
    });

    test("Sennit's wins when nobody knows which came first", () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      await phone.sync.paused();
      clock.pass(const Duration(hours: 1));
      ha.edit(item('Oats'), {'summary': 'Oat milk'});
      phone.change('a', title: 'Rolled oats');
      clock.pass(const Duration(hours: 1));
      phone.sync.resumed();
      await phone.sync.run();
      expect(phone.titles, {'Rolled oats'});
      expect(ha.household.names, ['Rolled oats']);
    });

    test('changed here and deleted there: it stays', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      clock.pass(const Duration(minutes: 1));
      ha.remove(item('Oats'));
      phone.change('a', title: 'Rolled oats');
      await phone.settle();
      await phone.settle();
      expect(phone.titles, {'Rolled oats'});
      expect(ha.household.names, ['Rolled oats']);
    });
  });

  group('several devices', () {
    late _Device phone;
    late _Device desk;
    setUp(() {
      phone = device()..shares = true;
      desk = device(seed: 'desk')..shares = true;
    });

    test('the device it was added on puts it there, the other waits', () async {
      await phone.connect();
      phone.shareWith(desk);
      await desk.sync.run();
      phone.put('a', 'Oats');
      phone.shareWith(desk);
      await desk.sync.run();
      expect(ha.household.items, isEmpty);
      await phone.sync.run();
      await desk.sync.run();
      phone.shareWith(desk);
      await desk.settle();
      expect(ha.household.names, ['Oats']);
      expect(desk.titles, {'Oats'});
    });

    test('the other steps in when that device does not come', () async {
      await phone.connect();
      phone.put('a', 'Oats');
      phone.shareWith(desk);
      await desk.settle();
      expect(ha.household.names, ['Oats']);
      desk.shareWith(phone);
      await phone.settle();
      expect(ha.household.names, ['Oats']);
      expect(phone.todos, hasLength(1));
    });

    test('both put it there at once: one takes its own back', () async {
      await phone.connect();
      phone.put('a', 'Oats');
      phone.shareWith(desk);
      desk.made.add('a');
      // The two at the same moment: neither sees the other's yet.
      await phone.sync.run();
      final first = {...item('Oats')};
      ha.household.items.clear();
      await desk.sync.run();
      ha.household.items.insert(0, first);
      expect(ha.household.items, hasLength(2));

      // One of the two links wins in device sync, for both.
      desk.shareWith(phone);
      await phone.settle();
      await desk.settle();
      expect(ha.household.items, hasLength(1));
      expect(phone.titles, {'Oats'});
      expect(desk.titles, {'Oats'});
      expect(phone.todos, hasLength(1));
      expect(desk.todos, hasLength(1));
    });

    test('both find a new item: one to-do', () async {
      await phone.connect();
      phone.shareWith(desk);
      ha.add('Pick up the cake');
      await phone.sync.run();
      await desk.sync.run();
      expect(desk.todos.single.id, phone.todos.single.id);
      phone.shareWith(desk);
      await desk.settle();
      expect(desk.todos, hasLength(1));
      expect(ha.household.items, hasLength(1));
    });

    test('an item seen before its to-do arrives does not stay twice', () async {
      await phone.connect();
      phone.shareWith(desk);
      phone.put('a', 'Oats');
      await phone.sync.run();
      // The desk reads Home Assistant before device sync brings "a".
      await desk.sync.run();
      expect(desk.todos.single.id, isNot('a'));
      ha.edit(item('Oats'), {'status': 'completed'});
      await desk.sync.run();
      expect(desk.points, 1);

      // Both rows meet.
      for (final MapEntry(:key, :value)
          in phone.stores.settings.all().entries) {
        if (SyncPolicy.syncsSetting(key)) {
          desk.stores.settings.setString(key, value);
        }
      }
      await desk.settle();
      expect(desk.todos.single.id, 'a');
      expect(desk.todos.single.done, isTrue);
      expect(desk.points, 1, reason: 'counted once');
      expect(ha.household.items, hasLength(1));
    });

    test('done there counts once, whoever sees it first', () async {
      phone.put('a', 'Oats');
      await phone.connect();
      phone.shareWith(desk);
      await desk.sync.run();
      ha.edit(item('Oats'), {'status': 'completed'});
      await phone.sync.run();
      clock.pass(const Duration(minutes: 1));
      await desk.sync.run();
      desk.shareWith(phone);
      expect(phone.points, 1);
      expect(desk.points, 1);
    });

    test('deleted there while a new device joins: not brought back', () async {
      phone.put('a', 'Oats');
      await phone.connect();
      await phone.sync.paused();
      ha.remove(item('Oats'));
      phone.shareWith(desk);
      await desk.settle();
      expect(desk.todos, isEmpty);
      expect(ha.household.items, isEmpty);
    });

    test('nor when Home Assistant first refuses what it wants', () async {
      phone.put('a', 'Oats');
      await phone.connect();
      await phone.sync.paused();
      ha.edit(item('Oats'), {'status': 'completed'});
      phone.shareWith(desk);
      desk.change('a', title: 'Rolled oats');
      ha.household.features = kLocalTodo & ~4;
      await desk.sync.run();
      expect(desk.todos.single.done, isTrue);
      expect(desk.titles, {'Rolled oats'});
      ha.household.features = kLocalTodo;
      await desk.settle();
      expect(ha.household.names, ['Rolled oats']);
      expect(ha.household.items.single['status'], 'completed');
    });

    test('a tick made there is not undone by a device that joins', () async {
      phone.put('a', 'Oats');
      await phone.connect();
      await phone.sync.paused();
      ha.edit(item('Oats'), {'status': 'completed'});
      phone.shareWith(desk);
      await desk.sync.run();
      expect(desk.todos.single.done, isTrue);
      expect(item('Oats')['status'], 'completed');
    });

    test('switching off with removal does not delete on the other', () async {
      phone
        ..put('a', 'Oats')
        ..put('b', 'Milk');
      await phone.connect();
      phone.shareWith(desk);
      await desk.sync.run();
      await phone.sync.disconnect(removeOurs: true);
      expect(ha.household.items, isEmpty);
      await desk.sync.run();
      phone.shareWith(desk);
      await desk.settle();
      expect(desk.sync.enabled, isFalse);
      expect(desk.todos, hasLength(2));
    });
  });

  group('switching off', () {
    test('keeps by default, and on again doubles nothing', () async {
      final phone = device()..put('a', 'Oats');
      ha.add('Take out the bins');
      await phone.connect();
      await phone.sync.disconnect(removeOurs: false);
      expect(ha.household.items, hasLength(2));
      expect(phone.todos, hasLength(2));
      await pumpEventQueue();
      expect(ha.connections, 0);
      expect(
        phone.stores.settings.all().keys.where(
          (k) => k.startsWith('todo.ha_link.') || k.startsWith('ha_todo.'),
        ),
        isEmpty,
      );
      await phone.connect();
      await phone.settle();
      expect(ha.household.items, hasLength(2));
      expect(phone.todos, hasLength(2));
    });

    test("removes only what Sennit put there, never the user's own", () async {
      ha
        ..add('Take out the bins')
        ..add('Milk');
      final phone = device()
        ..put('a', 'Oats')
        ..put('b', 'Milk');
      await phone.connect();
      await phone.sync.disconnect(removeOurs: true);
      expect(ha.household.names, ['Take out the bins', 'Milk']);
      expect(phone.todos, hasLength(3));
    });

    test('a removal cut short is finished later', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      ha
        ..offline = true
        ..drop();
      await phone.sync.disconnect(removeOurs: true);
      expect(phone.sync.enabled, isFalse);
      expect(phone.sync.problem, HomeAssistantTodoProblem.unreachable);
      ha.offline = false;
      await phone.sync.tryAgain();
      expect(phone.sync.problem, isNull);
      expect(ha.household.items, isEmpty);
      expect(phone.todos, hasLength(1));
    });

    test(
      'a removal cut short is dropped when the list is used again',
      () async {
        final phone = device()..put('a', 'Oats');
        await phone.connect();
        ha
          ..offline = true
          ..drop();
        await phone.sync.disconnect(removeOurs: true);
        ha.offline = false;
        await phone.connect();
        await phone.settle();
        expect(ha.household.names, ['Oats']);
        expect(phone.titles, {'Oats'});
        expect(phone.sync.problem, isNull);
      },
    );

    test('two removals cut short are both finished', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      await phone.sync.useList('todo.private', 'Private', removeOurs: false);
      await phone.settle();
      await phone.sync.useList(
        'todo.household',
        'Household',
        removeOurs: false,
      );
      phone.put('b', 'Milk');
      await phone.settle();
      expect(ha.household.names, contains('Milk'));
      ha
        ..offline = true
        ..drop();
      await phone.sync.useList('todo.private', 'Private', removeOurs: true);
      await phone.sync.disconnect(removeOurs: true);
      ha.offline = false;
      await phone.sync.tryAgain();
      expect(ha.household.names, isNot(contains('Milk')));
      expect(phone.stores.settings.getJson('ha_todo.clearing'), isNull);
      expect(phone.titles, {'Oats', 'Milk'});
    });

    test('another list: the first keeps or loses, the second fills', () async {
      final phone = device()..put('a', 'Oats');
      ha.add('A surprise', entity: 'todo.private');
      await phone.connect();
      await phone.sync.useList('todo.private', 'Private', removeOurs: true);
      await phone.settle();
      expect(ha.household.items, isEmpty);
      expect(ha.lists['todo.private']!.names, ['A surprise', 'Oats']);
      expect(phone.titles, {'Oats', 'A surprise'});
    });
  });

  group('together with Apple Reminders', () {
    test('a change goes through once and comes to rest', () async {
      final cloud = FakeICloud()..now = clock.call;
      final phone = device(cloud: cloud)..put('a', 'Oats');
      Future<void> rounds() async {
        for (var i = 0; i < 3; i++) {
          await phone.sync.run();
          await phone.apple.run();
          clock.pass(const Duration(minutes: 1));
        }
      }

      cloud.lists['l'] = 'Sennit';
      cloud.add('l', 'Milk');
      ha
        ..add('Milk')
        ..add('Bread');
      await phone.connect();
      await phone.apple.enable();
      await rounds();
      expect(phone.titles, {'Oats', 'Milk', 'Bread'});
      expect(phone.todos, hasLength(3));
      expect(ha.household.items, hasLength(3));
      expect(cloud.of('Sennit'), hasLength(3));

      ha.edit(item('Bread'), {'status': 'completed', 'summary': 'Rye bread'});
      cloud
        ..edit(
          cloud.of('Sennit').singleWhere((r) => r.title == 'Oats').id,
          title: 'Rolled oats',
        )
        ..add('l', 'Tea');
      await rounds();
      expect(phone.titles, {'Rolled oats', 'Milk', 'Rye bread', 'Tea'});
      expect({...ha.household.names}, phone.titles);
      expect({for (final r in cloud.of('Sennit')) r.title}, phone.titles);
      expect(
        cloud.of('Sennit').singleWhere((r) => r.title == 'Rye bread').done,
        isTrue,
      );
      expect(phone.points, 1);

      ha.calls.clear();
      final api = phone.apple.api as FakeAppleReminders;
      api.writes.clear();
      await rounds();
      expect(ha.calls, isEmpty);
      expect(api.writes, isEmpty);
    });

    test('the same thing typed into both, Home Assistant first', () async {
      final cloud = FakeICloud()..now = clock.call;
      cloud.lists['l'] = 'Sennit';
      cloud.add('l', 'Milk', due: DateTime(2026, 12, 24));
      ha.add('Milk', due: '2026-12-24');
      final phone = device(cloud: cloud);
      await phone.connect();
      await phone.apple.enable();
      expect(phone.todos, hasLength(1));
      expect(cloud.of('Sennit').single.todoId, phone.todos.single.id);
      expect(phone.apple.api, isA<AppleReminders>());
    });
  });

  group('the connection', () {
    test('is told about changes, and closed while out of sight', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      expect(ha.connections, 1);
      phone.put('b', 'Milk');
      await phone.sync.paused();
      await pumpEventQueue();
      expect(ha.household.names, ['Oats', 'Milk'], reason: 'sent before');
      expect(ha.connections, 0);
      phone.sync.resumed();
      await phone.sync.run();
      expect(ha.connections, 1);
    });

    test('other settings are no reason to ask', () async {
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      await phone.sync.run();
      final quick = HomeAssistantTodoSync(
        api: ha.forDevice(now: clock.call),
        settings: phone.stores.settings,
        now: clock.call,
        settle: Duration.zero,
        onChanged: () {},
        madeHere: (_) => true,
        otherDevices: () => false,
        applyTodos: phone._apply,
      );
      addTearDown(quick.dispose);
      await quick.run();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final before = ha.requests;
      phone.stores.settings.setString('appearance.design', 'clean');
      quick.todosChanged();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ha.requests, before);

      phone.change('a', done: true);
      quick.todosChanged();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ha.requests, greaterThan(before));
      expect(item('Oats')['status'], 'completed');
    });

    test('an older Home Assistant is looked at instead', () async {
      ha.old = true;
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      ha.edit(item('Oats'), {'status': 'completed'});
      await phone.sync.run();
      expect(phone.todos.single.done, isTrue);
      expect(phone.sync.problem, isNull);
    });

    test('a change there arrives within moments', () async {
      final watching = ha.forDevice();
      addTearDown(watching.close);
      var changes = 0;
      var closed = 0;
      Future<bool> watch() => watching.watch(
        'todo.household',
        onChange: () => changes++,
        onClosed: (_) => closed++,
      );
      expect(await watch(), isTrue);
      expect(changes, 0);
      ha.add('Oats');
      await pumpEventQueue();
      expect(changes, 1);
      expect(await watch(), isTrue);
      expect(ha.connections, 1, reason: 'the same one');
      ha.drop();
      await pumpEventQueue();
      expect(closed, 1);
      watching.close();
      await pumpEventQueue();
      expect(closed, 1);
    });

    test('its address, with a path and with https', () {
      Uri address(String base) =>
          HomeAssistantSocket.addressFor(Uri.parse(base));
      expect('${address('http://h:8123')}', 'ws://h:8123/api/websocket');
      expect('${address('https://h/ha/')}', 'wss://h/ha/api/websocket');
    });

    test('says nothing in the log about to-dos, addresses or tokens', () async {
      final lines = <String?>[];
      final before = debugPrint;
      debugPrint = (line, {wrapWidth}) => lines.add(line);
      addTearDown(() => debugPrint = before);
      ha.household.refuses.add('Oats');
      final phone = device()..put('a', 'Oats');
      await phone.connect();
      ha
        ..offline = true
        ..drop();
      await phone.sync.run();
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, isNot(matches('Oats|invalid|token|household')));
      }
    });
  });

  test('what is shared, what stays here and what a backup leaves out', () {
    for (final key in HomeAssistantTodoKeys.local) {
      expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
      expect(kSettingsExcludedFromBackup, contains(key));
    }
    expect(SyncPolicy.syncsSetting(HomeAssistantTodoKeys.list), isTrue);
    expect(
      SyncPolicy.syncsSetting('${HomeAssistantTodoKeys.linkPrefix}a'),
      isTrue,
    );
    expect(
      importedHomeAssistantId('todo.a', 'u'),
      isNot(importedHomeAssistantId('todo.b', 'u')),
    );
    expect(const HomeAssistantItem(title: 'x', due: 'soon').day, isNull);
  });

  test('priorities and places stay in Sennit, and cost no write', () async {
    final clock = _Clock();
    final ha = FakeHomeAssistant();
    final phone = _Device(ha, clock)
      ..put('a', 'Water the plants')
      ..put('b', 'Buy bulbs');
    await phone.connect();
    await phone.settle();
    ha.calls.clear();
    for (final item in phone.todos) {
      TodoStore.put(
        phone.stores.settings,
        item.copyWith(
          marks: TodoMarks(
            level: TodoImportance.high,
            levelAt: clock(),
            place: item.id == 'a' ? '9' : '1',
          ),
        ),
      );
    }
    await phone.settle();
    expect(ha.calls, isEmpty);
    expect(
      phone.todos.map((t) => t.marks.level),
      everyElement(TodoImportance.high),
    );
  });
}
