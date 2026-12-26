import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'database_key.dart';
import 'shared_database.dart';

/// Re-exported so callers (notably tests) don't need their own sqflite
/// dependency just to name a database path.
export 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, inMemoryDatabasePath;

/// Opens the sqflite database that backs `MatrixSdkDatabase`.
///
/// The SDK requires a database to be supplied explicitly on native platforms —
/// `MatrixSdkDatabase.init` throws "You must provide a Database
/// `sqfliteDatabase` for use on native" otherwise.
///
/// The ffi factory is used on every platform rather than the sqflite plugin on
/// mobile and ffi on desktop. It depends only on `package:sqlite3`, whose 3.x
/// releases bundle their own natives through Dart build hooks, so all five
/// targets take one code path with no per-platform plugin registration. The
/// workspace selects its SQLite3MultipleCiphers build, which reads and writes
/// encrypted files when given a key ([hexKey]) and plain ones when not.
///
/// Pass `:memory:` as [path] for a throwaway database in tests.
///
/// Whoever opens it closes it, once, whoever else has it open: see
/// [openSharedDatabase].
Future<Database> openWeftSqfliteDatabase(String path, {String? hexKey}) =>
    openSharedDatabase(path, () => _connect(path, hexKey));

Future<Database> _connect(String path, String? hexKey) async {
  // Idempotent, and cheap enough to call on every open.
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      // Sharing is [openSharedDatabase]'s: the factory's own lets the first
      // user to close it close it for all.
      singleInstance: false,
      // The key has to be the first thing the connection hears: before it,
      // every page of an encrypted file reads as noise.
      onConfigure: hexKey == null
          ? null
          : (db) => db.rawQuery("PRAGMA hexkey = '$hexKey'"),
    ),
  );
  try {
    // Two engines touch this file during a handoff: the background daemon is
    // closing its client while the UI's opens. Without a busy timeout the
    // newcomer's BEGIN IMMEDIATE fails instantly with "database is locked"
    // and the whole app refuses to start; with one it simply waits out the
    // handoff. WAL sharpens the same edge — readers and the writer stop
    // excluding each other at all.
    await db.execute('PRAGMA busy_timeout = 15000');
    if (path != inMemoryDatabasePath) {
      await db.rawQuery('PRAGMA journal_mode = WAL');
    }
    // Reads the schema, which is what fails on a key that does not fit.
    await db.rawQuery('SELECT count(*) FROM sqlite_master');
  } on Object {
    await db.close();
    rethrow;
  }
  return db;
}

/// Opens the Matrix database at [path], encrypted with the key in [keys].
///
/// The file holds the access token, this device's encryption keys and the
/// synced messages, so it is kept encrypted wherever a keychain can hold its
/// key. An install from before encryption has a plain file; it is encrypted in
/// place on the first start that has a key for it, so nobody is signed out
/// and nothing is lost.
///
/// What the keychain answers decides the rest:
///
/// * It cannot be asked (a Linux desktop without a secret service): a plain
///   file stays plain and opens as it always did. An encrypted one is left
///   untouched and the error goes up — a keychain that answers again later
///   still opens it.
/// * It has no key, or one that does not open the file: the file cannot be
///   read by anyone any more. It is removed and a new, empty one made, which
///   leaves the device signed out — the same as a fresh install.
Future<Database> openWeftMatrixDatabase(
  String path, {
  MatrixDatabaseKeyStore? keys,
}) async {
  if (keys == null || path == inMemoryDatabasePath) {
    return openWeftSqfliteDatabase(path);
  }
  // The app and its push handler start at the same moment often enough, and
  // each opens the database on its own. Unserialised, on the first start
  // after the update both found no key, each kept one of its own, one
  // encrypted the file with its key while the keychain ended up holding the
  // other's, and the next open threw the database away as unreadable.
  return _whileHoldingOpenLock(path, () => _openWithKey(path, keys));
}

