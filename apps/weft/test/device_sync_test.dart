import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/sync_providers.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// Account data, shared by both devices.
class _Channel implements SyncChannel {
  _Channel(this.data);
  final Map<String, Map<String, Object?>> data;
  bool offline = false;

  @override
  Future<String?> backupSecret() async => offline
      ? throw StateError('offline')
      : base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => data[type];

  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
}

void main() {
  late WeftStores phone;
  late WeftStores desk;
  late Map<String, Map<String, Object?>> server;
  var mergesReloaded = 0;

  DeviceSync syncFor(WeftStores stores, String id) => DeviceSync(
    channel: _Channel(server),
    local: StoreSyncLocal(
      stores,
      onSettingsChanged: () {},
      onMergesChanged: () => mergesReloaded++,
    ),
    deviceId: id,
  );

  setUp(() {
    phone = WeftStores.inMemory();
    desk = WeftStores.inMemory();
    server = {};
    mergesReloaded = 0;
  });

  tearDown(() {
    phone.dispose();
    desk.dispose();
  });

  test('a merge made on the phone is in the desktop store', () async {
    phone.identity.saveDecision((
      pair: '@a:x|@b:x',
      verdict: 'merged',
      source: 'user',
      decidedAt: DateTime.utc(2026),
    ));
    phone.identity.setSendNetwork('!room:x', ChatNetwork.signal);
    phone.settings.setString(WeftSettings.themeMode, 'dark');

    await syncFor(phone, 'phone').run();
    await syncFor(desk, 'desk').run();

    expect(desk.identity.loadDecisions().single.verdict, 'merged');
    expect(desk.identity.sendNetworkFor('!room:x'), ChatNetwork.signal);
    expect(desk.settings.getString(WeftSettings.themeMode), 'dark');
    expect(mergesReloaded, greaterThan(0));
  });

  test(
    'up to date only after a round the homeserver was heard before',
    () async {
      phone.settings.setString(WeftSettings.themeMode, 'dark');
      var caughtUp = 0;
      final channel = _Channel(server);
      final runner = DeviceSyncRunner(
        DeviceSync(
          channel: channel,
          local: StoreSyncLocal(
            phone,
            onSettingsChanged: () {},
            onMergesChanged: () {},
          ),
          deviceId: 'phone',
        ),
        report: (_) {},
        onCaughtUp: () => caughtUp++,
      );
      addTearDown(runner.dispose);
      await runner.now();
      expect(caughtUp, 0);

      // Heard, but the document cannot be read.
      channel.offline = true;
      runner.heardFromServer();
      await runner.now();
      expect(caughtUp, 0);

      channel.offline = false;
      await runner.now();
      await runner.now();
      expect(caughtUp, 1);
    },
  );

  test('an unmerge on the desktop reaches the phone', () async {
    final phoneSync = syncFor(phone, 'phone');
    final deskSync = syncFor(desk, 'desk');
    phone.identity.saveDecision((
      pair: '@a:x|@b:x',
      verdict: 'merged',
      source: 'user',
      decidedAt: DateTime.utc(2026),
    ));
    await phoneSync.run();
    await deskSync.run();
    desk.identity.saveDecision((
      pair: '@a:x|@b:x',
      verdict: 'rejected',
      source: 'user',
      decidedAt: DateTime.utc(2026, 2),
    ));
    await deskSync.run();
    await phoneSync.run();
    expect(phone.identity.loadDecisions().single.verdict, 'rejected');
  });

  test('a draft follows to the other device, and so does sending it', () async {
    var draftsReloaded = 0;
    DeviceSync draftSync(WeftStores stores, String id) => DeviceSync(
      channel: _Channel(server),
      local: StoreSyncLocal(
        stores,
        onSettingsChanged: () {},
        onMergesChanged: () {},
        onDraftsChanged: () => draftsReloaded++,
      ),
      deviceId: id,
    );
    final phoneSync = draftSync(phone, 'phone');
    final deskSync = draftSync(desk, 'desk');

    phone.settings.setString('draft.!room:x', 'see you at');
    await phoneSync.run();
    await deskSync.run();
    expect(desk.settings.getString('draft.!room:x'), 'see you at');
    expect(draftsReloaded, 1);

    // Sent from the desktop: the draft is gone there, then everywhere.
    desk.settings.remove('draft.!room:x');
    await deskSync.run();
    await phoneSync.run();
    expect(phone.settings.getString('draft.!room:x'), isNull);
  });

  test('device-local settings and the sync switch stay put', () async {
    phone.settings
      ..setString(WeftSettings.notifyPushKey, 'token')
      ..setString(WeftSettings.transcriptionLocalModel, 'whisper-base')
      ..setBool(WeftSettings.syncEnabled, value: true);
    await syncFor(phone, 'phone').run();
    await syncFor(desk, 'desk').run();
    expect(desk.settings.getString(WeftSettings.notifyPushKey), isNull);
    expect(
      desk.settings.getString(WeftSettings.transcriptionLocalModel),
      isNull,
    );
    expect(desk.settings.getString(WeftSettings.syncEnabled), isNull);
  });

  test('secrets are collected only with their switch on', () {
    phone.llmApiKey = 'sk-test';
    final local = StoreSyncLocal(
      phone,
      onSettingsChanged: () {},
      onMergesChanged: () {},
    );
    expect(local.collect().keys, isNot(contains('x:${SecretStore.llmApiKey}')));
    phone.settings.setBool(WeftSettings.syncSecrets, value: true);
    expect(local.collect()['x:${SecretStore.llmApiKey}'], 'sk-test');
  });

  test('nothing on the server is readable', () async {
    phone.settings.setString(WeftSettings.llmModel, 'very-secret-model');
    await syncFor(phone, 'phone').run();
    expect(jsonEncode(server), isNot(contains('very-secret-model')));
  });

  group('calendar links', () {
    const a = 'https://cal.example/a.ics';
    const b = 'https://cal.example/b.ics';
    const c = 'https://cal.example/c.ics';
    late DeviceSync phoneSync;
    late DeviceSync deskSync;

    Future<void> settle() async {
      for (var i = 0; i < 3; i++) {
        expect(await phoneSync.run(), SyncOutcome.synced);
        expect(await deskSync.run(), SyncOutcome.synced);
      }
    }

    setUp(() async {
      phone = WeftStores.inMemory(secretStore: _Keychain());
      desk = WeftStores.inMemory(secretStore: _Keychain());
      phoneSync = syncFor(phone, 'phone');
      deskSync = syncFor(desk, 'desk');
      phone.settings.setBool(WeftSettings.syncSecrets, value: true);
      await phone.setCalendarIcsUrl('$a\n$b');
      await settle();
      expect(desk.calendarIcsUrl, '$a\n$b');
    });

    test('lost on the phone, they come back and stay on the desktop', () async {
      phone
        ..calendarIcsUrl = null
        ..lostSecrets.add(SecretStore.calendarIcsUrl);
      await settle();
      expect(phone.calendarIcsUrl, '$a\n$b');
      expect(phone.calendarLinksLost, isFalse);
      expect(desk.calendarIcsUrl, '$a\n$b');
    });

    test('removed by the user, they stay removed everywhere', () async {
      await phone.setCalendarIcsUrl(a);
      await settle();
      expect(desk.calendarIcsUrl, a);
      await desk.setCalendarIcsUrl(null);
      await settle();
      expect(phone.calendarIcsUrl, isNull);
      expect(desk.calendarIcsUrl, isNull);
    });

    test('one added on each at once are both kept', () async {
      await phone.setCalendarIcsUrl('$a\n$b\n$c');
      await desk.setCalendarIcsUrl(b);
      await settle();
      expect(phone.calendarIcsUrl!.split('\n'), unorderedEquals([b, c]));
      expect(desk.calendarIcsUrl, phone.calendarIcsUrl);
    });

    test('a device that joins keeps the link it had', () async {
      final tablet = WeftStores.inMemory(secretStore: _Keychain());
      addTearDown(tablet.dispose);
      await tablet.setCalendarIcsUrl(c);
      final tabletSync = syncFor(tablet, 'tablet');
      for (var i = 0; i < 3; i++) {
        await tabletSync.run();
      }
      await settle();
      expect(tablet.calendarIcsUrl!.split('\n'), unorderedEquals([a, b, c]));
      expect(phone.calendarIcsUrl!.split('\n'), unorderedEquals([a, b, c]));
    });
  });

  group('what was learned about people', () {
    late DeviceSync phoneSync;
    late DeviceSync deskSync;

    MemoryBook learned(MemoryBook book, MemoryUpdate update, DateTime at) =>
        book
            .applyLearning(
              update,
              chatKeys: const ['handle:h'],
              people: const [],
              numbered: book.numberedFacts(
                const ['handle:h'],
                const [],
                rooms: const {'!a:example.org'},
              ),
              rooms: const {'!a:example.org'},
              now: at,
            )
            .book;
    List<String> used(WeftStores stores) => [
      for (final f in MemoryBook.decode(stores.personMemory).learnedFor(
        const ['handle:h'],
        rooms: const {'!a:example.org'},
        only: true,
      ))
        f.text,
    ];

    final first = learned(
      MemoryBook.empty,
      const MemoryUpdate(
        adds: [MemoryAddition('Lives in Rome'), MemoryAddition('Has a dog')],
      ),
      DateTime(2026, 12, 1),
    );
    final second = learned(
      first,
      const MemoryUpdate(
        updates: [(id: 1, fact: 'Moved to Oslo', until: null, after: null)],
      ),
      DateTime(2026, 12, 2),
    );

    Future<void> settle() async {
      for (var i = 0; i < 3; i++) {
        expect(await phoneSync.run(), SyncOutcome.synced);
        expect(await deskSync.run(), SyncOutcome.synced);
      }
    }

    setUp(() async {
      phone = WeftStores.inMemory(secretStore: _Keychain());
      desk = WeftStores.inMemory(secretStore: _Keychain());
      phoneSync = syncFor(phone, 'phone');
      deskSync = syncFor(desk, 'desk');
      phone.settings.setBool(WeftSettings.syncSecrets, value: true);
      await phone.setPersonMemory(first.encode());
      await settle();
      expect(used(desk), ['Lives in Rome', 'Has a dog']);
    });

    test('keeps its rooms when an older app sends it back', () async {
      // As an app that does not know of rooms writes it.
      await desk.setPersonMemory(
        first.encode().replaceAll(RegExp(r',"rooms":\[\[[^\]]*\]\]'), ''),
      );
      expect(used(desk), isEmpty);
      await settle();
      expect(used(phone), ['Lives in Rome', 'Has a dog']);
      expect(used(desk), ['Lives in Rome', 'Has a dog']);
    });

    test('changed on both at once, neither change is lost', () async {
      await phone.setPersonMemory(
        second.withNote(const ['handle:p'], 'Short').encode(),
      );
      await desk.setPersonMemory(
        first.withNote(const ['handle:o'], 'Tall').encode(),
      );
      await settle();
      for (final device in [phone, desk]) {
        expect(used(device), unorderedEquals(['Moved to Oslo', 'Has a dog']));
        expect(
          MemoryBook.decode(device.personMemory).noteFor(const ['handle:o']),
          'Tall',
        );
        expect(
          MemoryBook.decode(device.personMemory).noteFor(const ['handle:p']),
          'Short',
        );
      }
      expect(phone.personMemory, desk.personMemory);
    });
  });
}

class _Keychain extends SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}
