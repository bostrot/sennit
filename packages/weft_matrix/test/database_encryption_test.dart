/// The Matrix database on disk.
///
/// It holds the session's token, this device's encryption keys and the synced
/// messages, so it must not be a plain file wherever a keychain can hold its
/// key. These tests pin the migration from the plain file an existing install
/// has, and what each keychain answer does to it: nobody signed out by the
/// upgrade, nothing deleted while the keychain is merely unreachable.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show OpenDatabaseOptions, databaseFactoryFfi;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:weft_matrix/weft_matrix.dart';

import 'support/matrix_database_process.dart';

class _MemoryKeys implements MatrixDatabaseKeyStore {
  String? value;
  bool broken = false;
  bool forgetful = false;
  int writes = 0;

  @override
  Future<String?> read() async {
    if (broken) throw StateError('no keychain');
    return value;
  }

  @override
  Future<void> write(String key) async {
    if (broken) throw StateError('no keychain');
    writes++;
    if (!forgetful) value = key;
  }
}

/// Opens the database in its own isolate and counts the rows of `t`.
Future<String> _openElsewhere(String path, String keyPath, int delayMs) =>
    Isolate.run(() async {
      try {
        final db = await openWeftMatrixDatabase(
          path,
          keys: FileKeys(keyPath, writeDelay: Duration(milliseconds: delayMs)),
        );
        final rows = await db.rawQuery('SELECT count(*) AS n FROM t');
        await db.close();
        return 'rows ${rows.first['n']}';
      } on Object catch (error) {
        return 'error $error';
      }
    });

const _plainHeader = 'SQLite format 3';
final _key = 'ab' * 32;

/// Holds the lock for good, waiting for a keychain that never answers.
void _openWithSilentKeychain((String, SendPort) start) {
  final (path, asked) = start;
  unawaited(openWeftMatrixDatabase(path, keys: _SilentKeys(asked)));
}

class _SilentKeys implements MatrixDatabaseKeyStore {
  _SilentKeys(this.asked);

  final SendPort asked;

  /// Listened to for good: an isolate with nothing left to wait for ends by
  /// itself, and its lock with it.
  static final _alive = ReceivePort()..listen((_) {});

  /// Kept, so that the open waiting for it is: a future nobody can complete
  /// any more is garbage, with everything that waits for it, and collecting
  /// the lock's connection lets go of the lock.
  static final _answer = Completer<String?>();

  @override
  Future<String?> read() {
    asked.send(_alive.sendPort);
    return _answer.future;
  }

  @override
  Future<void> write(String key) async {}
}

/// The file system, with one file another program holds open.
final class _HeldFile extends IOOverrides {
  _HeldFile(this.held);

  final String held;

  @override
  File createFile(String path) =>
      path == held ? _Held(super.createFile(path)) : super.createFile(path);
}

class _Held extends Fake implements File {
  _Held(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  bool existsSync() => _file.existsSync();

  @override
  Directory get parent => _file.parent;

  @override
  int lengthSync() => _file.lengthSync();

  @override
  File renameSync(String newPath) =>
      throw FileSystemException('Cannot rename file', path);

  @override
  void deleteSync({bool recursive = false}) =>
      throw FileSystemException('Cannot delete file', path);
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('weft_db_');
    path = p.join(dir.path, 'weft.sqlite');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  bool isPlain() {
    final bytes = File(path).readAsBytesSync();
    return String.fromCharCodes(bytes.take(_plainHeader.length)) ==
        _plainHeader;
  }

  Future<void> writeSecret(Database db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS t (v TEXT)');
    await db.insert('t', {'v': 'syt_secret_token'});
  }

  List<String> filesBeside() =>
      [for (final entity in dir.listSync()) p.basename(entity.path)]..sort();

  void halfEncrypted() {
    for (final suffix in ['', '-journal']) {
      File(
        p.join('test', 'fixtures', 'half_encrypted', 'weft.sqlite$suffix'),
      ).copySync('$path$suffix');
    }
  }

  Future<List<String>> secrets(Database db) async => [
    for (final row in await db.query('t')) row['v']! as String,
  ];

  /// An install from before encryption: a plain file, in WAL mode, with a
  /// row still in the log.
  Future<void> plainInstall() async {
    final db = await openWeftSqfliteDatabase(path);
    await writeSecret(db);
    await db.close();
  }

  test('a new install is encrypted from the start', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(
      path,
      keys: keys,
      onPlain: () => fail('It is encrypted'),
    );
    await writeSecret(db);
    await db.close();

    expect(keys.value, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(isPlain(), isFalse);
    expect(
      File(path).readAsStringSync(encoding: latin1),
      isNot(contains('syt_secret_token')),
    );
  });

  test(
    'an existing plain install is encrypted in place, nothing lost',
    () async {
      await plainInstall();
      expect(isPlain(), isTrue);

      final keys = _MemoryKeys();
      final db = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();

      expect(isPlain(), isFalse);
      for (final suffix in ['', '-wal']) {
        final file = File('$path$suffix');
        if (!file.existsSync()) continue;
        expect(
          file.readAsStringSync(encoding: latin1),
          isNot(contains('syt_secret_token')),
          reason: 'weft.sqlite$suffix',
        );
      }

      // And it opens again with the same key, as on every later start.
      final again = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(again), ['syt_secret_token']);
      await again.close();
      expect(keys.writes, 1);
    },
  );

