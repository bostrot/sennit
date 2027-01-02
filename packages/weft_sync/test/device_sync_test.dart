import 'dart:convert';
import 'dart:math';

import 'package:test/test.dart';
import 'package:weft_sync/weft_sync.dart';

/// Account data shared by every device of the account.
class _Server {
  final Map<String, Map<String, Object?>> data = {};
}

class _Channel implements SyncChannel {
  _Channel(this.server, this.secret);
  final _Server server;
  String? secret;
  int writes = 0;
  int fetches = 0;

  /// What this device received, where it is behind the server.
  final Map<String, Map<String, Object?>?> behind = {};

  /// Fails the write of this type once — the app closed halfway through.
  String? failWriteOf;

  @override
  Future<String?> backupSecret() async => secret;

  @override
  Map<String, Object?>? read(String type) =>
      behind.containsKey(type) ? behind[type] : server.data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async {
    fetches++;
    return server.data[type];
  }

  @override
  Future<void> write(String type, Map<String, Object?> content) async {
    if (type == failWriteOf) {
      failWriteOf = null;
      throw StateError('connection lost');
    }
    writes++;
    // Through JSON, as the homeserver would.
    server.data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
  }
}

class _Local implements SyncLocal {
  final Map<String, String> values = {};
  Map<String, SyncRecord> state = {};

  @override
  Set<String> lost = {};

  final Map<String, SyncMerge> merges = {};

  @override
  SyncMerge? mergeFor(String key) => merges[key];

  @override
  bool holds(String key, String value) => false;

  @override
  bool expired(String key, String? value, Hlc? hlc) => false;

  @override
  Map<String, String> collect() => Map.of(values);

  @override
  Map<String, SyncRecord> loadState() => state;

  @override
  void saveState(Map<String, SyncRecord> s) => state = s;

  @override
  Future<void> apply(Map<String, String?> changes) async {
    changes.forEach((k, v) => v == null ? values.remove(k) : values[k] = v);
  }
}

