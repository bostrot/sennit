import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:weft_backup/weft_backup.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/src/index_file_native.dart';
import 'package:weft_store/src/index_key.dart';
import 'package:weft_store/weft_store.dart';

const _said = 'Zwetschgenkuchen at noon';
const _word = 'Zwetschgenkuchen';

class _Keys implements IndexKeyStore {
  String? key;
  bool locked = false;
  bool forgets = false;
  int writes = 0;

  /// Holds every answer back until it completes.
  Completer<void>? silence;

  @override
  Future<String?> read() async {
    await silence?.future;
    if (locked) throw StateError('locked');
    return key;
  }

  @override
  Future<void> write(String value) async {
    if (locked) throw StateError('locked');
    writes++;
    if (!forgets) key = value;
  }
}

/// A key store in a file, as slow as a real one, for isolates to share.
class _FileKeys implements IndexKeyStore {
  _FileKeys(this.directory);

  final String directory;

  @override
  Future<String?> read() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final file = File('$directory/key');
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  @override
  Future<void> write(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    File('$directory/key').writeAsStringSync(key);
    File('$directory/writes').writeAsStringSync('x', mode: FileMode.append);
  }
}

Future<bool> _openWithFileKeys(String directory) async {
  final db = await WeftDatabase.open(
    directoryOverride: directory,
    keys: _FileKeys(directory),
    convert: true,
  );
  final encrypted = db.encrypted;
  db.dispose();
  return encrypted;
}

/// Opens [path] at [start], so several isolates do it together.
///
/// Again while it is locked, as [openIndexFile] does for the app: on Linux
/// SQLite now and then says so at once, whatever the busy timeout.
int _openPlainAt(String path, DateTime start) {
  while (DateTime.now().isBefore(start)) {}
  final waited = Stopwatch()..start();
  while (true) {
    try {
      final db = WeftDatabase.openAt(path);
      final version = db.schemaVersion;
      db.dispose();
      return version;
    } on SqliteException catch (error) {
      if (error.resultCode != SqlError.SQLITE_BUSY) rethrow;
      if (waited.elapsed > const Duration(seconds: 5)) rethrow;
    }
    sleep(const Duration(milliseconds: 10));
  }
}

void _fill(WeftDatabase db, {int messages = 300}) {
  SearchStore(db).indexMessages(
    [
      for (var i = 0; i < messages; i++)
        WeftMessage(
          eventId: '\$event_$i',
          roomId: '!room:example.org',
          network: ChatNetwork.whatsapp,
          senderId: '@peer:example.org',
          senderName: 'Peer',
          timestamp: DateTime.utc(2026, 8, 15).add(Duration(minutes: i)),
          kind: MessageKind.text,
          isOwn: false,
          body: i == 7 ? _said : 'Message number $i about the plan',
        ),
    ],
    chatId: 'chat',
    chatTitle: 'Peer',
  );
  SettingsStore(db).setString('saved.\$event_7', _said);
}

void _expectFilled(WeftDatabase db, {int messages = 300}) {
  expect(SearchStore(db).indexedCount, messages);
  expect(SettingsStore(db).getString('saved.\$event_7'), _said);
  expect(
    db.raw.select('SELECT rowid FROM search_fts WHERE search_fts MATCH ?', [
      _word,
    ]),
    hasLength(1),
  );
}

Object? _integrity(WeftDatabase db) =>
    db.raw.select('PRAGMA integrity_check').first.values.first;

/// Leaves [path] as a process does that is killed while it writes: half a
/// transaction in the file and the way back in its journal.
void _cutOffWrite(String path, {String? key}) {
  final db = sqlite3.open(path);
  if (key != null) {
    db
      ..execute("PRAGMA cipher = 'chacha20'")
      ..execute("PRAGMA key = 'raw:$key'");
  }
  db
    ..execute('PRAGMA journal_mode = DELETE')
    ..execute('PRAGMA cache_size = 5')
    ..execute('BEGIN')
    ..execute("UPDATE search_message SET body = 'half ' || hex(zeroblob(400))");
  final file = File(path).readAsBytesSync();
  final journal = File('$path-journal').readAsBytesSync();
  db.close();
  File(path).writeAsBytesSync(file);
  File('$path-journal').writeAsBytesSync(journal);
}

