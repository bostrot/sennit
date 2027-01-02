import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/stores.dart';
import 'package:weft_store/weft_store.dart';

/// What a cold start spends before the auth gate will draw anything.
///
/// [WeftStores.open] is the future the gate holds its splash on, so every
/// millisecond in here is a millisecond of blank screen. The keys it collects
/// are for transcription, embeddings and the optional integrations — nothing
/// the inbox draws with — which is what makes *how* they are fetched the only
/// interesting thing about them.
void main() {
  /// A [SecretStore] that answers from a map after a beat, and remembers how
  /// many reads were in flight at the busiest moment.
  ///
  /// The delay is the whole instrument: with the reads issued one after
  /// another the peak can never exceed one, however long each takes.
  late _RecordingSecrets secrets;

  const values = {
    SecretStore.embeddingApiKey: 'embedding',
    SecretStore.transcriptionApiKey: 'transcription',
    SecretStore.homeAssistantToken: 'home-assistant',
    SecretStore.paperlessToken: 'paperless',
    SecretStore.llmApiKey: 'llm',
    SecretStore.calendarIcsUrl: 'https://calendar.example/private.ics',
    SecretStore.personMemory: '{"version":1,"notes":{}}',
    SecretStore.sennitAiKey: 'sennit-ai',
    SecretStore.sennitAiFreeKey: 'sennit-ai-free',
  };

  setUp(() => secrets = _RecordingSecrets(values));

  test('asks the keychain for every secret at once', () async {
    final stores = await WeftStores.open(
      directoryOverride: ':memory:',
      secretStore: secrets,
    );
    addTearDown(stores.dispose);

    expect(secrets.reads.toSet(), values.keys.toSet());
    // Nine, not one. One means they went back to being read in a row, which
    // is nine keychain round trips laid end to end in front of the first
    // frame.
    expect(secrets.peakInFlight, values.length);
  });

  test('gives each answer to the field that asked for it', () async {
    // The regression a concurrent read invites and a sequential one cannot
    // have: `Future.wait` returns a list in call order, and a list read back
    // in the wrong order hands the user's Home Assistant token to the
    // transcription endpoint. Every value here is distinct so a swap shows.
    final stores = await WeftStores.open(
      directoryOverride: ':memory:',
      secretStore: secrets,
    );
    addTearDown(stores.dispose);

    expect(stores.embeddingApiKey, 'embedding');
    expect(stores.transcriptionApiKey, 'transcription');
    expect(stores.homeAssistantToken, 'home-assistant');
    expect(stores.paperlessToken, 'paperless');
    expect(stores.llmApiKey, 'llm');
    expect(stores.calendarIcsUrl, 'https://calendar.example/private.ics');
    expect(stores.personMemory, '{"version":1,"notes":{}}');
    expect(stores.sennitAiKey, 'sennit-ai');
    expect(stores.sennitAiFreeKey, 'sennit-ai-free');
  });

  test('a keychain with nothing in it opens the stores anyway', () async {
    final stores = await WeftStores.open(
      directoryOverride: ':memory:',
      secretStore: _RecordingSecrets(const {}),
    );
    addTearDown(stores.dispose);

    expect(stores.embeddingApiKey, isNull);
    expect(stores.llmApiKey, isNull);
    // A fresh install still has a database, and the gate still opens on it.
    expect(stores.settings.getBool('never.set'), isFalse);
  });

  test('a keychain that refuses fails the bootstrap, once', () async {
    // The startup-error screen is driven by this future rejecting. Reading the
    // nine together must not turn one refusal into eight unhandled errors
    // alongside it — `Future.wait` listens to all nine, so it does not.
    final failing = _RecordingSecrets(
      values,
      failOn: SecretStore.paperlessToken,
    );

    await expectLater(
      WeftStores.open(
        directoryOverride: ':memory:',
        secretStore: failing,
        mayStartOver: true,
      ),
      throwsA(isA<StateError>()),
    );
    // The refusal did not stop the others being asked, which is what makes it
    // one failed bootstrap rather than a partially-read one on the next tick.
    expect(failing.reads.toSet(), values.keys.toSet());
  });

  group('across starts', () {
    const link = 'https://calendar.example/private.ics';
    late Directory directory;
    late String database;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('weft-stores-');
      database = p.join(directory.path, 'weft.db');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    Future<WeftStores> start(
      _RecordingSecrets keychain, {
      bool background = false,
    }) => WeftStores.open(
      directoryOverride: database,
      secretStore: keychain,
      mayStartOver: !background,
    );

    test('links stored by an older version are read and noted', () async {
      // As every version since 1.0.6 left them: one entry, no list of names.
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.lostSecrets, isEmpty);
      expect(KeptSecrets(stores.settings).names, {SecretStore.calendarIcsUrl});
      expect(
        stores.settings.getString(KeptSecrets.settingKey),
        isNot(contains('calendar.example')),
      );
    });

    test('a failed read is an error, and the links are still there', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      (await start(keychain)).dispose();
      keychain.failOn = SecretStore.calendarIcsUrl;
      await expectLater(start(keychain), throwsStateError);
      keychain.failOn = null;
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.lostSecrets, isEmpty);
    });

    test('one damaged entry opens the app and is told as lost', () async {
      final keychain = _RecordingSecrets({
        SecretStore.calendarIcsUrl: link,
        SecretStore.llmApiKey: 'llm',
      })..damaged.add(SecretStore.calendarIcsUrl);
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.llmApiKey, 'llm');
      expect(stores.calendarIcsUrl, isNull);
      expect(stores.calendarLinksLost, isTrue);
    });

    test('an entry that is simply gone is told as lost, once added again it '
        'is not', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      (await start(keychain)).dispose();
      keychain.values.clear();
      var stores = await start(keychain);
      expect(stores.calendarLinksLost, isTrue);
      await stores.setCalendarIcsUrl(link);
      expect(stores.calendarLinksLost, isFalse);
      stores.dispose();
      stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.calendarLinksLost, isFalse);
    });

    test('links the user removed are not told as lost', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      var stores = await start(keychain);
      await stores.setCalendarIcsUrl(null);
      stores.dispose();
      stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, isNull);
      expect(stores.calendarLinksLost, isFalse);
    });

    test('links the keychain did not keep are not shown as saved', () async {
      final keychain = _RecordingSecrets({})..dropWrites = true;
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      await expectLater(stores.setCalendarIcsUrl(link), throwsStateError);
      expect(stores.calendarIcsUrl, isNull);
    });

    test('a silent keychain is a wait, never a refusal', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link})
        ..silent = true;
      for (var i = 0; i < 4; i++) {
        await expectLater(
          WeftStores.open(
            directoryOverride: database,
            secretStore: keychain,
            patience: const Duration(milliseconds: 20),
          ),
          throwsA(isA<IndexKeyUnavailableException>()),
        );
      }
      expect(keychain.startedOver, 0);
      keychain.silent = false;
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.settings.getJson('secrets.failed_opens'), isNull);
    });

    test('a locked keyring or a held file is a wait as well', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      (await start(keychain)).dispose();
      keychain.unavailable = const SecretsBusy();
      for (var i = 0; i < 4; i++) {
        await expectLater(
          start(keychain),
          throwsA(isA<IndexKeyUnavailableException>()),
        );
      }
      expect(keychain.startedOver, 0);
      keychain.unavailable = null;
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.lostSecrets, isEmpty);
      expect(stores.settings.getJson('secrets.failed_opens'), isNull);
    });

    group('with something still to be erased', () {
      late _RecordingSecrets keychain;

      setUp(() async {
        keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
        final stores = await start(keychain);
        stores.settings.setString('saved', 'before');
        stores.db.raw.execute(
          'CREATE TRIGGER stuck BEFORE DELETE ON settings '
          "BEGIN SELECT RAISE(ABORT, 'full'); END",
        );
        await expectLater(
          stores.db.erase(),
          throwsA(isA<IndexEraseException>()),
        );
        stores.dispose();
        keychain.reads.clear();
      });

      Future<WeftStores> startApp() => WeftStores.open(
        directoryOverride: database,
        secretStore: keychain,
        encryptOld: true,
        mayStartOver: true,
        finishErase: (_) => const [],
      );

      void makeRoom() {
        final db = WeftDatabase.openAt(database);
        db.raw.execute('DROP TRIGGER stuck');
        db.dispose();
      }

      test('the app finishes it before it reads anything', () async {
        makeRoom();
        final stores = await startApp();
        addTearDown(stores.dispose);
        expect(keychain.readsBeforeErase, 0);
        expect(keychain.values, isEmpty);
        expect(stores.calendarIcsUrl, isNull);
        expect(stores.lostSecrets, isEmpty);
        expect(stores.settings.getString('saved'), isNull);
        expect(stores.db.eraseOwed, isFalse);
      });

      test('it stays owed where nobody sees to the Matrix session', () async {
        makeRoom();
        final stores = await WeftStores.open(
          directoryOverride: database,
          secretStore: keychain,
          encryptOld: true,
        );
        addTearDown(stores.dispose);
        expect(stores.db.eraseOwed, isTrue);
      });

      test('a keychain that never opens again is still started over', () async {
        makeRoom();
        keychain.broken = true;
        for (var i = 0; i < 3; i++) {
          expect(keychain.startedOver, 0);
          await expectLater(startApp(), throwsStateError);
          // An hour passes.
          final db = WeftDatabase.openAt(database);
          final settings = SettingsStore(db);
          final opens = settings.getJson('secrets.failed_opens');
          if (opens != null) {
            expect(opens['count'], i + 1);
            settings.setJson('secrets.failed_opens', {
              ...opens,
              'first': DateTime.parse(
                '${opens['first']}',
              ).subtract(const Duration(hours: 1)).toIso8601String(),
            });
          }
          db.dispose();
        }
        expect(keychain.startedOver, 1);
        keychain.broken = false;
        final stores = await startApp();
        addTearDown(stores.dispose);
        expect(stores.db.eraseOwed, isFalse);
      });

      test('the secrets go although the index still cannot', () async {
        final stores = await startApp();
        addTearDown(stores.dispose);
        expect(keychain.values, isEmpty);
        expect(stores.db.eraseOwed, isTrue);
      });

      test('a background start leaves it to the app', () async {
        makeRoom();
        await expectLater(start(keychain), throwsA(isA<IndexEraseException>()));
        expect(keychain.reads, isEmpty);
        expect(keychain.values, isNotEmpty);
      });
    });

    group('screenshots stay blocked through an erasing', () {
      Future<WeftStores> startApp() => WeftStores.open(
        directoryOverride: database,
        secretStore: _RecordingSecrets({}),
        encryptOld: true,
        mayStartOver: true,
        finishErase: (_) => const [],
      );

      /// The index is emptied, something else is not, and the app is gone
      /// before it does anything more.
      Future<void> eraseHalf(WeftDatabase db) async {
        await expectLater(
          db.erase(also: [() async => throw StateError('held')]),
          throwsA(isA<IndexEraseException>()),
        );
        db.dispose();
      }

      for (final blocked in [true, false]) {
        test('that was stopped halfway, as they were: $blocked', () async {
          final db = WeftDatabase.openAt(database);
          SettingsStore(db)
            ..setBool(WeftSettings.screenShieldDefault, value: !blocked)
            ..setBool(WeftSettings.screenShield, value: blocked);
          await eraseHalf(db);

          final stores = await startApp();
          addTearDown(stores.dispose);
          expect(stores.db.eraseOwed, isFalse);
          expect(stores.settings.screenShieldOn, blocked);
        });
      }

      test('that takes an unreadable index along', () async {
        final db = WeftDatabase.openAt(database);
        await eraseHalf(db);
        final aside = File(
          '$database.unreadable-${DateTime.now().millisecondsSinceEpoch}',
        )..writeAsStringSync('unreadable');

        final stores = await startApp();
        addTearDown(stores.dispose);
        expect(stores.db.eraseOwed, isFalse);
        expect(aside.existsSync(), isFalse);
        expect(stores.settings.screenShieldOn, isTrue);
      });
    });

    test('without a secret service the app opens', () async {
      final keychain = _RecordingSecrets({})
        ..unavailable = const SecretServiceMissing();
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.llmApiKey, isNull);
      expect(stores.lostSecrets, isEmpty);
    });

    test('what a missing secret service kept is not taken for removed, and is '
        'there again with it', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      (await start(keychain)).dispose();
      keychain.unavailable = const SecretServiceMissing();
      for (var i = 0; i < 2; i++) {
        final without = await start(keychain);
        expect(without.calendarIcsUrl, isNull);
        // Which is what keeps device sync from passing on a removal.
        expect(without.lostSecrets, {SecretStore.calendarIcsUrl});
        without.dispose();
      }
      keychain.unavailable = null;
      final stores = await start(keychain);
      addTearDown(stores.dispose);
      expect(stores.calendarIcsUrl, link);
      expect(stores.lostSecrets, isEmpty);
    });

    test('an index that takes no writes is closed again', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link});
      final other = WeftDatabase.openAt(database);
      other.raw.execute('BEGIN IMMEDIATE');
      await expectLater(
        start(keychain, background: true),
        throwsA(isA<Exception>()),
      );
      other.raw.execute('ROLLBACK');
      other.dispose();
      // SQLite takes its log away with the last connection.
      expect(File('$database-wal').existsSync(), isFalse);
    });

    test('a keychain that refuses is only started over when it keeps refusing '
        'for a while', () async {
      final keychain = _RecordingSecrets({SecretStore.calendarIcsUrl: link})
        ..failOn = SecretStore.calendarIcsUrl;
      for (var i = 0; i < 5; i++) {
        await expectLater(start(keychain), throwsStateError);
      }
      expect(keychain.startedOver, 0, reason: 'five times within a moment');

      final db = WeftDatabase.openAt(database);
      SettingsStore(db).setJson('secrets.failed_opens', {
        'first': DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 1))
            .toIso8601String(),
        'count': 5,
      });
      db.dispose();
      // Never by a background start, which counts as nothing either.
      for (var i = 0; i < 3; i++) {
        await expectLater(
          start(keychain, background: true),
          throwsA(isA<IndexKeyUnavailableException>()),
        );
      }
      expect(keychain.startedOver, 0);
      final after = WeftDatabase.openAt(database);
      expect(SettingsStore(after).getJson('secrets.failed_opens')?['count'], 5);
      after.dispose();
      await expectLater(start(keychain), throwsStateError);
      expect(keychain.startedOver, 1);
    });
  });
}

