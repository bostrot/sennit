/// The to-do list in Apple Reminders, without EventKit: devices with their
/// own store, one iCloud between them, and device sync played by copying the
/// rows it would copy.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/apple_reminders_providers.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/todo/reminders/apple_reminders.dart';
import 'package:weft/services/todo/sync/todo_plan.dart';
import 'package:weft/services/todo/reminders/reminder_sync.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart' show kSettingsExcludedFromBackup;
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/fake_apple_reminders.dart';
import 'support/golden_harness.dart';

/// The time every device agrees on.
class _Clock {
  DateTime time = DateTime(2026, 12, 23, 10);

  DateTime call() => time;

  void pass(Duration by) => time = time.add(by);
}

class _Device {
  _Device(FakeICloud cloud, this.clock)
    : api = FakeAppleReminders(cloud: cloud) {
    sync = ReminderSync(
      api: api,
      settings: stores.settings,
      now: clock.call,
      onChanged: () {},
      applyTodos: ({changed = const [], removed = const []}) {
        for (final item in changed) {
          TodoStore.put(stores.settings, item);
        }
        for (final id in removed) {
          TodoStore.remove(stores.settings, id);
        }
      },
    );
    addTearDown(sync.dispose);
  }

  final _Clock clock;
  final WeftStores stores = WeftStores.inMemory();
  final FakeAppleReminders api;
  late final ReminderSync sync;

  List<TodoItem> get todos => TodoStore.read(stores.settings);
  TodoItem todo(String title) => todos.singleWhere((t) => t.title == title);

  TodoItem put(String id, String title, {DateTime? due, bool done = false}) {
    final item = TodoItem(
      id: id,
      title: title,
      createdAt: clock(),
      due: due,
      done: done,
      doneAt: done ? clock() : null,
    );
    TodoStore.put(stores.settings, item);
    return item;
  }

  void change(String id, {String? title, DateTime? due, bool? done}) {
    final item = todos.singleWhere((t) => t.id == id);
    TodoStore.put(
      stores.settings,
      item.copyWith(
        title: title,
        due: due,
        done: done,
        doneAt: clock(),
        changedAt: clock(),
      ),
    );
  }

  void delete(String id) => TodoStore.remove(stores.settings, id);

  /// Runs until a missing reminder or an unknown link has been waited out.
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
  final en = lookupAppL10n(const Locale('en'));
  late _Clock clock;
  late FakeICloud cloud;

  setUp(() {
    clock = _Clock();
    cloud = FakeICloud()..now = clock.call;
  });

  _Device device() => _Device(cloud, clock);
  List<String> titles() => [for (final r in cloud.of('Sennit')) r.title];

  group('one device', () {
    test('asks for access only when switched on', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.run();
      expect(phone.api.requests, 0);
      expect(phone.sync.enabled, isFalse);

      expect(await phone.sync.enable(), isTrue);
      expect(phone.api.requests, 1);
      expect(titles(), ['Water the plants']);
    });

    test('a refusal leaves everything as it was and says so', () async {
      final phone = device()..put('a', 'Water the plants');
      phone.api.answer = RemindersAccess.denied;
      expect(await phone.sync.enable(), isFalse);
      expect(phone.sync.enabled, isFalse);
      expect(phone.sync.problem, ReminderProblem.noAccess);
      expect(phone.todos, hasLength(1));

      // Allowed in the system settings afterwards.
      phone.api.accessNow = RemindersAccess.full;
      await phone.sync.run();
      expect(phone.sync.problem, isNull);
    });

    test('access withdrawn pauses, and goes on when it is back', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      phone.api.accessNow = RemindersAccess.denied;
      phone.put('b', 'Buy bulbs');
      await phone.settle();
      expect(phone.sync.problem, ReminderProblem.noAccess);
      expect(phone.todos, hasLength(2));

      phone.api.accessNow = RemindersAccess.full;
      await phone.sync.run();
      expect(phone.sync.problem, isNull);
      expect(titles(), ['Water the plants', 'Buy bulbs']);
    });