/// The files under [directory] that hold [text] as it is.
List<String> _readable(Directory directory, String text) {
  final needles = [
    latin1.decode(utf8.encode(text)),
    // The search index keeps words in lower case.
    text.toLowerCase(),
  ];
  return [
    for (final file in directory.listSync(recursive: true).whereType<File>())
      if (needles.any(latin1.decode(file.readAsBytesSync()).contains))
        p.basename(file.path),
  ];
}

Set<String> _names(Directory directory) => {
  for (final entity in directory.listSync()) p.basename(entity.path),
};

void main() {
  late Directory directory;
  late _Keys keys;
  late String path;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('index-file');
    path = p.join(directory.path, 'weft.db');
    keys = _Keys();
  });
  tearDown(() {
    debugOnIndexConversionStep = null;
    directory.deleteSync(recursive: true);
  });

  Future<WeftDatabase> open({
    bool convert = true,
    Directory? at,
    Duration patience = kKeyStorePatience,
  }) => WeftDatabase.open(
    directoryOverride: (at ?? directory).path,
    keys: keys,
    convert: convert,
    patience: patience,
  );

  void writePlain({int messages = 300}) {
    final db = WeftDatabase.openAt(path);
    _fill(db, messages: messages);
    db.dispose();
  }

  group('a new index', () {
    test('is encrypted, and no file holds what was written', () async {
      final db = await open(convert: false);
      expect(db.encrypted, isTrue);
      _fill(db);
      // While it is open the text is in the write-ahead log.
      expect(_names(directory), contains('weft.db-wal'));
      expect(_readable(directory, _word), isEmpty);
      db.raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      expect(_readable(directory, _word), isEmpty);
      db.dispose();
      expect(_readable(directory, _word), isEmpty);

      final again = await open();
      _expectFilled(again);
      again.dispose();
      expect(keys.writes, 1);
    });

    test('the search for readable text does find it unencrypted', () {
      writePlain();
      expect(_readable(directory, _word), ['weft.db']);
    });

    test('stays unencrypted where no key can be kept', () async {
      for (final broken in [_Keys()..locked = true, _Keys()..forgets = true]) {
        keys = broken;
        final db = await open();
        expect(db.encrypted, isFalse);
        db.dispose();
      }
    });

    test('opened at the same moment by two gets its tables once', () async {
      // Once is luck: whichever is a little later finds it done.
      for (var round = 0; round < 20; round++) {
        final file = p.join(directory.path, 'both-$round.db');
        sqlite3.open(file)
          ..execute('PRAGMA journal_mode = WAL')
          ..close();
        final start = DateTime.now().add(const Duration(milliseconds: 60));
        final versions = await Future.wait([
          for (var i = 0; i < 4; i++)
            Isolate.run(() => _openPlainAt(file, start)),
        ]);
        expect(versions.toSet(), hasLength(1));
      }
    });

    test('opened from several isolates at once gets one key', () async {
      // Once is luck here too.
      for (var round = 0; round < 10; round++) {
        final path = p.join(directory.path, 'round-$round');
        Directory(path).createSync();
        final results = await Future.wait([
          for (var i = 0; i < 4; i++)
            Isolate.run(() => _openWithFileKeys(path)),
        ]);
        expect(results, everyElement(isTrue));
        expect(File('$path/writes').readAsStringSync(), 'x');
      }
    });
  });

  group('an index from before encryption', () {
    test('is converted whole and leaves nothing readable', () async {
      writePlain();
      final progress = <double>[];
      final db = await WeftDatabase.open(
        directoryOverride: directory.path,
        keys: keys,
        convert: true,
        onProgress: progress.add,
      );
      expect(db.encrypted, isTrue);
      _expectFilled(db);
      expect(progress.first, 0);
      expect(_readable(directory, _word), isEmpty);
      db.dispose();
      expect(_names(directory), {'weft.db', 'weft.db.lock'});
      expect(_readable(directory, _word), isEmpty);
    });

    test('keeps what search by meaning made, and what still waits', () async {
      writePlain();
      const model = 'model';
      List<List<Object?>> rows(WeftDatabase db, String table) => [
        for (final row in db.raw.select(
          'SELECT * FROM $table ORDER BY message_rowid',
        ))
          row.values,
      ];
      final plain = WeftDatabase.openAt(path);
      final store = SearchStore(plain);
      final done = store.nextEmbeddingBatch(limit: 100);
      for (final (i, item) in done.indexed) {
        store.saveEmbedding(
          rowId: item.rowId,
          vector: Int8List.fromList([i - 50, 127, -128, 0]),
          model: model,
        );
      }
      store.recordEmbeddingFailure(
        store.nextEmbeddingBatch(limit: 1).single.rowId,
        'refused',
      );
      final embedded = rows(plain, 'search_embedding');
      final queued = rows(plain, 'embedding_queue');
      expect(embedded, hasLength(100));
      expect(queued, hasLength(200));
      plain.dispose();

      final db = await open();
      expect(db.encrypted, isTrue);
      expect(rows(db, 'search_embedding'), embedded);
      expect(rows(db, 'embedding_queue'), queued);

      // And both go on working: nothing is made twice, the rest is handed out.
      final after = SearchStore(db);
      expect(after.embeddedCount(model), 100);
      expect(after.pendingEmbeddingCount, 200);
      final vectors = await after.streamVectors(model: model).toList();
      expect(vectors.map((v) => v.messageRowId), done.map((d) => d.rowId));
      final next = after.nextEmbeddingBatch(limit: 1).single;
      after.saveEmbedding(rowId: next.rowId, vector: Int8List(4), model: model);
      expect(after.pendingEmbeddingCount, 199);
      db.dispose();
    });

    test('is converted with changes that are still in its log', () async {
      writePlain();
      // A stop with the log not folded in: copy the files while it is open.
      final db = WeftDatabase.openAt(path);
      SettingsStore(db).setString('saved.late', 'Quittengelee');
      final at = Directory(p.join(directory.path, 'copy'))..createSync();
      for (final name in ['weft.db', 'weft.db-wal']) {
        File(p.join(directory.path, name)).copySync(p.join(at.path, name));
      }
      db.dispose();

      final converted = await open(at: at);
      expect(converted.encrypted, isTrue);
      _expectFilled(converted);
      expect(SettingsStore(converted).getString('saved.late'), 'Quittengelee');
      converted.dispose();
      expect(_readable(at, 'Quittengelee'), isEmpty);
    });

    test('is left alone by a start that may not convert', () async {
      writePlain();
      final db = await open(convert: false);
      expect(db.encrypted, isFalse);
      _expectFilled(db);
      db.dispose();
      expect(keys.writes, 0);
    });

    test('is left alone while something else has it open', () async {
      writePlain();
      final other = WeftDatabase.openAt(path);
      final db = await open();
      expect(db.encrypted, isFalse);
      _expectFilled(db);
      db.dispose();
      other.dispose();
      // And is converted on the next start, without a wait.
      final next = await open();
      expect(next.encrypted, isTrue);
      _expectFilled(next);
      next.dispose();
    });

    test(
      'is converted at once when the other side closes on request',
      () async {
        writePlain();
        final other = WeftDatabase.openAt(path);
        final db = await WeftDatabase.open(
          directoryOverride: directory.path,
          keys: keys,
          convert: true,
          beforeConverting: () async => other.dispose(),
        );
        expect(db.encrypted, isTrue);
        _expectFilled(db);
        db.dispose();
      },
    );

    for (final step in IndexConversionStep.values) {
      test('survives a stop after "${step.name}"', () async {
        writePlain();
        // What is on disk at that moment is what a killed app leaves.
        final killed = Directory(p.join(directory.path, 'killed'));
        debugOnIndexConversionStep = (at) {
          if (at != step) return;
          killed.createSync();
          for (final file in directory.listSync().whereType<File>()) {
            file.copySync(p.join(killed.path, p.basename(file.path)));
          }
        };
        (await open()).dispose();
        debugOnIndexConversionStep = null;
        expect(killed.existsSync(), isTrue);

        // A background start comes first, then the app.
        final background = await open(convert: false, at: killed);
        _expectFilled(background);
        background.dispose();
        final app = await open(at: killed);
        expect(app.encrypted, isTrue);
        _expectFilled(app);
        app.dispose();
        expect(_names(killed), {'weft.db', 'weft.db.lock'});
        expect(_readable(killed, _word), isEmpty);
      });

      test('keeps working when "${step.name}" fails, a full disk say, and '
          'tries again later', () async {
        writePlain();
        debugOnIndexConversionStep = (at) {
          if (at == step) {
            throw SqliteException(
              extendedResultCode: SqlError.SQLITE_FULL,
              message: 'database or disk is full',
            );
          }
        };
        final db = await open();
        _expectFilled(db);
        SettingsStore(db).setString('after', 'kept');
        db.dispose();
        debugOnIndexConversionStep = null;
        expect(_names(directory), isNot(contains('weft.db.new')));

        // Not on every start: a large copy that will not fit costs time.
        final soon = await open();
        expect(soon.encrypted, step == IndexConversionStep.swapped);
        soon.dispose();

        final marker = File('$path.retry');
        if (marker.existsSync()) {
          marker.setLastModifiedSync(
            DateTime.now().subtract(const Duration(days: 1)),
          );
        }
        final later = await open();
        expect(later.encrypted, isTrue);
        _expectFilled(later);
        expect(SettingsStore(later).getString('after'), 'kept');
        later.dispose();
        expect(_readable(directory, _word), isEmpty);
      });
    }

    test(
      'is converted although a stopped conversion left its journal',
      () async {
        final before = WeftDatabase.openAt(path);
        _fill(before);
        before.raw.execute('PRAGMA journal_mode = DELETE');
        before.dispose();
        // What a killed process leaves: finished, its header zeroed.
        File('$path-journal').writeAsBytesSync(Uint8List(4616));

        final db = await open();
        expect(db.encryption, IndexEncryption.on);
        _expectFilled(db);
        db.dispose();
        expect(_readable(directory, _word), isEmpty);
      },
    );

    test(
      'is put right when a write was cut off, whatever key exists',
      () async {
        final before = WeftDatabase.openAt(path);
        _fill(before);
        before.dispose();
        _cutOffWrite(path);
        keys.key = newIndexKey();

        final db = await open(convert: false);
        expect(db.encryption, IndexEncryption.pending);
        _expectFilled(db);
        expect(_integrity(db), 'ok');
        db.dispose();
      },
    );

    test('goes back to the original when the copy turns out damaged', () async {
      writePlain();
      final killed = Directory(p.join(directory.path, 'killed'))..createSync();
      debugOnIndexConversionStep = (at) {
        if (at != IndexConversionStep.swapped) return;
        for (final file in directory.listSync().whereType<File>()) {
          file.copySync(p.join(killed.path, p.basename(file.path)));
        }
      };
      (await open()).dispose();
      debugOnIndexConversionStep = null;
      final copy = File(p.join(killed.path, 'weft.db'));
      final bytes = copy.readAsBytesSync()..fillRange(0, 4096, 1);
      copy.writeAsBytesSync(bytes);

      final db = await open(at: killed);
      _expectFilled(db);
      db.dispose();
    });
  });

  group('an encrypted index', () {
    setUp(() async {
      final db = await open();
      _fill(db);
      db.dispose();
    });

    Future<void> expectUntouched(Matcher error) async {
      final before = File(path).readAsBytesSync();
      await expectLater(open(), throwsA(error));
      await expectLater(open(convert: false), throwsA(error));
      expect(File(path).readAsBytesSync(), before);
      expect(_names(directory), {'weft.db', 'weft.db.lock'});
    }

    test('with a locked key store waits for it', () async {
      keys.locked = true;
      await expectUntouched(isA<IndexKeyUnavailableException>());
      keys.locked = false;
      final db = await open();
      _expectFilled(db);
      db.dispose();
    });

    test('with a silent key store gives up waiting, changes nothing and '
        'opens later', () async {
      final before = File(path).readAsBytesSync();
      final key = keys.key;
      keys.silence = Completer();
      await expectLater(
        open(patience: const Duration(milliseconds: 50)),
        throwsA(isA<IndexKeyUnavailableException>()),
      );
      expect(File(path).readAsBytesSync(), before);
      keys.silence!.complete();
      keys.silence = null;
      final db = await open();
      addTearDown(db.dispose);
      _expectFilled(db);
      expect(keys.key, key);
      expect(keys.writes, 1);
    });

    test('without its key says so, and makes no new one', () async {
      final key = keys.key;
      for (final none in [null, '', 'Data has been reset']) {
        keys.key = none;
        await expectUntouched(
          isA<IndexUnreadableException>().having(
            (e) => e.keyMissing,
            'keyMissing',
            isTrue,
          ),
        );
      }
      expect(keys.writes, 1);
      keys.key = key;
      final db = await open();
      _expectFilled(db);
      db.dispose();
    });

    test(
      'keeps the journal of a cut off write until its key is there',
      () async {
        final key = keys.key!;
        _cutOffWrite(path, key: key);

        keys.key = null;
        await expectLater(open(), throwsA(isA<IndexUnreadableException>()));
        keys.locked = true;
        await expectLater(open(), throwsA(isA<IndexKeyUnavailableException>()));

        keys
          ..locked = false
          ..key = key;
        final db = await open();
        _expectFilled(db);
        expect(_integrity(db), 'ok');
        db.dispose();
      },
    );

    test('with another key says so', () async {
      keys.key = newIndexKey();
      await expectUntouched(
        isA<IndexUnreadableException>().having(
          (e) => e.keyMissing,
          'keyMissing',
          isFalse,
        ),
      );
    });

    test('set aside makes room for a new one and is kept a while', () async {
      keys.key = null;
      await WeftDatabase.setAside(directoryOverride: directory.path);
      final db = await open();
      expect(db.encrypted, isTrue);
      expect(SearchStore(db).indexedCount, 0);
      db.dispose();
      Iterable<String> aside() =>
          _names(directory).where((name) => name.contains('.unreadable-'));
      expect(aside(), hasLength(1));

      final old = DateTime.now().subtract(const Duration(days: 31));
      File(
        p.join(directory.path, aside().single),
      ).renameSync('$path.unreadable-${old.millisecondsSinceEpoch}');
      (await open()).dispose();
      expect(aside(), isEmpty);
    });

    test('set aside is deleted when everything is erased', () async {
      await WeftDatabase.setAside(directoryOverride: directory.path);
      final db = await open();
      await db.erase();
      db.dispose();
      expect(_names(directory), {'weft.db', 'weft.db.lock'});
    });

    test('is what an older version refuses, without harming it', () async {
      final before = File(path).readAsBytesSync();
      expect(
        () => WeftDatabase.openAt(path),
        throwsA(
          isA<SqliteException>().having(
            (e) => e.resultCode,
            'code',
            SqlError.SQLITE_NOTADB,
          ),
        ),
      );
      expect(File(path).readAsBytesSync(), before);
    });

    test('erased from the inside still opens', () async {
      final db = await open();
      db.wipe();
      expect(db.encrypted, isTrue);
      db.dispose();
      final again = await open();
      expect(SearchStore(again).indexedCount, 0);
      again.dispose();
    });
  });

  for (final from in ['an unencrypted', 'an encrypted']) {
    for (final into in ['an unencrypted', 'an encrypted']) {
      test(
        'a Sennit backup from $from index restores into $into one',
        () async {
          Future<WeftDatabase> make(String name, String kind) async {
            final at = Directory(p.join(directory.path, name))..createSync();
            final db = await WeftDatabase.open(
              directoryOverride: at.path,
              keys: kind == 'an encrypted' ? _Keys() : null,
            );
            addTearDown(db.dispose);
            expect(db.encrypted, kind == 'an encrypted');
            return db;
          }

          final source = await make('source', from);
          _fill(source);
          final archive = File(p.join(directory.path, 'backup.sennit'));
          await exportArchiveToFile(
            source: StoreBackupSource(database: source),
            passphrase: 'a passphrase',
            target: archive,
            appVersion: '1.0.0',
            createdAt: DateTime.utc(2026, 8, 28),
          );
          final target = await make('target', into);
          final reader = await openArchiveFile(archive, 'a passphrase');
          await importArchive(
            reader: reader,
            sink: StoreBackupSink(database: target),
          );
          await reader.close();
          _expectFilled(target);
        },
      );
    }
  }

  group('erasing', () {
    late WeftDatabase db;
    late List<String> done;

    setUp(() async {
      db = await open();
      _fill(db, messages: 10);
      done = [];
    });
    tearDown(() => db.dispose());

    /// As a full disk does: nothing can be deleted from the index.
    void fillDisk() => db.raw.execute(
      'CREATE TRIGGER stuck BEFORE DELETE ON settings '
      "BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    void makeRoom() => db.raw.execute('DROP TRIGGER stuck');

    Future<void> erase({bool onlyIfOwed = false}) => db.erase(
      onlyIfOwed: onlyIfOwed,
      patience: const Duration(milliseconds: 300),
      also: [() async => done.add('secrets')],
    );

    final owed = throwsA(isA<IndexEraseException>());

    test('that works leaves nothing, and no note', () async {
      await erase();
      expect(done, ['secrets']);
      expect(db.eraseOwed, isFalse);
      expect(SearchStore(db).indexedCount, 0);
      expect(_names(directory), isNot(contains('weft.db.erase')));
    });

    test('carries on past an index that cannot be emptied, and is '
        'finished later', () async {
      fillDisk();
      await expectLater(erase(), owed);
      expect(done, ['secrets']);
      expect(db.eraseOwed, isTrue);
      expect(SearchStore(db).indexedCount, 10);

      // Another start, with the disk as full as before.
      db.dispose();
      db = await open();
      expect(db.eraseOwed, isTrue);
      await expectLater(erase(onlyIfOwed: true), owed);
      expect(db.eraseOwed, isTrue);

      makeRoom();
      await erase(onlyIfOwed: true);
      expect(db.eraseOwed, isFalse);
      expect(SearchStore(db).indexedCount, 0);
      expect(SettingsStore(db).getString('saved.\$event_7'), isNull);
    });

    test('empties the index although something before it failed', () async {
      await expectLater(
        db.erase(also: [() async => throw StateError('held')]),
        owed,
      );
      expect(SearchStore(db).indexedCount, 0);
      expect(db.eraseOwed, isTrue);
    });

    test('that another window has finished spares a new sign-in', () async {
      fillDisk();
      await expectLater(erase(), owed);
      makeRoom();
      final other = await open();
      addTearDown(other.dispose);
      await other.erase(onlyIfOwed: true);
      _fill(other, messages: 10);
      done.clear();
      await erase(onlyIfOwed: true);
      expect(done, isEmpty);
      _expectFilled(other, messages: 10);
    });

    test('is noted once there is room, when there was none at first', () async {
      // A directory in its place that can not be written over.
      final note = Directory('$path.erase')..createSync();
      await expectLater(
        db.erase(
          also: [
            () async => note.deleteSync(),
            () async => throw StateError('held'),
          ],
        ),
        owed,
      );
      expect(db.eraseOwed, isTrue);
    });

    test('that is only owed waits for somebody who holds the lock', () async {
      fillDisk();
      await expectLater(erase(), owed);
      makeRoom();
      done.clear();
      final lock = sqlite3.open('$path.lock')..execute('BEGIN EXCLUSIVE');
      addTearDown(lock.close);
      await expectLater(erase(onlyIfOwed: true), owed);
      expect(done, isEmpty);
      expect(SearchStore(db).indexedCount, 10);
      // One the user has just asked for does not.
      await erase();
      expect(done, ['secrets']);
      expect(db.eraseOwed, isFalse);
    });

    test('notes whose data is to go until all of it is gone', () async {
      fillDisk();
      await expectLater(db.erase(mark: 'abc1'), owed);
      expect(db.eraseMarks, {'abc1'});
      await expectLater(erase(onlyIfOwed: true), owed);
      expect(db.eraseMarks, {'abc1'});
      makeRoom();
      Set<String>? seen;
      await db.erase(
        onlyIfOwed: true,
        also: [() async => seen = db.eraseMarks],
      );
      expect(seen, {'abc1'});
      expect(db.eraseOwed, isFalse);
      expect(db.eraseMarks, isEmpty);
    });

    test('of an index in memory carries on as well', () async {
      final memory = WeftDatabase.openAt(':memory:');
      addTearDown(memory.dispose);
      await expectLater(
        memory.erase(
          also: [
            () async => throw StateError('held'),
            () async => done.add('secrets'),
          ],
        ),
        owed,
      );
      expect(done, ['secrets']);
    });
  });

  test('a failed conversion never prints the key', () async {
    writePlain();
    keys.key = newIndexKey();
    // A directory in the copy's place makes the statement holding it fail.
    Directory('$path.new').createSync();
    final printed = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
    addTearDown(() => debugPrint = original);
    final db = await open();
    _expectFilled(db);
    db.dispose();
    expect(printed, isNotEmpty);
    expect(printed.join(), isNot(contains(keys.key)));
  });
}
