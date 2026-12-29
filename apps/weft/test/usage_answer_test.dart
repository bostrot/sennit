import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/analytics/daily_count.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_backup/weft_backup.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// What becomes of an answer about usage statistics when devices sync and
/// backups are restored.
void main() {
  late Map<String, Map<String, Object?>> server;
  late int time;
  late _Device a, b;
  int clock() => time += 10;
  setUp(() {
    server = {};
    time = 1000;
    a = _Device('a', server, clock);
    b = _Device('b', server, clock);
  });

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await a.sync();
      await b.sync();
    }
  }

  group('a no from before wins over a yes', () {
    test('of the account a device joins', () async {
      a.earlier(yes: true);
      await a.sync();
      b.earlier(yes: false);
      await settle();
      expect([a.stats, b.stats], ['false', 'false']);
    });

    test('that joins later', () async {
      a.earlier(yes: false);
      await a.sync();
      b.earlier(yes: true);
      await settle();
      expect([a.stats, b.stats], ['false', 'false']);
    });

    test('given later on another device', () async {
      a.earlier(yes: false);
      await settle();
      expect(b.stats, 'false');
      b.earlier(yes: true);
      await settle();
      expect([a.stats, b.stats], ['false', 'false']);
    });

    test('given at the same time, whoever syncs first', () async {
      a.earlier(yes: true);
      await settle();
      a.earlier(yes: false);
      b.earlier(yes: false);
      b.earlier(yes: true);
      await b.sync();
      await settle();
      expect([a.stats, b.stats], ['false', 'false']);
    });

    test('and the devices then have nothing more to tell each other', () async {
      a.earlier(yes: true);
      b.earlier(yes: false);
      await settle();
      final before = jsonEncode(server);
      await settle();
      expect(jsonEncode(server), before);
    });
  });

  test('a yes from before still reaches a device without an answer', () async {
    a.earlier(yes: true);
    await settle();
    expect(b.stats, 'true');
  });

  group("this device's own answer", () {
    test('stays here, and every device is asked for itself', () async {
      a.answer(yes: true);
      a.settings.setString(WeftSettings.usageCountedDay, '2027-01-05');
      await settle();
      expect(a.consent, UsageConsent.dailyCount);
      expect(UsageConsent.answered(b.settings), isFalse);
      expect(b.settings.getString(WeftSettings.usageCountedDay), isNull);
      b.answer(yes: false);
      await settle();
      expect(a.consent, UsageConsent.dailyCount);
      expect(b.consent, UsageConsent.none);
    });

    for (final yes in [true, false]) {
      test(
        'a ${yes ? 'yes' : 'no'} is not widened by an earlier yes',
        () async {
          a.earlier(yes: true);
          await a.sync();
          b.answer(yes: yes);
          await settle();
          expect(a.consent, UsageConsent.earlier);
          expect(b.consent, yes ? UsageConsent.dailyCount : UsageConsent.none);
          // Nor by turning it off and on, which leaves the others alone.
          b
            ..answer(yes: false)
            ..answer(yes: yes);
          await settle();
          expect(a.consent, UsageConsent.earlier);
          expect(b.consent, yes ? UsageConsent.dailyCount : UsageConsent.none);
        },
      );
    }

    test('ends an earlier yes everywhere when it replaces it', () async {
      a.earlier(yes: true);
      await settle();
      expect(b.consent, UsageConsent.earlier);
      a.answer(yes: false);
      a.answer(yes: true);
      await settle();
      expect(a.consent, UsageConsent.dailyCount);
      expect(b.consent, UsageConsent.none);
      expect(UsageConsent.answered(b.settings), isTrue);
    });

    for (final yes in [true, false]) {
      test(
        'an earlier ${yes ? 'yes' : 'no'} is an answer everywhere',
        () async {
          a.earlier(yes: yes);
          await settle();
          expect(UsageConsent.answered(b.settings), isTrue);
          expect(b.consent, yes ? UsageConsent.earlier : UsageConsent.none);
        },
      );
    }

    test('is not told to the browser, nor an earlier yes it overrules', () {
      a.earlier(yes: true);
      Map<String, String> browser() =>
          SennitWebController.sennitWebSettings(a.stores);
      expect(browser()[WeftSettings.usageStats], 'true');
      // As with an earlier yes that came from another device later on.
      a.settings.setString(WeftSettings.usageDailyCount, 'true');
      a.settings.setString(WeftSettings.usageCountedDay, '2027-01-05');
      expect(
        browser().keys.toSet().intersection({
          WeftSettings.usageStats,
          WeftSettings.usageDailyCount,
          WeftSettings.usageCountedDay,
        }),
        isEmpty,
      );
    });
  });

  for (final mode in ImportMode.values) {
    group('restoring a backup, ${mode.name}:', () {
      Future<void> restore() async {
        final records = await StoreBackupSource(
          database: a.stores.db,
        ).records(includeMedia: false).toList();
        final sink = StoreBackupSink(database: b.stores.db);
        await sink.begin(mode);
        for (final record in records) {
          await sink.apply(record);
        }
        await sink.commit();
      }

      test('a no here stays one', () async {
        a.earlier(yes: true);
        b.earlier(yes: false);
        await restore();
        expect(b.stats, 'false');
        expect(b.settings.getBool(WeftSettings.usageStatsAsked), isTrue);
      });

      test('so does a question closed without an answer', () async {
        a.earlier(yes: true);
        b.settings.setBool(WeftSettings.usageStatsAsked, value: true);
        await restore();
        expect(b.stats, 'false');
      });

      test('a no in the backup counts', () async {
        a.earlier(yes: false);
        b.earlier(yes: true);
        await restore();
        expect(b.stats, 'false');
      });

      test('it neither brings nor takes an answer of today', () async {
        a.answer(yes: true);
        a.settings.setString(WeftSettings.usageCountedDay, '2027-01-04');
        await restore();
        expect(UsageConsent.answered(b.settings), isFalse);
        expect(b.settings.getString(WeftSettings.usageCountedDay), isNull);

        for (final yes in [true, false]) {
          a.earlier(yes: true);
          b.answer(yes: yes);
          b.settings.setString(WeftSettings.usageCountedDay, '2027-01-05');
          await restore();
          expect(b.consent, yes ? UsageConsent.dailyCount : UsageConsent.none);
          expect(
            b.settings.getString(WeftSettings.usageCountedDay),
            '2027-01-05',
          );
        }
      });

      test('a new device gets the yes from before', () async {
        a.earlier(yes: true);
        await restore();
        expect(b.stats, 'true');
      });
    });
  }
}

class _Device {
  _Device(
    String id,
    Map<String, Map<String, Object?>> server,
    int Function() now,
  ) : stores = WeftStores.inMemory() {
    _sync = DeviceSync(
      channel: _Channel(server),
      local: StoreSyncLocal(
        stores,
        onSettingsChanged: () {},
        onMergesChanged: () {},
      ),
      deviceId: id,
      now: now,
    );
  }

  final WeftStores stores;
  late final DeviceSync _sync;

  SettingsStore get settings => stores.settings;
  String? get stats => settings.getString(WeftSettings.usageStats);

  /// An answer as every version up to 1.0.53 writes it.
  void earlier({required bool yes}) => settings
    ..setBool(WeftSettings.usageStatsAsked, value: true)
    ..setBool(WeftSettings.usageStats, value: yes);

  /// The answer to the question asked now, or the switch.
  void answer({required bool yes}) => answerUsageStats(settings, allowed: yes);
  UsageConsent get consent => UsageConsent.of(settings);

  Future<void> sync() async => expect(await _sync.run(), SyncOutcome.synced);
}

class _Channel implements SyncChannel {
  _Channel(this._data);

  final Map<String, Map<String, Object?>> _data;

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => _data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => _data[type];

  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      _data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
}
