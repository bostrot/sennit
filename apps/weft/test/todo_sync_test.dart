/// The to-do list across two devices: its rows, how they merge, and the
/// move from the one-blob list that builds before rows kept.
///
/// Two real in-memory stores sync through one map standing in for the
/// account data, the way `device_sync_test.dart` runs the rest of device sync.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/home_assistant_providers.dart';
import 'package:weft/app/labels.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_order.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// Account data, shared by both devices.
class _Channel implements SyncChannel {
  _Channel(this.data);
  final Map<String, Map<String, Object?>> data;

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => data[type];

  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
}

/// One device: its store, the providers the app reads, and its sync.
class _Device {
  _Device(
    String id,
    Map<String, Map<String, Object?>> server,
    int Function() now,
  ) : stores = WeftStores.inMemory() {
    container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        homeAssistantProvider.overrideWithValue(null),
      ],
    );
    sync = DeviceSync(
      channel: _Channel(server),
      local: StoreSyncLocal(
        stores,
        onSettingsChanged: () =>
            container.read(settingsRevisionProvider.notifier).bump(),
        onMergesChanged: () {},
      ),
      deviceId: id,
      now: now,
    );
  }

  final WeftStores stores;
  late final ProviderContainer container;
  late final DeviceSync sync;

  SettingsStore get settings => stores.settings;
  TodoList get list => container.read(todoListProvider.notifier);
  List<TodoItem> get items => container.read(todoListProvider);
  List<String> get titles => [for (final i in items) i.title];

  Future<SyncOutcome> run() => sync.run();

  void dispose() {
    container.dispose();
    stores.dispose();
  }
}

const chat = Chat(
  id: '!anna:example.org',
  title: 'Anna',
  sources: [
    ChatSource(roomId: '!anna:example.org', network: ChatNetwork.signal),
  ],
);