    test('writes title, day and link, and nothing about the chat', () async {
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
      await phone.sync.enable();
      final sent = phone.api.writes.single.toMap();
      expect(sent, {
        'op': 'create',
        'title': 'Send the photos',
        'due': '2026-12-24',
        'link': 'weft://todo/s1',
      });
    });

    test('done, changed and deleted go to Reminders', () async {
      final phone = device()
        ..put('a', 'Water the plants')
        ..put('b', 'Buy bulbs')
        ..put('c', 'Call the bank');
      await phone.sync.enable();
      clock.pass(const Duration(minutes: 1));
      phone
        ..change('a', done: true)
        ..change('b', title: 'Buy tulip bulbs', due: DateTime(2027, 1, 4))
        ..delete('c');
      await phone.sync.run();
      final list = cloud.of('Sennit');
      expect(list, hasLength(2));
      expect(list[0].done, isTrue);
      expect(list[1].title, 'Buy tulip bulbs');
      expect(list[1].due, DateTime(2027, 1, 4));
      expect(phone.todos, hasLength(2));
    });

    test('done, changed and deleted come from Reminders', () async {
      final phone = device()
        ..put('a', 'Water the plants', due: DateTime(2026, 12, 24))
        ..put('b', 'Buy bulbs')
        ..put('c', 'Call the bank');
      await phone.sync.enable();
      clock.pass(const Duration(minutes: 1));
      final [a, b, c] = [...cloud.of('Sennit')];
      final ticked = clock();
      cloud
        ..edit(a.id, done: true)
        ..edit(
          b.id,
          title: 'Buy tulip bulbs',
          due: DateTime(2027),
          setDue: true,
        )
        ..remove(c.id);
      await phone.sync.run();
      expect(phone.todo('Water the plants').done, isTrue);
      expect(phone.todo('Water the plants').doneAt, ticked);
      expect(phone.todo('Buy tulip bulbs').due, DateTime(2027));
      expect(phone.todos, hasLength(3), reason: 'not before it is certain');

      clock.pass(const Duration(seconds: 31));
      await phone.sync.run();
      expect(phone.todos, hasLength(2));
      expect(cloud.of('Sennit'), hasLength(2));
    });

    test('unticked again and the date taken away', () async {
      final phone = device()
        ..put('a', 'Water the plants', due: DateTime(2026, 12, 24));
      await phone.sync.enable();
      final id = cloud.of('Sennit').single.id;
      cloud.edit(id, done: true);
      await phone.sync.run();
      cloud.edit(id, done: false, setDue: true);
      await phone.sync.run();
      expect(phone.todos.single.done, isFalse);
      expect(phone.todos.single.doneAt, isNull);
      expect(phone.todos.single.due, isNull);
    });

    test('a reminder added by hand becomes a to-do, once', () async {
      final phone = device();
      await phone.sync.enable();
      cloud.add(
        cloud.idOf('Sennit')!,
        'Pick up  the cake',
        due: DateTime(2026, 12, 30),
      );
      await phone.sync.run();
      await phone.settle();
      expect(phone.todos.single.title, 'Pick up the cake');
      expect(phone.todos.single.due, DateTime(2026, 12, 30));
      expect(cloud.of('Sennit').single.todoId, phone.todos.single.id);

      phone.delete(phone.todos.single.id);
      await phone.settle();
      expect(cloud.of('Sennit'), isEmpty);
      expect(phone.todos, isEmpty);
    });

    test("another app's link stays on a reminder added by hand", () async {
      final phone = device();
      await phone.sync.enable();
      phone.api.writes.clear();
      cloud.add(cloud.idOf('Sennit')!, 'Read the article', linkable: false);
      await phone.settle();
      expect(phone.todos.single.title, 'Read the article');
      expect(phone.api.writes, isEmpty);
    });

