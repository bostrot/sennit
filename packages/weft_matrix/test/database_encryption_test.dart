/// The Matrix database on disk.
///
/// It holds the session's token, this device's encryption keys and the synced
/// messages, so it must not be a plain file wherever a keychain can hold its
/// key. These tests pin the migration from the plain file an existing install
/// has, and what each keychain answer does to it: nobody signed out by the
/// upgrade, nothing deleted while the keychain is merely unreachable.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show OpenDatabaseOptions, databaseFactoryFfi;
import 'package:weft_matrix/weft_matrix.dart';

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

/// One keychain item that several isolates share, as the app and its push
/// handler share the real one. Writing takes [writeDelay], so two first
/// starts can overlap the way they do on a phone.
class _FileKeys implements MatrixDatabaseKeyStore {
  _FileKeys(this.path, {this.writeDelay = Duration.zero});

  final String path;
  final Duration writeDelay;

  @override
  Future<String?> read() async {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  @override
  Future<void> write(String key) async {
    await Future<void>.delayed(writeDelay);
    File(path).writeAsStringSync(key);
  }
}

/// Opens the database in its own isolate and counts the rows of `t`.
Future<String> _openElsewhere(String path, String keyPath, int delayMs) =>
    Isolate.run(() async {
      try {
        final db = await openWeftMatrixDatabase(
          path,
          keys: _FileKeys(keyPath, writeDelay: Duration(milliseconds: delayMs)),
        );
        final rows = await db.rawQuery('SELECT count(*) AS n FROM t');
        await db.close();
        return 'rows ${rows.first['n']}';
      } on Object catch (error) {
        return 'error $error';
      }
    });

const _plainHeader = 'SQLite format 3';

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
    final db = await openWeftMatrixDatabase(path, keys: keys);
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
    debugBeforeMatrixDatabaseSwap = () {
      stopped = true;
      for (final name in [path, '$path.new']) {
        File(name).copySync('$name.kept');
      }
      throw StateError('stopped');
    };
    addTearDown(() => debugBeforeMatrixDatabaseSwap = null);
    final plain = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(plain), ['syt_secret_token']);
    await plain.close();
    expect(stopped, isTrue);
    expect(isPlain(), isTrue);
    expect(File('$path.new').existsSync(), isFalse);

    debugBeforeMatrixDatabaseSwap = null;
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

    final db = await openWeftMatrixDatabase(path, keys: keys);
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
      expect(File('$path.lock').existsSync(), isFalse);
    });
  }

  test('a lock left by a process that died is taken over', () async {
    await plainInstall();
    // No process has this id; a real one that died leaves its own.
    File('$path.lock').writeAsStringSync('-1');

    final keys = _MemoryKeys();
    final db = await openWeftMatrixDatabase(path, keys: keys);
    expect(await secrets(db), ['syt_secret_token']);
    await db.close();
    expect(isPlain(), isFalse);
    expect(File('$path.lock').existsSync(), isFalse);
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