Future<Database> _openWithKey(String path, MatrixDatabaseKeyStore keys) async {
  final file = File(path);
  final encrypted = file.existsSync() && !_isPlainSqlite(file);

  String? key;
  try {
    key = await keys.read();
  } on Object {
    if (encrypted) rethrow;
    debugPrint('weft: no keychain for the Matrix database; it stays plain');
    return openWeftSqfliteDatabase(path);
  }

  if (key == null || !_isHexKey(key)) {
    if (encrypted) {
      debugPrint('weft: the Matrix database key is gone; starting over');
      await _deleteDatabaseFiles(path);
    }
    final fresh = _newHexKey();
    try {
      await keys.write(fresh);
      // A keychain that takes a key and gives back nothing would lock the
      // file for good on the next start; only a key read back is used.
      if (await keys.read() != fresh) throw StateError('key not kept');
    } on Object {
      debugPrint(
        'weft: the keychain kept no key; the Matrix database stays '
        'plain',
      );
      return openWeftSqfliteDatabase(path);
    }
    key = fresh;
  }

  if (file.existsSync() && _isPlainSqlite(file)) {
    try {
      await _encryptInPlace(path, key);
    } on DatabaseException catch (error) {
      // Another connection still has the plain file open (one from a start
      // whose keychain did not answer), so it cannot be rewritten now. It
      // opens plain this time; the key is kept and a later start encrypts it.
      if (!_isPlainSqlite(file)) rethrow;
      debugPrint('weft: the Matrix database stays plain for now: $error');
      return openWeftSqfliteDatabase(path);
    }
  }

  try {
    return await openWeftSqfliteDatabase(path, hexKey: key);
  } on DatabaseException catch (error) {
    if (!_isNotADatabase(error)) rethrow;
    // The key is there but this file was not made with it.
    debugPrint(
      'weft: the Matrix database does not open with its key; '
      'starting over',
    );
    await _deleteDatabaseFiles(path);
    return openWeftSqfliteDatabase(path, hexKey: key);
  }
}

/// Runs [body] while no other isolate or process is opening the database at
/// [path].
///
/// A lock file beside the database, created exclusively, so it holds across
/// isolates of one process too (record locks do not). It names the process
/// that holds it: one left by a process that has since died is taken over at
/// once, and the holder keeps it fresh, so one not touched for a minute — an
/// isolate that died holding it — is taken over too.
Future<T> _whileHoldingOpenLock<T>(
  String path,
  Future<T> Function() body,
) async {
  final lock = File('$path.lock');
  final owner = '$pid';
  while (true) {
    try {
      lock.parent.createSync(recursive: true);
      lock.createSync(exclusive: true);
      lock.writeAsStringSync(owner, flush: true);
      break;
    } on FileSystemException {
      if (_isStaleLock(lock, owner)) {
        try {
          lock.deleteSync();
        } on FileSystemException {
          // Someone else took it over first.
        }
        continue;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }
  final keepFresh = Timer.periodic(const Duration(seconds: 10), (_) {
    try {
      lock.setLastModifiedSync(DateTime.now());
    } on FileSystemException {
      // Gone already; nothing left to keep fresh.
    }
  });
  try {
    return await body();
  } finally {
    keepFresh.cancel();
    try {
      lock.deleteSync();
    } on FileSystemException {
      // Taken over as stale meanwhile; it is the other holder's now.
    }
  }
}

bool _isStaleLock(File lock, String owner) {
  try {
    final holder = lock.readAsStringSync();
    // Empty: just created, its holder not written yet.
    if (holder.isNotEmpty && holder != owner) return true;
    return DateTime.now().difference(lock.lastModifiedSync()) >
        const Duration(minutes: 1);
  } on FileSystemException {
    // Released between the attempt and this look; try again.
    return false;
  }
}

/// Encrypts a plain database where it lies.
///
/// SQLite3MultipleCiphers rewrites every page in one transaction, so a crash
/// part way leaves the plain file as it was, and the next start tries again
/// with the key already in the keychain. It cannot do this to a database in
/// WAL mode, so the log is folded in and the mode set back first; opening
/// with the key turns WAL on again.
Future<void> _encryptInPlace(String path, String hexKey) async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  try {
    await db.execute('PRAGMA busy_timeout = 15000');
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.rawQuery('PRAGMA journal_mode = DELETE');
    await db.rawQuery("PRAGMA hexrekey = '$hexKey'");
  } finally {
    await db.close();
  }
}

/// Whether [file] starts with SQLite's plain-text header. An encrypted file
/// starts with noise instead; an empty one is treated as plain, which it is.
bool _isPlainSqlite(File file) {
  const magic = 'SQLite format 3\u0000';
  RandomAccessFile? raf;
  try {
    raf = file.openSync();
    final head = raf.readSync(magic.length);
    if (head.isEmpty) return true;
    return String.fromCharCodes(head) == magic;
  } finally {
    raf?.closeSync();
  }
}

/// SQLITE_NOTADB: what a file encrypted with another key reads as.
bool _isNotADatabase(DatabaseException error) =>
    ((error.getResultCode() ?? 0) & 0xff) == 26 ||
    error.toString().contains('not a database');

Future<void> _deleteDatabaseFiles(String path) async {
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$path$suffix');
    if (file.existsSync()) await file.delete();
  }
}

final _hexKeyPattern = RegExp(r'^[0-9a-f]{64}$');

bool _isHexKey(String key) => _hexKeyPattern.hasMatch(key);

/// 256 random bits, as the hex [openWeftSqfliteDatabase] puts in its pragma.
String _newHexKey() {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 32; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