    test('repeating, finished and still untitled ones stay out', () async {
      final phone = device();
      await phone.sync.enable();
      final list = cloud.idOf('Sennit')!;
      cloud
        ..add(list, 'Take out the bins', repeating: true)
        ..add(list, 'Old news', done: true)
        ..add(list, '');
      await phone.settle();
      expect(phone.todos, isEmpty);
      expect(cloud.of('Sennit'), hasLength(3));
    });

    test('what was done before is not added', () async {
      final phone = device()
        ..put('a', 'Water the plants', done: true)
        ..put('b', 'Buy bulbs');
      await phone.sync.enable();
      expect(titles(), ['Buy bulbs']);
    });

    test('settles: a second round writes nothing', () async {
      final phone = device()
        ..put('a', 'Water the plants', due: DateTime(2026, 12, 24))
        ..put('b', 'Buy bulbs');
      await phone.sync.enable();
      cloud.add(cloud.idOf('Sennit')!, 'Pick up the cake');
      await phone.sync.run();
      phone.api.writes.clear();
      final rows = phone.stores.settings.all();
      await phone.sync.run();
      await phone.sync.run();
      expect(phone.api.writes, isEmpty);
      expect(
        {...phone.stores.settings.all()}..remove(ReminderKeys.links),
        rows..remove(ReminderKeys.links),
      );
    });

    test('never reads or writes another list', () async {
      cloud.add('private', 'A surprise');
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      await phone.settle();
      expect(cloud.touched, {cloud.idOf('Sennit')});
      expect(cloud.of('Private').single.title, 'A surprise');
      expect(phone.todos, hasLength(1));
    });