void main() {
  final secret = base64.encode(List<int>.generate(32, (i) => i * 3));
  var now = 1000;
  int clock() => now += 5;

  test('two devices converge through sealed account data', () async {
    final server = _Server();
    final phone = _Local()..values['s:appearance.theme_mode'] = 'dark';
    final desk = _Local()..values['m:a|b'] = 'merged|user';
    final phoneSync = DeviceSync(
      channel: _Channel(server, secret),
      local: phone,
      deviceId: 'phone',
      now: clock,
    );
    final deskSync = DeviceSync(
      channel: _Channel(server, secret),
      local: desk,
      deviceId: 'desk',
      now: clock,
    );
    expect(await phoneSync.run(), SyncOutcome.synced);
    expect(await deskSync.run(), SyncOutcome.synced);
    expect(await phoneSync.run(), SyncOutcome.synced);
    expect(phone.values, desk.values);
    expect(jsonEncode(server.data), isNot(contains('dark')));
  });

  test('a round with nothing new writes nothing', () async {
    final server = _Server();
    final channel = _Channel(server, secret);
    final local = _Local()..values['s:rail.multi_select'] = 'true';
    final sync = DeviceSync(channel: channel, local: local, deviceId: 'a');
    await sync.run();
    final writes = channel.writes;
    await sync.run();
    await sync.run();
    expect(channel.writes, writes);
  });

  test('without the backup key nothing is read or written', () async {
    final server = _Server();
    final local = _Local()..values['s:rail.multi_select'] = 'true';
    final sync = DeviceSync(
      channel: _Channel(server, null),
      local: local,
      deviceId: 'a',
    );
    expect(await sync.run(), SyncOutcome.noKey);
    expect(server.data, isEmpty);
  });

  test(
    'a document sealed for another backup is left alone until replaced',
    () async {
      final server = _Server();
      final other = base64.encode(List<int>.generate(32, (i) => 7));
      final a = DeviceSync(
        channel: _Channel(server, other),
        local: _Local()..values['s:rail.multi_select'] = 'true',
        deviceId: 'a',
      );
      await a.run();
      final before = jsonEncode(server.data);
      final local = _Local()..values['s:composer.send_on_enter'] = 'true';
      final b = DeviceSync(
        channel: _Channel(server, secret),
        local: local,
        deviceId: 'b',
      );
      expect(await b.run(), SyncOutcome.otherKey);
      expect(jsonEncode(server.data), before);
      expect(await b.run(replace: true), SyncOutcome.synced);
      expect(await b.run(), SyncOutcome.synced);
    },
  );

  group('a shared copy whose parts do not fit together', () {
    // Random text does not compress, so this spreads over several parts.
    String big(int seed) {
      final rng = Random(seed);
      return String.fromCharCodes([
        for (var i = 0; i < 70000; i++) 0x61 + rng.nextInt(26),
      ]);
    }

    test(
      'a device that stopped halfway is repaired, keeping both sides',
      () async {
        final server = _Server();
        final phoneChannel = _Channel(server, secret);
        final phone = _Local()..values['d:!a:x'] = big(1);
        final desk = _Local()..values['s:appearance.theme_mode'] = 'dark';
        final phoneSync = DeviceSync(
          channel: phoneChannel,
          local: phone,
          deviceId: 'phone',
          now: clock,
        );
        final deskSync = DeviceSync(
          channel: _Channel(server, secret),
          local: desk,
          deviceId: 'desk',
          now: clock,
          repairAfter: const Duration(seconds: 30),
        );
        expect(await phoneSync.run(), SyncOutcome.synced);
        expect(server.data[kSyncEventType]!['parts'], greaterThan(1));
        expect(await deskSync.run(), SyncOutcome.synced);

        // The phone writes new parts and is closed before the manifest.
        phone.values['d:!a:x'] = big(2);
        phoneChannel.failWriteOf = kSyncEventType;
        expect(await phoneSync.run(), SyncOutcome.failed);

        desk.values['s:appearance.theme_mode'] = 'light';
        expect(await deskSync.run(), SyncOutcome.waiting);
        now += 31000;
        expect(await deskSync.run(), SyncOutcome.synced);

        // The phone opens the repaired copy and brings its own edit back.
        expect(await phoneSync.run(), SyncOutcome.synced);
        expect(await deskSync.run(), SyncOutcome.synced);
        expect(desk.values, phone.values);
        expect(desk.values['d:!a:x'], big(2));
        expect(desk.values['s:appearance.theme_mode'], 'light');
      },
    );

    test('the writer itself repairs it too', () async {
      final server = _Server();
      final channel = _Channel(server, secret);
      final local = _Local()..values['d:!a:x'] = big(3);
      final sync = DeviceSync(
        channel: channel,
        local: local,
        deviceId: 'a',
        now: clock,
      );
      expect(await sync.run(), SyncOutcome.synced);
      local.values['d:!a:x'] = big(4);
      channel.failWriteOf = kSyncEventType;
      expect(await sync.run(), SyncOutcome.failed);
      expect(await sync.run(), SyncOutcome.waiting);
      expect(await sync.run(repair: true), SyncOutcome.synced);
      expect(await sync.run(), SyncOutcome.synced);
    });

    test('two devices writing at once converge', () async {
      final server = _Server();
      final a = _Local()..values['d:!a:x'] = big(5);
      final b = _Local()..values['d:!b:x'] = big(6);
      final aSync = DeviceSync(
        channel: _Channel(server, secret),
        local: a,
        deviceId: 'a',
        now: clock,
        repairAfter: Duration.zero,
      );
      final bSync = DeviceSync(
        channel: _Channel(server, secret),
        local: b,
        deviceId: 'b',
        now: clock,
        repairAfter: Duration.zero,
      );
      // Both seal against an empty server; their writes interleave so the
      // last manifest is b's while a part of a's lands after b's.
      final aServer = _Server();
      final bServer = _Server();
      await DeviceSync(
        channel: _Channel(aServer, secret),
        local: a,
        deviceId: 'a',
        now: clock,
      ).run();
      await DeviceSync(
        channel: _Channel(bServer, secret),
        local: b,
        deviceId: 'b',
        now: clock,
      ).run();
      server.data
        ..addAll(bServer.data)
        ..['$kSyncEventType.0'] = aServer.data['$kSyncEventType.0']!;

      expect(await aSync.run(), SyncOutcome.synced);
      expect(await bSync.run(), SyncOutcome.synced);
      expect(await aSync.run(), SyncOutcome.synced);
      expect(a.values, b.values);
      expect(a.values.keys, containsAll(['d:!a:x', 'd:!b:x']));
    });

    test('a part this device has not received is asked for', () async {
      final server = _Server();
      final writer = DeviceSync(
        channel: _Channel(server, secret),
        local: _Local()..values['d:!a:x'] = big(7),
        deviceId: 'a',
        now: clock,
      );
      await writer.run();
      final channel = _Channel(server, secret)
        ..behind['$kSyncEventType.1'] = null;
      final reader = _Local();
      final sync = DeviceSync(
        channel: channel,
        local: reader,
        deviceId: 'b',
        now: clock,
      );
      expect(await sync.run(), SyncOutcome.synced);
      expect(reader.values['d:!a:x'], big(7));
      expect(channel.fetches, greaterThan(0));
      expect(channel.writes, 0);
    });
  });

  test('a small copy travels whole in the manifest', () async {
    final server = _Server();
    final sync = DeviceSync(
      channel: _Channel(server, secret),
      local: _Local()..values['s:rail.multi_select'] = 'true',
      deviceId: 'a',
      now: clock,
    );
    await sync.run();
    expect(server.data[kSyncEventType]!['data'], isA<String>());
    // A device that received the manifest but not yet the part reads it.
    final channel = _Channel(server, secret)
      ..behind['$kSyncEventType.0'] = null;
    final reader = _Local();
    await DeviceSync(
      channel: channel,
      local: reader,
      deviceId: 'b',
      now: clock,
    ).run();
    expect(reader.values['s:rail.multi_select'], 'true');
    expect(channel.fetches, 0);

    // A manifest from an older build, with parts only, still opens.
    server.data[kSyncEventType]!.remove('data');
    final older = _Local();
    expect(
      await DeviceSync(
        channel: _Channel(server, secret),
        local: older,
        deviceId: 'c',
        now: clock,
      ).run(),
      SyncOutcome.synced,
    );
    expect(older.values['s:rail.multi_select'], 'true');
  });
}