  test('a migration cut short finishes with the key already kept', () async {
    await plainInstall();
    // The key was written, then the app stopped before the file was touched.
    final keys = _MemoryKeys()..value = 'ab' * 32;

    final db = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isFalse);
    expect(keys.value, 'ab' * 32);
  });

  test('stopped before the encrypted copy is in place, the next start '
      'encrypts, nothing lost', () async {
    await plainInstall();
    final keys = _MemoryKeys();
    // What a kill leaves: the finished copy beside the plain file.
    var stopped = false;
    debugOnMatrixConversionStep = (step) {
      if (step != MatrixConversionStep.closed) return;
      stopped = true;
      for (final name in [path, '$path.new']) {
        File(name).copySync('$name.kept');
      }
      throw StateError('stopped');
    };
    addTearDown(() => debugOnMatrixConversionStep = null);
    final plain = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(plain), ['syt_secret_token']);
    await plain.close();
    expect(stopped, isTrue);
    expect(isPlain(), isTrue);
    expect(File('$path.new').existsSync(), isFalse);

    debugOnMatrixConversionStep = null;
    for (final name in [path, '$path.new']) {
      File('$name.kept').renameSync(name);
    }
    final db = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isFalse);
    expect(File('$path.new').existsSync(), isFalse);
  });

  test('a half-written copy is thrown away, not used', () async {
    await plainInstall();
    File('$path.new').writeAsStringSync('half of a copy');

    final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isFalse);
  });

  test('without a key the encrypted file cannot be opened', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    await db.close();

    await expectLater(openWeftSqfliteDatabase(path), throwsA(anything));
  });

  test('a lost key starts over with an empty database', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    await db.close();
    final lost = keys.value;

    keys.value = null;
    final fresh = await openWeftMatrixDatabase(path, keys: keys);
    final tables = await fresh.query(
      'sqlite_master',
      where: 'name = ?',
      whereArgs: ['t'],
    );
    expect(tables, isEmpty);
    await fresh.close();
    expect(keys.value, isNot(lost));
    expect(isPlain(), isFalse);
  });

  test('a key that does not fit the file starts over', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    await db.close();

    keys.value = 'cd' * 32;
    final fresh = await openWeftMatrixDatabase(path, keys: keys);
    expect(
      await fresh.query('sqlite_master', where: 'name = ?', whereArgs: ['t']),
      isEmpty,
    );
    await fresh.close();
  });

  test('no keychain leaves a plain install plain and readable', () async {
    await plainInstall();
    final keys = _MemoryKeys()..broken = true;

    var toldPlain = false;
    final db = await openWeftMatrixDatabase(
      path,
      keys: keys,
      onPlain: () => toldPlain = true,
    );
    expect(toldPlain, isTrue);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isTrue);
  });

  test('a keychain that keeps nothing leaves the file plain', () async {
    await plainInstall();
    final keys = _MemoryKeys()..forgetful = true;

    final db = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isTrue);
  });

  test('an unreachable keychain never deletes an encrypted file', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    await db.close();

    keys.broken = true;
    await expectLater(
      openWeftMatrixDatabase(path, keys: keys),
      throwsA(isA<StateError>()),
    );

    // Back again, it opens what was there.
    keys.broken = false;
    final again = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(again), ['syt_secret_token']);
    await again.close();
  });

  // A Mac app without its keychain entitlement: reading says there is no such
  // key, and only writing says that there is no keychain.
  test('a keychain that keeps nothing never deletes an encrypted '
      'file', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    await db.close();
    final key = keys.value;

    keys
      ..value = null
      ..forgetful = true;
    await expectLater(
      openWeftMatrixDatabase(path, keys: keys),
      throwsA(isA<StateError>()),
    );

    keys.value = key;
    final again = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(again), ['syt_secret_token']);
    await again.close();
  });

  test('no key store at all keeps the old plain behaviour', () async {
    final db = await openWeftMatrixDatabase(path);
    await writeSecret(db);
    await db.close();
    expect(isPlain(), isTrue);
  });

  // The app and its push handler both opening the plain file of an install
  // from before encryption, on the first start after the update. Each found
  // no key and kept one of its own; the file ended up encrypted with one key
  // and the keychain holding the other, so the next start threw the
  // database away. The second writer's delay walks the overlap through.
  for (final delayMs in const [0, 15, 40, 90]) {
    test('two first starts at once lose nothing (second key write '
        'after ${delayMs}ms)', () async {
      final db = await openWeftSqfliteDatabase(path);
      await db.execute('CREATE TABLE t (v TEXT)');
      final batch = db.batch();
      for (var i = 0; i < 2000; i++) {
        batch.insert('t', {'v': 'syt_secret_token $i'});
      }
      await batch.commit(noResult: true);
      await db.close();
      final keyPath = p.join(dir.path, 'key');

      final both = await Future.wait([
        _openElsewhere(path, keyPath, 0),
        _openElsewhere(path, keyPath, delayMs),
      ]);
      expect(both, ['rows 2000', 'rows 2000']);
      expect(isPlain(), isFalse);
      // The next start, alone, with what the keychain kept.
      expect(await _openElsewhere(path, keyPath, 0), 'rows 2000');
    });
  }

  test('the lock file of an earlier version is no lock, and goes', () async {
    await plainInstall();
    File('$path.lock')
      ..writeAsStringSync('4711')
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));

    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isFalse);
    expect(File('$path.lock').existsSync(), isFalse);
  });

  group('the lock of earlier versions', () {
    File lock() => File('$path.lock');

    test('is waited for while it is fresh', () async {
      await plainInstall();
      lock().writeAsStringSync('4711');
      var over = false;
      final open = openWeftMatrixDatabase(path, keys: _MemoryKeys()).then((db) {
        over = true;
        return db;
      });
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(over, isFalse);
      lock().deleteSync();
      final db = await open;
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
      expect(isPlain(), isFalse);
      expect(lock().existsSync(), isFalse);
    });

    test('left empty by a start that was killed costs no minute', () async {
      await plainInstall();
      lock().createSync();
      final clock = Stopwatch()..start();
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
      expect(isPlain(), isFalse);
      expect(lock().existsSync(), isFalse);
    });

    test('taken over by one of them, the plain file stays', () async {
      await plainInstall();
      debugOnMatrixConversionStep = (step) {
        if (step == MatrixConversionStep.closed) {
          File('$path.lock').writeAsStringSync('4711');
        }
      };
      addTearDown(() => debugOnMatrixConversionStep = null);
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
      expect(isPlain(), isTrue);
      expect(lock().readAsStringSync(), '4711');
    });

    test('that cannot be made means no conversion', () async {
      await plainInstall();
      final keys = _MemoryKeys();
      Directory(lock().path).createSync();
      var begun = false;
      debugOnMatrixConversionStep = (_) => begun = true;
      addTearDown(() => debugOnMatrixConversionStep = null);
      final plain = await openWeftMatrixDatabase(path, keys: keys);
      expect(begun, isFalse);
      expect(await secrets(plain), ['syt_secret_token']);
      await plain.close();
      expect(isPlain(), isTrue);

      Directory(lock().path).deleteSync();
      await (await openWeftMatrixDatabase(path, keys: keys)).close();
      expect(isPlain(), isFalse);
      Directory(lock().path).createSync();
      final db = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
    });
  });

  test('an isolate that dies holding the lock gives it back', () async {
    await plainInstall();
    final asked = ReceivePort();
    final stuck = await Isolate.spawn(_openWithSilentKeychain, (
      path,
      asked.sendPort,
    ));
    await asked.first;
    var over = false;
    final open = openWeftMatrixDatabase(path, keys: _MemoryKeys()).then((db) {
      over = true;
      return db;
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(over, isFalse);
    stuck.kill(priority: Isolate.immediate);
    final db = await open;
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
  });

  test('an open that waits for ever says so instead', () async {
    await plainInstall();
    final patience = matrixDatabaseLockPatience;
    matrixDatabaseLockPatience = const Duration(milliseconds: 200);
    final asked = ReceivePort();
    final stuck = await Isolate.spawn(_openWithSilentKeychain, (
      path,
      asked.sendPort,
    ));
    // Its lock closes only as it ends, and takes the journal with it: the
    // folder must not be deleted before that.
    final ended = ReceivePort();
    stuck.addOnExitListener(ended.sendPort);
    addTearDown(() async {
      matrixDatabaseLockPatience = patience;
      stuck.kill(priority: Isolate.immediate);
      await ended.first;
      // Opens once the isolate has let go of its files, which are deleted
      // next.
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      await db.close();
    });
    await asked.first;
    await expectLater(
      openWeftMatrixDatabase(path, keys: _MemoryKeys()),
      throwsA(isA<TimeoutException>()),
    );
    expect(isPlain(), isTrue);
  });

  // What a completely full disk does: there is no room for one more file.
  group('where no lock can be made', () {
    void noLock() => Directory('$path.opening').createSync();

    test('a plain file opens and stays plain', () async {
      await plainInstall();
      noLock();
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
      expect(isPlain(), isTrue);
    });

    test('an encrypted file opens with its key, and without one stays '
        'where it is', () async {
      final keys = _MemoryKeys();
      final db = await openWeftMatrixDatabase(path, keys: keys);
      await writeSecret(db);
      await db.close();
      File('$path.opening').deleteSync();
      noLock();

      final again = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(again), ['syt_secret_token']);
      await again.close();

      final before = File(path).readAsBytesSync();
      await expectLater(
        openWeftMatrixDatabase(path, keys: _MemoryKeys()),
        throwsA(isA<StateError>()),
      );
      expect(File(path).readAsBytesSync(), before);
    });

    test('a half encrypted file is left alone', () async {
      halfEncrypted();
      noLock();
      await expectLater(
        openWeftMatrixDatabase(path, keys: _MemoryKeys()..value = 'ab' * 32),
        throwsA(isA<StateError>()),
      );
      Directory('$path.opening').deleteSync();
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(await secrets(db), hasLength(300));
      await db.close();
    });
  });

  // 1.0.41 to 1.0.52 encrypted the file where it lies. The two files are what
  // a kill left after the first page was rewritten: the database, and the
  // rollback journal with its pages as they were.
  group('a file left half encrypted', () {
    final rows = [for (var i = 0; i < 300; i++) 'invented row $i'];

    for (final (name, key) in [
      ('with the key it was encrypted with', 'ab' * 32),
      ('with another key', 'cd' * 32),
      ('without a key', null),
    ]) {
      test('is whole again $name', () async {
        halfEncrypted();
        final keys = _MemoryKeys()..value = key;
        final db = await openWeftMatrixDatabase(path, keys: keys);
        expect(await secrets(db), rows);
        await db.close();
        expect(isPlain(), isFalse);
        expect(filesBeside(), ['weft.sqlite', 'weft.sqlite.opening']);

        final again = await openWeftMatrixDatabase(path, keys: keys);
        expect(await secrets(again), rows);
        await again.close();
      });
    }

    test('is whole again without a keychain too', () async {
      halfEncrypted();
      final db = await openWeftMatrixDatabase(
        path,
        keys: _MemoryKeys()..broken = true,
      );
      expect(await secrets(db), rows);
      await db.close();
    });

    test('that was put back before a stop, its journal still there', () async {
      halfEncrypted();
      final whole = '$path.whole';
      for (final suffix in ['', '-journal']) {
        File('$path$suffix').copySync('$whole$suffix');
      }
      final db = await openWeftSqfliteDatabase(whole);
      expect(await secrets(db), rows);
      await db.close();
      File(whole).renameSync(path);

      final opened = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(await secrets(opened), rows);
      await opened.close();
      expect(isPlain(), isFalse);
    });

    test('that cannot be repaired is kept aside, not deleted', () async {
      halfEncrypted();
      // The journal's pages are damaged; its first block still counts.
      final journal = File('$path-journal');
      final bytes = journal.readAsBytesSync();
      journal.writeAsBytesSync([
        ...bytes.take(512),
        for (final byte in bytes.skip(512)) byte ^ 0x5a,
      ]);
      final before = File(path).readAsBytesSync();

      final db = await openWeftMatrixDatabase(
        path,
        keys: _MemoryKeys()..value = 'cd' * 32,
      );
      expect(await db.query('sqlite_master'), isEmpty);
      await db.close();
      final kept = filesBeside().where((name) => name.contains('unreadable'));
      expect(File(p.join(dir.path, kept.first)).readAsBytesSync(), before);
      expect(kept.elementAt(1), '${kept.first}-journal');
    });
  });

  group('a database that does not open', () {
    Future<_MemoryKeys> lost() async {
      final keys = _MemoryKeys();
      final db = await openWeftMatrixDatabase(path, keys: keys);
      await writeSecret(db);
      await db.close();
      return keys;
    }

    test('is kept, and opens again with its key', () async {
      final keys = await lost();
      final key = keys.value;
      keys.value = null;
      await (await openWeftMatrixDatabase(path, keys: keys)).close();

      final kept = filesBeside().singleWhere(
        (name) => name.contains('unreadable'),
      );
      final db = await openWeftSqfliteDatabase(
        p.join(dir.path, kept),
        hexKey: key,
      );
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
    });

    test('and cannot be moved keeps its key and its log', () async {
      final keys = await lost();
      final log = File('$path-wal')..writeAsStringSync('what came last');
      final before = keys.writes;
      keys.value = null;
      await IOOverrides.runWithIOOverrides(
        () => expectLater(
          openWeftMatrixDatabase(path, keys: keys),
          throwsA(isA<FileSystemException>()),
        ),
        _HeldFile(path),
      );
      expect(keys.writes, before);
      expect(log.readAsStringSync(), 'what came last');
      expect(File(path).existsSync(), isTrue);
      expect(filesBeside().where((name) => name.contains('unread')), isEmpty);
    });

    test('is never given up by a background start', () async {
      Future<void> refused(_MemoryKeys keys) async {
        final (files, bytes) = (filesBeside(), File(path).readAsBytesSync());
        final (key, writes) = (keys.value, keys.writes);
        for (var i = 0; i < 2; i++) {
          await expectLater(
            openWeftMatrixDatabase(path, keys: keys, mayStartOver: false),
            throwsA(anything),
          );
        }
        expect(filesBeside(), files);
        expect(File(path).readAsBytesSync(), bytes);
        expect((keys.value, keys.writes), (key, writes));
      }

      final keys = await lost();
      final key = keys.value;
      await refused(keys..value = null);
      await refused(keys..value = 'cd' * 32);
      keys.value = key;
      final db = await openWeftMatrixDatabase(
        path,
        keys: keys,
        mayStartOver: false,
      );
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();

      File(path).deleteSync();
      halfEncrypted();
      final journal = File('$path-journal');
      final whole = journal.readAsBytesSync();
      journal.writeAsBytesSync([
        ...whole.take(512),
        for (final byte in whole.skip(512)) byte ^ 0x5a,
      ]);
      await refused(_MemoryKeys()..value = 'cd' * 32);
    });

    test('goes after thirty days, or when everything is erased', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final month = const Duration(days: 31).inMilliseconds;
      final old = File('$path.unreadable-${now - month}')..createSync();
      final recent = File('$path.unreadable-$now')..createSync();
      await (await openWeftMatrixDatabase(path, keys: _MemoryKeys())).close();
      expect(old.existsSync(), isFalse);
      expect(recent.existsSync(), isTrue);

      await deleteUnreadableMatrixDatabases(path);
      expect(recent.existsSync(), isFalse);
      expect(File(path).existsSync(), isTrue);
    });
  });

  test('a log a stop left behind is not lost', () async {
    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    await writeSecret(db);
    // What is on disk while the app runs: the row is in the log only.
    final stopped = Directory(p.join(dir.path, 'stopped'))..createSync();
    for (final suffix in ['', '-wal']) {
      File('$path$suffix').copySync(p.join(stopped.path, 'weft.sqlite$suffix'));
    }
    await db.close();

    final again = await openWeftMatrixDatabase(
      p.join(stopped.path, 'weft.sqlite'),
      keys: keys,
    );
    expect(await secrets(again), ['syt_secret_token']);
    await again.close();
  });

  test('a copy that cannot be deleted does not stop the start', () async {
    await plainInstall();
    File('$path.new').writeAsStringSync('left over and held open');
    await IOOverrides.runWithIOOverrides(() async {
      final db = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
    }, _HeldFile('$path.new'));
    expect(isPlain(), isTrue);

    final later = await openWeftMatrixDatabase(path, keys: _MemoryKeys());
    expect(await secrets(later), ['syt_secret_token']);
    await later.close();
    expect(isPlain(), isFalse);
  });

  group('the original stays when the copy', () {
    /// Changes the copy at [at] and expects the plain file to be kept.
    Future<void> tampered(
      MatrixConversionStep at,
      void Function(String copy) change,
    ) async {
      final db = await openWeftSqfliteDatabase(path);
      await writeSecret(db);
      await db.insert('t', {'v': 'second'});
      await db.close();
      var changed = false;
      debugOnMatrixConversionStep = (step) {
        if (step != at) return;
        change('$path.new');
        changed = true;
      };
      addTearDown(() => debugOnMatrixConversionStep = null);
      final opened = await openWeftMatrixDatabase(
        path,
        keys: _MemoryKeys()..value = _key,
      );
      expect(changed, isTrue);
      expect(await secrets(opened), ['syt_secret_token', 'second']);
      await opened.close();
      expect(isPlain(), isTrue);
      expect(File('$path.new').existsSync(), isFalse);
    }

    void Function(String) sql(String statement) => (copy) {
      sqlite.sqlite3.open(copy)
        ..execute("PRAGMA hexkey = '$_key'")
        ..execute(statement)
        ..close();
    };

    for (final (name, statement) in [
      ('lacks a row', "DELETE FROM t WHERE v = 'second'"),
      ('has another value', "UPDATE t SET v = 'other' WHERE v = 'second'"),
      ('lacks a table', 'DROP TABLE t'),
      ('has another version', 'PRAGMA user_version = 7'),
    ]) {
      test(name, () => tampered(MatrixConversionStep.copied, sql(statement)));
    }

    test('is damaged', () async {
      await tampered(MatrixConversionStep.copied, (copy) {
        final bytes = File(copy).readAsBytesSync();
        bytes[bytes.length - 100] ^= 1;
        File(copy).writeAsBytesSync(bytes);
      });
    });

    test('is gone', () async {
      for (final step in MatrixConversionStep.values) {
        if (File(path).existsSync()) File(path).deleteSync();
        await tampered(step, (copy) => File(copy).deleteSync());
      }
    });

    test('was replaced after it was compared', () async {
      await tampered(
        MatrixConversionStep.closed,
        (copy) => File(copy)
          ..deleteSync()
          ..createSync(),
      );
    });
  });

  test(
    'a plain file still open elsewhere opens plain, encrypted later',
    () async {
      await plainInstall();
      // A connection from a start whose keychain did not answer.
      final other = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await other.rawQuery('SELECT count(*) FROM t');

      final keys = _MemoryKeys();
      final db = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(db), ['syt_secret_token']);
      await db.close();
      await other.close();
      expect(isPlain(), isTrue);
      expect(keys.value, isNotNull);

      final later = await openWeftMatrixDatabase(path, keys: keys);
      expect(await secrets(later), ['syt_secret_token']);
      await later.close();
      expect(isPlain(), isFalse);
    },
  );
}