class _RecordingSecrets extends SecretStore {
  _RecordingSecrets(Map<String, String> values, {this.failOn})
    : values = {...values};

  final Map<String, String> values;
  final Set<String> damaged = {};
  bool dropWrites = false;
  bool silent = false;
  SecretsUnavailable? unavailable;

  /// Nothing in it can be read or removed any more.
  bool broken = false;
  int startedOver = 0;

  /// The key whose read throws, standing in for a locked or broken keychain.
  String? failOn;

  final List<String> reads = [];

  int _inFlight = 0;
  int peakInFlight = 0;

  @override
  Future<String?> read(String key) async {
    reads.add(key);
    if (silent) return Completer<String?>().future;
    if (unavailable case final unavailable?) throw unavailable;
    if (broken) throw StateError('keychain broken');
    _inFlight++;
    if (_inFlight > peakInFlight) peakInFlight = _inFlight;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    _inFlight--;
    if (key == failOn) throw StateError('keychain unavailable');
    if (damaged.contains(key)) throw SecretDamaged(key);
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    if (dropWrites) return;
    damaged.remove(key);
    if (value == null || value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> startOver() async => startedOver++;

  int? readsBeforeErase;

  @override
  Future<void> deleteAll() async {
    if (broken) throw StateError('keychain broken');
    readsBeforeErase ??= reads.length;
    values.clear();
  }
}
