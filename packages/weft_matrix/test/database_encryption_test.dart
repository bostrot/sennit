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

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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

  test('no key store at all keeps the old plain behaviour', () async {
    final db = await openWeftMatrixDatabase(path);
    await writeSecret(db);
    await db.close();
    expect(isPlain(), isTrue);
  });
}