    test('a refused change is tried again without doubling', () async {
      final phone = device();
      await phone.sync.enable();
      cloud.add(cloud.idOf('Sennit')!, 'Pick up the cake');
      phone
        ..put('a', 'Water the plants')
        ..api.refuse = true;
      await phone.sync.run();
      expect(phone.sync.problem, ReminderProblem.failed);
      expect(phone.todos, hasLength(2));

      phone.api.refuse = false;
      await phone.settle();
      expect(phone.sync.problem, isNull);
      expect(phone.todos, hasLength(2));
      expect(titles(), ['Pick up the cake', 'Water the plants']);
    });
  });

  group('conflicts', () {
    test('the latest change wins, either way', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      final id = cloud.of('Sennit').single.id;

      clock.pass(const Duration(minutes: 1));
      phone.change('a', title: 'Water the ferns');
      clock.pass(const Duration(minutes: 1));
      cloud.edit(id, title: 'Water the cactus');
      await phone.sync.run();
      expect(phone.todos.single.title, 'Water the cactus');

      clock.pass(const Duration(minutes: 1));
      cloud.edit(id, title: 'Water the lawn');
      clock.pass(const Duration(minutes: 1));
      phone.change('a', title: 'Water the hedge');
      await phone.sync.run();
      expect(titles(), ['Water the hedge']);
      expect(phone.todos.single.title, 'Water the hedge');
    });

    test('changes to different parts both stay', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      clock.pass(const Duration(minutes: 1));
      phone.change('a', due: DateTime(2026, 12, 28));
      clock.pass(const Duration(minutes: 1));
      cloud.edit(cloud.of('Sennit').single.id, done: true);
      await phone.sync.run();
      expect(phone.todos.single.done, isTrue);
      expect(phone.todos.single.due, DateTime(2026, 12, 28));
      expect(cloud.of('Sennit').single.due, DateTime(2026, 12, 28));
    });
  });

  group('several devices', () {
    test('share one list, with or without device sync', () async {
      final phone = device()..put('a', 'Water the plants');
      final mac = device();
      phone.shareWith(mac);
      await phone.sync.enable();
      await mac.sync.enable();
      expect(cloud.lists.values.where((t) => t == 'Sennit'), hasLength(1));
      expect(titles(), ['Water the plants']);

      final other = device();
      await other.sync.enable();
      await other.settle();
      expect(other.todos.single.id, 'a');
      expect(titles(), ['Water the plants']);
    });

    test('written by both before iCloud met: one is kept', () async {
      final phone = device()..put('a', 'Water the plants');
      final mac = device();
      phone.shareWith(mac);
      await phone.sync.enable();
      await mac.sync.enable();
      // The second device's copy, arriving late.
      final late = cloud.add(
        cloud.idOf('Sennit')!,
        'Water the plants',
        todoId: 'a',
      );
      clock.pass(const Duration(minutes: 1));
      cloud.edit(late.id, done: true);
      await phone.sync.run();
      await mac.sync.run();
      expect(cloud.of('Sennit'), hasLength(1));
      expect(cloud.of('Sennit').single.id, isNot(late.id));
      expect(cloud.of('Sennit').single.done, isTrue);
      expect(phone.todos.single.done, isTrue);
      expect(mac.todos.single.done, isTrue);
    });

    test('both find a reminder added by hand: one to-do', () async {
      final phone = device();
      final mac = device();
      await phone.sync.enable();
      await mac.sync.enable();
      final reminder = cloud.add(cloud.idOf('Sennit')!, 'Pick up the cake');
      final plans = [
        for (final _ in [phone, mac])
          planList(todos: const [], entries: [reminder], links: const {}),
      ];
      expect(
        plans[0].putTodos.single.toJson(),
        plans[1].putTodos.single.toJson(),
        reason: 'the same row, so device sync has nothing to settle',
      );
      await phone.sync.run();
      await mac.sync.run();
      expect(mac.todos.single.id, phone.todos.single.id);
      expect(cloud.of('Sennit'), hasLength(1));
    });

    test('deleted on one, still in iCloud: not brought back', () async {
      final phone = device()..put('a', 'Water the plants');
      final mac = device();
      phone.shareWith(mac);
      await phone.sync.enable();
      await mac.sync.enable();
      phone.delete('a');
      phone.shareWith(mac);
      await mac.sync.run();
      await phone.sync.run();
      expect(cloud.of('Sennit'), isEmpty);
      expect(mac.todos, isEmpty);
    });

    test('an unknown link waits for device sync and its chat', () async {
      final phone = device()..put('a', 'Water the plants');
      final mac = device();
      await phone.sync.enable();
      await mac.sync.enable();
      await mac.sync.run();
      expect(mac.todos, isEmpty);
      phone.shareWith(mac);
      await mac.settle();
      expect(mac.todos.single.toJson(), phone.todos.single.toJson());
    });
  });

  group('when the list goes away', () {
    Future<_Device> withThree() async {
      final phone = device()
        ..put('a', 'Water the plants')
        ..put('b', 'Buy bulbs')
        ..put('c', 'Call the bank');
      await phone.sync.enable();
      return phone;
    }

    test('a deleted list costs no to-do', () async {
      final phone = await withThree();
      cloud.lists.remove(cloud.idOf('Sennit'));
      await phone.settle();
      expect(phone.sync.problem, ReminderProblem.listGone);
      expect(phone.todos, hasLength(3));
    });

    test('nor does one emptied at once, which can be filled again', () async {
      final phone = await withThree();
      cloud.of('Sennit').clear();
      await phone.settle();
      expect(phone.sync.problem, ReminderProblem.emptied);
      expect(phone.todos, hasLength(3));
      expect(cloud.of('Sennit'), isEmpty);

      await phone.sync.addAgain();
      expect(phone.sync.problem, isNull);
      expect(titles(), unorderedEquals(phone.todos.map((t) => t.title)));
    });

    test('what looked gone before the app slept is looked at afresh', () async {
      final phone = await withThree();
      cloud.remove(cloud.of('Sennit').first.id);
      await phone.sync.run();
      clock.pass(const Duration(hours: 8));
      phone.sync.resumed();
      await phone.sync.run();
      expect(phone.todos, hasLength(3));
      clock.pass(const Duration(minutes: 1));
      await phone.sync.run();
      expect(phone.todos, hasLength(2));
    });

    test('a list with a new id is found by its name', () async {
      final phone = await withThree();
      final id = cloud.idOf('Sennit')!;
      cloud.lists['renewed'] = cloud.lists.remove(id)!;
      cloud.stored['renewed'] = cloud.stored.remove(id)!;
      await phone.settle();
      expect(phone.sync.problem, isNull);
      expect(phone.sync.list!.id, 'renewed');
      expect(cloud.of('Sennit'), hasLength(3));
    });
  });

  group('switching off', () {
    test('keeping leaves the reminders, and on again doubles none', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      await phone.sync.disable(removeReminders: false);
      expect(titles(), ['Water the plants']);
      clock.pass(const Duration(days: 1));
      phone.change('a', title: 'Water the ferns');
      await phone.sync.run();
      expect(titles(), ['Water the plants']);

      await phone.sync.enable();
      expect(titles(), ['Water the ferns']);
    });

    test('removing takes the reminders and stops the other devices', () async {
      final phone = device()
        ..put('a', 'Water the plants')
        ..put('b', 'Buy bulbs');
      final mac = device();
      phone.shareWith(mac);
      await phone.sync.enable();
      await mac.sync.enable();
      await phone.sync.disable(removeReminders: true);
      expect(cloud.idOf('Sennit'), isNull);
      expect(phone.todos, hasLength(2));

      phone.shareWith(mac);
      await mac.settle();
      expect(mac.sync.enabled, isFalse);
      expect(mac.todos, hasLength(2));

      await mac.sync.enable();
      expect(mac.sync.enabled, isTrue);
      expect(cloud.of('Sennit'), hasLength(2));
    });

    test("removing leaves what is not Sennit's in the user's list", () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      cloud.add('private', 'Take out the bins', repeating: true);
      final lists = await phone.api.lists();
      await phone.sync.useList(
        lists.singleWhere((l) => l.title == 'Private'),
        removeReminders: true,
      );
      expect(cloud.idOf('Sennit'), isNull);
      expect(cloud.of('Private'), hasLength(2));

      await phone.sync.disable(removeReminders: true);
      expect(cloud.of('Private').single.title, 'Take out the bins');
      expect(cloud.lists, contains('private'));
    });
  });

  group('priority', () {
    void set(_Device device, String id, TodoImportance? level) {
      final item = device.todos.singleWhere((t) => t.id == id);
      TodoStore.put(
        device.stores.settings,
        item.copyWith(marks: item.marks.withLevel(level, at: clock())),
      );
    }

    ListEntry only() => cloud.of('Sennit').single;

    test('one set by hand goes both ways, and back to none', () async {
      final phone = device()..put('a', 'Water the plants');
      set(phone, 'a', TodoImportance.high);
      await phone.sync.enable();
      expect(only().level, TodoImportance.high);
      expect(phone.api.writes.single.toMap()['priority'], 1);

      clock.pass(const Duration(minutes: 1));
      set(phone, 'a', TodoImportance.low);
      await phone.settle();
      expect(only().level, TodoImportance.low);

      cloud.edit(only().id, level: TodoImportance.high, setLevel: true);
      await phone.settle();
      expect(phone.todos.single.marks.level, TodoImportance.high);

      // None in Reminders is "automatic" in Sennit.
      cloud.edit(only().id, setLevel: true);
      await phone.settle();
      expect(phone.todos.single.marks.level, isNull);

      phone.api.writes.clear();
      await phone.settle();
      expect(phone.api.writes, isEmpty);
    });

    test('one set there, or another day, ends the place in Sennit', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      const pin = TodoPin(key: '5', level: TodoImportance.low);
      void drag() {
        final item = phone.todos.single;
        TodoStore.put(
          phone.stores.settings,
          item.copyWith(marks: item.marks.withPin(pin)),
        );
      }

      drag();
      cloud.edit(only().id, title: 'Water the garden');
      await phone.settle();
      expect(phone.todos.single.title, 'Water the garden');
      expect(phone.todos.single.marks.pin, pin);

      cloud.edit(only().id, level: TodoImportance.high, setLevel: true);
      await phone.settle();
      expect(phone.todos.single.marks.level, TodoImportance.high);
      expect(phone.todos.single.marks.pin, isNull);

      drag();
      cloud.edit(only().id, due: DateTime(2026, 12, 24), setDue: true);
      await phone.settle();
      expect(phone.todos.single.due, DateTime(2026, 12, 24));
      expect(phone.todos.single.marks.pin, isNull);
    });

    test('one Sennit worked out stays in Sennit', () async {
      final phone = device()
        ..put('a', 'Urgent: water the plants', due: DateTime(2026, 12, 20));
      await phone.sync.enable();
      expect(phone.api.writes.single.toMap(), isNot(contains('priority')));
      expect(phone.todos.single.marks.level, isNull);
    });

    test('changed on both sides: the later one', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      await phone.settle();
      set(phone, 'a', TodoImportance.high);
      clock.pass(const Duration(minutes: 1));
      cloud.edit(only().id, level: TodoImportance.low, setLevel: true);
      await phone.settle();
      expect(phone.todos.single.marks.level, TodoImportance.low);
      expect(only().level, TodoImportance.low);
    });

    test('a list linked before this keeps what either side has', () async {
      final phone = device()..put('a', 'Water the plants');
      await phone.sync.enable();
      await phone.settle();
      // The links as that build kept them, and a priority it did not see.
      final links = phone.stores.settings.getJson(ReminderKeys.links)!;
      phone.stores.settings.setJson(
        ReminderKeys.links,
        jsonDecode(
              jsonEncode(links).replaceAll(RegExp(',"level":"[a-z]*"'), ''),
            )
            as Map<String, Object?>,
      );
      cloud.edit(only().id, level: TodoImportance.high, setLevel: true);
      await phone.settle();
      expect(phone.todos.single.marks.level, TodoImportance.high);
      expect(only().level, TodoImportance.high);
    });

    test('a reminder added by hand brings its own', () async {
      final phone = device();
      await phone.sync.enable();
      cloud.add(cloud.idOf('Sennit')!, 'Buy bulbs', level: TodoImportance.low);
      await phone.settle();
      expect(phone.todo('Buy bulbs').marks.level, TodoImportance.low);
    });

    test("Apple's numbers", () {
      expect(
        [for (var p = 0; p <= 9; p++) levelFromReminder(p)],
        [
          null,
          for (var p = 1; p <= 4; p++) TodoImportance.high,
          TodoImportance.normal,
          for (var p = 6; p <= 9; p++) TodoImportance.low,
        ],
      );
      for (final level in [null, ...TodoImportance.values]) {
        expect(levelFromReminder(reminderPriority(level)), level);
      }
      expect(levelFromReminder('1'), isNull);
    });
  });

  test('two copies made by hand are two to-dos', () {
    ListEntry copy(String id, String title) => ListEntry(
      id: id,
      externalId: id,
      title: title,
      createdAt: clock().add(Duration(minutes: id == 'x' ? 0 : 1)),
      modifiedAt: clock(),
      todoId: 'a',
    );
    final plan = planList(
      todos: [TodoItem(id: 'a', title: 'Water', createdAt: clock())],
      entries: [copy('y', 'Feed the cat'), copy('x', 'Water')],
      links: const {'a': EntryLink(title: 'Water')},
    );
    expect(plan.putTodos.single.title, 'Feed the cat');
    expect(plan.putTodos.single.id, importedTodoId('y'));
    final write = plan.writes.single as UpdateEntry;
    expect((write.id, write.linkTo), ('y', importedTodoId('y')));
  });

  test('a row from a newer build is left alone on both sides', () {
    final plan = planList(
      todos: const [],
      entries: [
        ListEntry(
          id: 'x',
          externalId: 'x',
          title: 'Water',
          createdAt: clock(),
          modifiedAt: clock(),
          todoId: 'a',
        ),
      ],
      links: const {'a': EntryLink(title: 'Water')},
      unreadable: const {'a'},
    );
    expect(plan.writes, isEmpty);
    expect(plan.putTodos, isEmpty);
    expect(plan.links.keys, ['a']);
  });

  test('the link names only the to-do and opens it', () {
    expect(todoReminderLink('s 1'), 'weft://todo/s%201');
    expect(todoIdFromReminderLink('weft://todo/s%201'), 's 1');
    expect(todoIdFromReminderLink('https://example.org'), isNull);
    final link = WeftLink.parse(todoReminderLink('s1'));
    expect((link! as OpenTodoLink).todoId, 's1');
  });

  test('its keys stay on this device, the cleared mark does not', () {
    for (final key in [
      ReminderKeys.enabled,
      ReminderKeys.list,
      ReminderKeys.links,
      ReminderKeys.clearedSeen,
    ]) {
      expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
      expect(kSettingsExcludedFromBackup, contains(key));
    }
    expect(SyncPolicy.syncsSetting(ReminderKeys.cleared), isTrue);
  });

  testWidgets('the channel speaks what RemindersChannel.swift does', (
    tester,
  ) async {
    const channel = MethodChannel('com.bostrot.weft/reminders');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'access' => 'notAsked',
        'requestAccess' => 'full',
        'lists' => [
          {'id': 'l', 'title': 'Sennit', 'account': null},
        ],
        'reminders' => [
          {
            'id': 'i',
            'externalId': null,
            'title': 'Water',
            'due': '2026-12-24',
            'done': true,
            'doneAt': 1000,
            'created': 500,
            'modified': 1500,
            'link': 'weft://todo/a',
            'linkable': true,
            'repeating': false,
            'priority': 9,
          },
        ],
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final api = ChannelAppleReminders();
    expect(await api.access(), RemindersAccess.notAsked);
    expect(await api.requestAccess(), RemindersAccess.full);
    expect((await api.lists()).single.title, 'Sennit');
    final reminder = (await api.reminders('l'))!.single;
    expect(reminder.externalId, 'i');
    expect(reminder.todoId, 'a');
    expect(reminder.level, TodoImportance.low);
    expect(reminder.due, DateTime(2026, 12, 24));
    expect(reminder.doneAt, DateTime.fromMillisecondsSinceEpoch(1000));
    await api.write('l', [
      const UpdateEntry(id: 'i', setDue: true, done: false),
      const DeleteEntry('j'),
      const UpdateEntry(id: 'k', setLevel: true),
    ]);
    expect(calls.last.arguments, {
      'list': 'l',
      'changes': [
        {'op': 'update', 'id': 'i', 'due': '', 'done': false},
        {'op': 'delete', 'id': 'j'},
        {'op': 'update', 'id': 'k', 'priority': 0},
      ],
    });
  });

  group('in the to-do settings', () {
    Future<(ProviderContainer, FakeAppleReminders)> pump(
      WidgetTester tester, {
      FakeAppleReminders? reminders,
    }) async {
      final api = reminders ?? FakeAppleReminders(cloud: cloud);
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(WeftStores.inMemory()),
          appleRemindersProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: WeftTheme.build(),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: const Scaffold(body: TodoSettingsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (container, api);
    }

    final theSwitch = find.descendant(
      of: find.byKey(const ValueKey('todo-reminders')),
      matching: find.byType(Switch),
    );

    testWidgets('is not there without Reminders', (tester) async {
      await pump(tester, reminders: FakeAppleReminders(supported: false));
      expect(theSwitch, findsNothing);
      expect(find.text(en.todoGamificationTitle), findsOneWidget);
    });

    testWidgets('goes on, follows the list, and asks when going off', (
      tester,
    ) async {
      final (container, _) = await pump(tester);
      expect(tester.widget<Switch>(theSwitch).value, isFalse);
      expect(find.textContaining(en.todoRemindersSubtitle), findsOneWidget);

      container.read(todoListProvider.notifier).add('Water the plants');
      await tester.tap(theSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(theSwitch).value, isTrue);
      expect(find.text('Sennit · iCloud'), findsOneWidget);
      expect(titles(), ['Water the plants']);

      // Ticked in Sennit, there a moment later without being asked.
      final id = container.read(todoListProvider).single.id;
      container.read(todoListProvider.notifier).setDone(id, done: true);
      await tester.pump(const Duration(seconds: 2));
      expect(cloud.of('Sennit').single.done, isTrue);

      await tester.tap(theSwitch);
      await tester.pumpAndSettle();
      expect(find.text(en.todoRemindersOffBody('Sennit')), findsOneWidget);
      await tester.tap(find.text(en.commonCancel));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(theSwitch).value, isTrue);

      await tester.tap(theSwitch);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.todoRemindersRemove));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(theSwitch).value, isFalse);
      expect(cloud.idOf('Sennit'), isNull);
      expect(container.read(todoListProvider), hasLength(1));
    });

    testWidgets('a refusal offers the system settings', (tester) async {
      final api = FakeAppleReminders(answer: RemindersAccess.denied);
      await pump(tester, reminders: api);
      await tester.tap(theSwitch);
      await tester.pumpAndSettle();
      expect(find.text(en.todoRemindersNoAccess), findsOneWidget);
      expect(tester.widget<Switch>(theSwitch).value, isFalse);
      await tester.tap(find.text(en.commonSettings));
      expect(api.settingsOpened, 1);
    });

    testWidgets('another list, keeping what is in the first', (tester) async {
      final (container, _) = await pump(tester);
      container.read(todoListProvider.notifier).add('Water the plants');
      await tester.tap(theSwitch);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(WeftDropdownField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private · iCloud').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.todoRemindersKeep));
      await tester.pumpAndSettle();
      expect(titles(), ['Water the plants']);
      expect(cloud.of('Private').single.title, 'Water the plants');
      expect(find.text('Private · iCloud'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    for (final design in WeftDesign.values) {
      testWidgets('fits and reads well in ${design.id}', (tester) async {
        for (final denied in [false, true]) {
          for (final (mode, size, variant) in [
            (WeftThemeMode.light, const Size(390, 1400), weftGoldenBaseline),
            (WeftThemeMode.dark, const Size(390, 1400), weftGoldenBaseline),
            for (final variant in weftAccessibilityVariants)
              (WeftThemeMode.light, const Size(320, 3000), variant),
          ]) {
            final api = FakeAppleReminders(
              answer: denied ? RemindersAccess.denied : RemindersAccess.full,
            );
            final reason = '${mode.name} ${variant.name} denied: $denied';
            final stores = WeftStores.inMemory();
            await pumpWeft(
              tester,
              KeyedSubtree(
                key: ValueKey(reason),
                child: ProviderScope(
                  overrides: [
                    storesProvider.overrideWithValue(stores),
                    appleRemindersProvider.overrideWithValue(api),
                    reminderSyncProvider,
                    reminderStatusProvider,
                  ],
                  child: const Scaffold(body: TodoSettingsSheet()),
                ),
              ),
              design: design,
              mode: mode,
              size: size,
              variant: variant,
              stores: stores,
            );
            await tester.ensureVisible(theSwitch);
            await tester.tap(theSwitch);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: reason);
            expect(
              find.byKey(const ValueKey('todo-reminders-noAccess')),
              denied ? findsOneWidget : findsNothing,
              reason: reason,
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            await tester.pump(const Duration(seconds: 2));
          }
        }
      });
    }
  });
}