void main() {
  late Map<String, Map<String, Object?>> server;
  late _Device phone;
  late _Device desk;
  var clock = 1000;

  setUp(() {
    server = {};
    clock = 1000;
    int now() => clock += 10;
    phone = _Device('phone', server, now);
    desk = _Device('desk', server, now);
  });

  tearDown(() {
    phone.dispose();
    desk.dispose();
  });

  /// Both devices, twice, so each has seen what the other wrote.
  Future<void> settle() async {
    for (var i = 0; i < 2; i++) {
      expect(await phone.run(), SyncOutcome.synced);
      expect(await desk.run(), SyncOutcome.synced);
    }
  }

  test('an entry added on the phone is on the desktop list', () async {
    phone.list.add('Buy milk', due: DateTime(2026, 12, 12));
    await settle();

    expect(desk.titles, ['Buy milk']);
    expect(desk.items.single.due, DateTime(2026, 12, 12));
  });

  test('edits, ticks and unticks travel both ways', () async {
    final milk = phone.list.add('Buy milk')!;
    await settle();

    desk.list.edit(milk.id, title: 'Buy oat milk');
    await settle();
    expect(phone.titles, ['Buy oat milk']);

    phone.list.setDone(milk.id, done: true);
    await settle();
    expect(desk.items.single.done, isTrue);
    expect(desk.items.single.doneAt, isNotNull);

    desk.list.setDone(milk.id, done: false);
    await settle();
    expect(phone.items.single.done, isFalse);
    expect(phone.items.single.doneAt, isNull);
  });

  test(
    'a deletion is not undone by a device that still has the entry',
    () async {
      final milk = phone.list.add('Buy milk')!;
      phone.list.add('Call the bank');
      await settle();

      desk.list.remove(milk.id);
      await desk.run();
      // The phone still has the row; the shared removal wins over it.
      expect(phone.titles, contains('Buy milk'));
      await phone.run();
      expect(phone.titles, ['Call the bank']);

      await settle();
      expect(desk.titles, ['Call the bank']);
      expect(
        phone.settings.getString('${TodoStore.itemPrefix}${milk.id}'),
        isNull,
      );
    },
  );

  test('clearing the done entries clears them everywhere', () async {
    final a = phone.list.add('A')!;
    final b = phone.list.add('B')!;
    phone.list.add('C');
    phone.list
      ..setDone(a.id, done: true)
      ..setDone(b.id, done: true);
    await settle();

    expect(desk.list.clearDone(), 2);
    await settle();
    expect(phone.titles, ['C']);
  });

  test(
    'offline edits to different entries on two devices both survive',
    () async {
      final milk = phone.list.add('Buy milk')!;
      final bank = phone.list.add('Call the bank')!;
      await settle();

      // Neither device syncs in between.
      phone.list.setDone(milk.id, done: true);
      desk.list.edit(bank.id, title: 'Call the bank about the card');
      desk.list.add('Water the plants');
      await settle();

      for (final device in [phone, desk]) {
        expect(device.items.firstWhere((i) => i.id == milk.id).done, isTrue);
        expect(
          device.items.firstWhere((i) => i.id == bank.id).title,
          'Call the bank about the card',
        );
        expect(device.titles, contains('Water the plants'));
        expect(device.items, hasLength(3));
      }
    },
  );

  test('two edits to one entry: the later one wins on both devices', () async {
    final milk = phone.list.add('Buy milk')!;
    await settle();

    phone.list.edit(milk.id, title: 'Buy milk and eggs');
    desk.list.setDone(milk.id, done: true);
    await settle();

    expect(phone.items.single.done, isTrue);
    expect(desk.items.single.done, isTrue);
    expect(phone.items.single.title, desk.items.single.title);
  });

  group('priority and order', () {
    List<String> mine(_Device device) => [
      for (final row in sortTodos(
        device.items,
        TodoOrder.mine,
        now: DateTime(2026, 12, 12),
        levelOf: (_) => TodoImportance.normal,
      ))
        row.item.title,
    ];

    /// Drags [title] in "My order" to under [above], null for the top.
    void drag(_Device device, String title, {String? above}) {
      final order = mine(device)..remove(title);
      TodoItem of(String title) =>
          device.items.singleWhere((i) => i.title == title);
      String key(String title) => of(title).marks.place ?? todoKeyOf(of(title));
      final at = above == null ? 0 : order.indexOf(above) + 1;
      device.list.place(
        of(title).id,
        todoKeyBetween(
          at == 0 ? null : key(order[at - 1]),
          at == order.length ? null : key(order[at]),
          id: of(title).id,
        ),
      );
    }

    void addFive() {
      for (final (index, title) in ['E', 'D', 'C', 'B', 'A'].indexed) {
        TodoStore.put(
          phone.settings,
          TodoItem(
            id: 'id-$title',
            title: title,
            createdAt: DateTime(2026, 12, 1, 8, index),
          ),
        );
      }
      phone.container.read(settingsRevisionProvider.notifier).bump();
    }

    test('two devices drag at once: both moves stay', () async {
      addFive();
      await settle();
      expect(mine(desk), ['A', 'B', 'C', 'D', 'E']);

      drag(phone, 'E');
      drag(desk, 'A', above: 'C');
      await settle();
      expect(mine(phone), ['E', 'B', 'C', 'A', 'D']);
      expect(mine(desk), mine(phone));
    });

    test('two into the same gap: the same order on both', () async {
      addFive();
      await settle();
      drag(phone, 'D', above: 'A');
      drag(desk, 'E', above: 'A');
      await settle();
      expect(mine(phone).toSet(), {'A', 'B', 'C', 'D', 'E'});
      expect(mine(phone).sublist(1, 3).toSet(), {'D', 'E'});
      expect(mine(desk), mine(phone));
    });

    test('done and opened again, after a restart: the place is kept', () async {
      addFive();
      drag(phone, 'E', above: 'A');
      await settle();
      desk.list.setDone('id-E', done: true);
      await settle();
      expect(mine(phone), ['A', 'B', 'C', 'D']);

      // The app starts again: everything is read from what was stored.
      phone.container.invalidate(todoListProvider);
      phone.list.setDone('id-E', done: false);
      await settle();
      for (final device in [phone, desk]) {
        expect(mine(device), ['A', 'E', 'B', 'C', 'D']);
      }
    });

    test('the same one to two places: the later wins on both', () async {
      addFive();
      await settle();
      drag(phone, 'C');
      drag(desk, 'C', above: 'E');
      await settle();
      expect(mine(desk), mine(phone));
      expect(mine(phone).where((t) => t == 'C'), hasLength(1));
    });

    test('a title here, a priority there: both stay', () async {
      final milk = phone.list.add('Buy milk')!;
      await settle();
      phone.list.edit(milk.id, title: 'Buy oat milk');
      desk.list.setPriority(milk.id, TodoImportance.high);
      await settle();
      for (final device in [phone, desk]) {
        expect(device.titles, ['Buy oat milk']);
        expect(device.items.single.marks.level, TodoImportance.high);
      }
      phone.list.setPriority(milk.id, null);
      await settle();
      expect(desk.items.single.marks.level, isNull);
    });

    test('what each device heard is put together', () async {
      final cake = phone.list.add('Bring the cake', chatId: chat.id)!;
      await settle();
      TodoItem heard(_Device device, int hour) => device.items.single.copyWith(
        marks: TodoMarks(
          signals: TodoSignals(asks: [DateTime(2026, 12, 11, hour)]),
        ),
      );
      TodoStore.put(phone.settings, heard(phone, 9));
      TodoStore.put(desk.settings, heard(desk, 18));
      await settle();
      for (final device in [phone, desk]) {
        final item = TodoStore.read(
          device.settings,
        ).singleWhere((i) => i.id == cake.id);
        expect(item.marks.signals.timesAsked, 2);
      }
    });

    test('a build that knows none of it loses nothing', () async {
      final milk = phone.list.add('Buy milk')!;
      phone.list
        ..setPriority(milk.id, TodoImportance.low)
        ..place(milk.id, '5');
      await settle();

      // Such a build writes the to-do's own row, with what it knows.
      final key = '${TodoStore.itemPrefix}${milk.id}';
      final row = jsonDecode(desk.settings.getString(key)!) as Map;
      expect(row.keys, isNot(contains('marks')));
      desk.settings.setString(key, jsonEncode({...row, 'title': 'Buy bread'}));
      await settle();
      expect(phone.titles, ['Buy bread']);
      expect(phone.items.single.marks.level, TodoImportance.low);
      expect(phone.items.single.marks.place, '5');

      // It deletes that row alone; the rest is tidied up here.
      desk.settings.remove(key);
      await settle();
      expect(phone.items, isEmpty);
      TodoStore.migrate(phone.settings);
      expect(
        phone.settings.all().keys.where((k) => k.endsWith(milk.id)),
        isEmpty,
      );
    });

    test('the order of the list is on both', () async {
      phone.settings.setString(TodoSettings.order, TodoOrder.mine.name);
      await settle();
      desk.container.read(settingsRevisionProvider.notifier).bump();
      expect(
        desk.container.read(todoPreferencesProvider).order,
        TodoOrder.mine,
      );
    });
  });

  test('two assistants reading the same message add one entry', () async {
    const changes = TodoChanges(add: [TodoProposal(title: 'Bring the cake')]);
    phone.list.applyChanges(chat, changes);
    desk.list.applyChanges(chat, changes);
    await settle();

    expect(phone.titles, ['Bring the cake']);
    expect(desk.titles, ['Bring the cake']);
    expect(phone.items.single.id, desk.items.single.id);
  });

  test('two devices with the same old list upload it once', () async {
    // Builds before rows kept the list as one blob, each device its own copy
    // under its own random ids — the assistant on each wrote the same entry.
    Map<String, Object?> legacy(String suffix) => {
      'items': [
        TodoItem(
          id: 'ai-$suffix',
          title: 'Bring the cake',
          createdAt: DateTime(2026, 12, 1, 9),
          chatId: chat.id,
          chatTitle: chat.title,
          fromAi: true,
        ).toJson(),
        TodoItem(
          id: 'mine-$suffix',
          title: 'Buy milk',
          createdAt: DateTime(2026, 12, 2),
        ).toJson(),
      ],
    };
    phone.settings.setJson(TodoStore.legacyItems, legacy('p'));
    desk.settings.setJson(TodoStore.legacyItems, {
      'items': [
        ...legacy('d')['items']! as List,
        TodoItem(
          id: 'only-desk',
          title: 'Renew the passport',
          createdAt: DateTime(2026, 11, 20),
        ).toJson(),
      ],
    });

    await settle();

    for (final device in [phone, desk]) {
      expect(device.titles, [
        'Buy milk',
        'Bring the cake',
        'Renew the passport',
      ]);
      expect(device.settings.getString(TodoStore.legacyItems), isNull);
    }
    expect(phone.items.first.id, desk.items.first.id);
  });

  test('the old blob never reaches the shared document', () async {
    final local = StoreSyncLocal(
      phone.stores,
      onSettingsChanged: () {},
      onMergesChanged: () {},
    );
    phone.settings.setJson(TodoStore.legacyItems, {
      'items': [
        TodoItem(
          id: 'x',
          title: 'Buy milk',
          createdAt: DateTime(2026),
        ).toJson(),
      ],
    });
    final collected = local.collect();
    expect(collected.keys, isNot(contains('s:${TodoStore.legacyItems}')));
    expect(
      collected.keys.where((k) => k.startsWith('s:${TodoStore.itemPrefix}')),
      hasLength(1),
    );
  });

  test('chats left out on two devices are left out on both', () async {
    setTodoChatExcluded(phone.settings, chat.id, excluded: true);
    setTodoChatExcluded(desk.settings, '!bob:example.org', excluded: true);
    await settle();

    for (final device in [phone, desk]) {
      expect(device.container.read(todoPreferencesProvider).excludedChats, {
        chat.id,
        '!bob:example.org',
      });
    }

    setTodoChatExcluded(desk.settings, chat.id, excluded: false);
    desk.container.read(settingsRevisionProvider.notifier).bump();
    await settle();
    expect(phone.container.read(todoPreferencesProvider).excludedChats, {
      '!bob:example.org',
    });
  });

  test('chats left out on 1.0.34 stay left out', () async {
    // That build kept them as one list, and still reads only that.
    phone.settings.setJson(TodoStore.legacyExcluded, {
      'chats': [chat.id],
    });
    await settle();

    expect(
      desk.container.read(todoPreferencesProvider).isExcluded(chat.id),
      isTrue,
    );
    expect(
      desk.settings.getString('${TodoStore.excludedPrefix}${chat.id}'),
      'true',
    );
    expect(desk.settings.getJson(TodoStore.legacyExcluded)?['chats'], [
      chat.id,
    ]);
  });

  test('the assistant switch and the Home Assistant target travel', () async {
    phone.settings
      ..setBool(TodoSettings.aiEnabled, value: false)
      ..setString(TodoSettings.homeAssistantEntity, 'todo.sennit');
    await settle();

    expect(
      desk.settings.getBool(TodoSettings.aiEnabled, fallback: true),
      isFalse,
    );
    expect(
      desk.settings.getString(TodoSettings.homeAssistantEntity),
      'todo.sennit',
    );
  });

  test('chat labels and the reaction skin tone travel', () async {
    phone.container.read(chatLabelsProvider.notifier).toggle([chat.id], 'Work');
    phone.settings.setString('reactions.skin_tone', '🏽');
    await settle();

    expect(desk.container.read(chatLabelsProvider)[chat.id], {'Work'});
    expect(desk.settings.getString('reactions.skin_tone'), '🏽');
  });
}
