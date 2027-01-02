// Without Flutter, so that a test can run this in processes of their own.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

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
/// key. An install from before encryption has a plain file; it is replaced by
/// an encrypted copy on the first start that has a key for it, so nobody is
/// signed out and nothing is lost.
///
/// What the keychain answers decides the rest:
///
/// * It cannot be asked (a Linux desktop without a secret service): a plain
///   file stays plain and opens as it always did. An encrypted one is left
///   untouched and the error goes up — a keychain that answers again later
///   still opens it.
/// * It has no key and keeps none either (a Mac app signed without its
///   keychain entitlement is told "no such key" and not "no keychain"): as if
///   it could not be asked.
/// * It has no key, or one that does not open the file: the file is moved
///   aside, where it stays for thirty days, and a new, empty one made, which
///   leaves the device signed out — the same as a fresh install.
///
/// Without [mayStartOver] that last one is an error instead, and the file stays
/// where it is: a background start has nobody to tell, and what it sees may
/// be a keychain that is only just waking up. A plain or missing file still
/// gets a new key then, as there is nothing the old one would open.
///
/// [log] hears what was done with the file; never a key. [onPlain] is called
/// when it opens unencrypted although there are [keys].
Future<Database> openWeftMatrixDatabase(
  String path, {
  MatrixDatabaseKeyStore? keys,
  void Function(String line) log = print,
  void Function()? onPlain,
  bool mayStartOver = true,
}) async {
  if (keys == null || path == inMemoryDatabasePath) {
    return openWeftSqfliteDatabase(path);
  }
  // The app and its push handler start at the same moment often enough, and
  // a desktop lets the app be started twice; each opens the database on its
  // own. Unserialised, on the first start after the update both found no key,
  // each kept one of its own, one encrypted the file with its key while the
  // keychain ended up holding the other's, and the next open threw the
  // database away as unreadable.
  Future<Database> openPlain() async {
    final db = await openWeftSqfliteDatabase(path);
    onPlain?.call();
    return db;
  }

  final sqlite.Database lock;
  try {
    lock = await _lockOpening(path);
  } on TimeoutException {
    rethrow;
  } on Object catch (error) {
    log('weft: no lock for the Matrix database: ${_describe(error)}');
    return _openAsItIs(path, keys, openPlain);
  }
  _OldLock? oldLock;
  try {
    oldLock = await _OldLock.take(path);
    if (oldLock == null) {
      log('weft: no lock against older versions for the Matrix database');
      return await _openAsItIs(path, keys, openPlain);
    }
    return await _openWithKey(path, keys, log, openPlain, mayStartOver);
  } finally {
    oldLock?.release();
    lock.close();
  }
}

Future<Database> _openWithKey(
  String path,
  MatrixDatabaseKeyStore keys,
  void Function(String line) log,
  Future<Database> Function() openPlain,
  bool mayStartOver,
) async {
  _tidy(path);
  var form = await _look(path);
  var damaged = false;
  if (form == _Form.halfEncrypted) {
    final repaired = await Isolate.run(() => _undoHalfEncryption(path));
    log(
      'weft: the Matrix database was left half encrypted; '
      '${repaired ? 'it is whole again' : 'it does not open without a key'}',
    );
    form = repaired ? _Form.plain : _Form.encrypted;
    // Opening it with the key plays the journal into the file.
    if (!repaired) {
      if (!mayStartOver) {
        throw StateError('The Matrix database is half encrypted');
      }
      damaged = true;
      final aside = _freeAsideName(path);
      for (final suffix in const [..._sidecars, '']) {
        final file = File('$path$suffix');
        if (file.existsSync()) file.copySync('$aside$suffix');
      }
    }
  }
  final encrypted = form == _Form.encrypted;

  String? key;
  try {
    key = await keys.read();
  } on Object {
    if (encrypted) rethrow;
    log('weft: no keychain for the Matrix database; it stays plain');
    return openPlain();
  }

  if (key == null || !_isHexKey(key)) {
    if (encrypted && !mayStartOver) {
      throw StateError('No key for the Matrix database');
    }
    final fresh = _newHexKey();
    // Moved before the new key takes the place of the old one: a file that
    // another program holds cannot be moved, and may still open with that key.
    final aside = encrypted ? _moveAside(path) : null;
    try {
      await keys.write(fresh);
      // A keychain that takes a key and gives back nothing would lock the
      // file for good on the next start; only a key read back is used.
      if (await keys.read() != fresh) throw StateError('key not kept');
    } on Object {
      // A keychain that keeps nothing cannot say that the key is gone, so
      // the file it opens is left alone.
      if (aside != null) {
        _move(aside, path);
        rethrow;
      }
      log(
        'weft: the keychain kept no key; the Matrix database stays '
        'plain',
      );
      return openPlain();
    }
    if (encrypted) {
      log('weft: the Matrix database key is gone; starting over');
    }
    key = fresh;
  }

  if (form == _Form.plain) {
    try {
      await _encrypt(path, key);
    } on Object catch (error) {
      // Another connection still has the plain file open (one from a start
      // whose keychain did not answer), there is no room for a copy, or one
      // from before cannot be removed. It opens plain this time; the key is
      // kept and a later start encrypts it.
      log('weft: the Matrix database was not encrypted: ${_describe(error)}');
      _deleteQuietly('$path$_copySuffix');
    }
    if (await _look(path) == _Form.plain) return openPlain();
  }

  try {
    return await openWeftSqfliteDatabase(path, hexKey: key);
  } on DatabaseException catch (error) {
    if (!_isNotADatabase(error) && !(damaged && _isCorrupt(error))) rethrow;
    if (!mayStartOver) rethrow;
    // The key is there but this file was not made with it.
    log(
      'weft: the Matrix database does not open with its key; '
      'starting over',
    );
    _moveAside(path);
    return openWeftSqfliteDatabase(path, hexKey: key);
  }
}

/// Opens the file as it lies, where there can be no lock: on a full disk, or
/// in a folder that cannot be written to. Nothing is converted, repaired or
/// moved, because another process might be doing just that.
Future<Database> _openAsItIs(
  String path,
  MatrixDatabaseKeyStore keys,
  Future<Database> Function() openPlain,
) async {
  switch (await _look(path)) {
    case _Form.plain:
      return openPlain();
    case _Form.encrypted:
      final key = await keys.read();
      if (key == null || !_isHexKey(key)) {
        throw StateError('No key for the Matrix database');
      }
      return openWeftSqfliteDatabase(path, hexKey: key);
    case _Form.empty || _Form.halfEncrypted:
      throw StateError('The Matrix database cannot be written');
  }
}

// ----------------------------------------------------------------- locking

/// How long an open waits for another process that is opening the file.
@visibleForTesting
Duration matrixDatabaseLockPatience = const Duration(minutes: 5);

/// Takes the lock held while a process or isolate opens, converts or moves
/// the database at [path]; closing it lets go.
///
/// SQLite's own lock on an empty database beside it, as the message index
/// has: it holds between isolates and between processes on every platform, a
/// process that is only suspended keeps it, and the system lets go of it when
/// its holder dies. Up to 1.0.52 a file named the holder's process, and every
/// other process took it for one left by the dead.
Future<sqlite.Database> _lockOpening(String path) async {
  File(path).parent.createSync(recursive: true);
  final lock = sqlite.sqlite3.open('$path$_lockSuffix');
  try {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        lock.execute('BEGIN EXCLUSIVE');
        return lock;
      } on sqlite.SqliteException catch (error) {
        if (error.resultCode != sqlite.SqlError.SQLITE_BUSY) rethrow;
      }
      if (waited.elapsed > matrixDatabaseLockPatience) {
        throw TimeoutException('The Matrix database is being opened elsewhere');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  } on Object {
    lock.close();
    rethrow;
  }
}

/// The lock of 1.0.41 to 1.0.52, which know nothing of [_lockOpening]: one of
/// them, started while this version converts, would convert the same file.
///
/// Theirs is a file named after its holder's process, touched every ten
/// seconds, and they take one that names another process for one left by the
/// dead. An empty one they cannot tell from one just being made, so they wait
/// for it until it has not been touched for a minute. Taken only by whoever
/// has the lock of this version.
class _OldLock {
  _OldLock._(this._file)
    : _touching = Timer.periodic(const Duration(seconds: 10), (_) {
        try {
          if (_isOurs(_file)) _file.setLastModifiedSync(DateTime.now());
        } on FileSystemException {
          // Gone; [isHeld] says so before it matters.
        }
      });

  final File _file;
  final Timer _touching;

  /// Null when it cannot be made.
  static Future<_OldLock?> take(String path) async {
    final file = File('$path$_suffix');
    final waited = Stopwatch()..start();
    final emptyFor = Stopwatch();
    var seen = false;
    var failures = 0;
    while (true) {
      try {
        file.createSync(exclusive: true);
        // One of them that found the file before it dead might be about to
        // delete this one instead.
        if (seen) await Future<void>.delayed(_moment);
        if (!seen || _isOurs(file)) return _OldLock._(file);
        continue;
      } on FileSystemException {
        if (!file.existsSync()) {
          // Let go of between the two looks, or there is no way to make it.
          if (++failures == 5) return null;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          continue;
        }
      }
      seen = true;
      failures = 0;
      try {
        final age = DateTime.now().difference(file.lastModifiedSync()).abs();
        if (!_isOurs(file)) {
          emptyFor
            ..stop()
            ..reset();
        } else {
          emptyFor.start();
        }
        // They write their name at once. One that stays empty is from this
        // version, killed while it had the lock.
        if (age > const Duration(minutes: 1) || emptyFor.elapsed > _moment) {
          file.deleteSync();
          continue;
        }
      } on FileSystemException {
        if (file.existsSync()) return null;
        continue;
      }
      if (waited.elapsed > matrixDatabaseLockPatience) {
        throw TimeoutException('An older version is opening the database');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  static const _suffix = '.lock';
  static const _moment = Duration(milliseconds: 250);

  /// Whether the lock beside [path] is still the one [take] made.
  static bool isHeld(String path) => _isOurs(File('$path$_suffix'));

  static bool _isOurs(File file) => file.existsSync() && file.lengthSync() == 0;

  void release() {
    _touching.cancel();
    try {
      if (_isOurs(_file)) _file.deleteSync();
    } on FileSystemException {
      // The next start takes it for the one it is.
    }
  }
}

// ----------------------------------------------------------------- looking

enum _Form {
  /// Not there, or without content.
  empty,
  plain,
  encrypted,

  /// Neither: it reads as encrypted, and beside it lies the rollback journal
  /// of a change that was stopped. See [_undoHalfEncryption].
  halfEncrypted,
}

/// What lies at [path].
///
/// Asked of SQLite, read-only, and not by reading the file: on Linux, macOS
/// and phones closing a file drops every lock this process has on it, also
/// the ones SQLite holds for another isolate. Read-only, because SQLite plays
/// a journal back as soon as it can write, and with a key that is not the one
/// it was written with that ruins what the journal would have saved.
Future<_Form> _look(String path) async {
  final file = File(path);
  if (!file.existsSync() || file.lengthSync() == 0) return _Form.empty;
  final uri = Uri.file(path).replace(queryParameters: {'mode': 'ro'});
  final waited = Stopwatch()..start();
  while (true) {
    final db = sqlite.sqlite3.open('$uri', uri: true);
    try {
      db.select('SELECT count(*) FROM sqlite_master');
      return _Form.plain;
    } on sqlite.SqliteException catch (error) {
      switch (error.resultCode) {
        case sqlite.SqlError.SQLITE_NOTADB:
          return _Form.encrypted;
        case sqlite.SqlError.SQLITE_READONLY:
          // A journal to play back. SQLite says so only when nobody has the
          // file locked, so looking at it takes no lock away.
          return _startsAsPlain(file) ? _Form.plain : _Form.halfEncrypted;
        case sqlite.SqlError.SQLITE_BUSY:
          if (waited.elapsed > const Duration(seconds: 15)) rethrow;
        default:
          rethrow;
      }
    } finally {
      db.close();
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

bool _startsAsPlain(File file) {
  const magic = 'SQLite format 3\u0000';
  final raf = file.openSync();
  try {
    return String.fromCharCodes(raf.readSync(magic.length)) == magic;
  } finally {
    raf.closeSync();
  }
}

// --------------------------------------------------------------- repairing

/// Brings back a plain database that 1.0.41 to 1.0.52 were stopped while
/// encrypting, and says whether it could.
///
/// Those versions encrypted the file where it lies. A stop after the first
/// page was rewritten and before the rollback journal was gone leaves a file
/// that looks encrypted, while the journal still has every page as it was.
/// Opened without a key, SQLite puts them back. That is tried on a copy, so
/// that a file which is something else after all stays as it is.
bool _undoHalfEncryption(String path) {
  final work = '$path$_repairSuffix';
  sqlite.Database? db;
  try {
    for (final suffix in const ['', '-journal']) {
      File('$path$suffix').copySync('$work$suffix');
    }
    db = sqlite.sqlite3.open(work, mode: sqlite.OpenMode.readWrite);
    if (db.select('PRAGMA integrity_check').first.values.first != 'ok') {
      return false;
    }
    _flush(db);
    db.close();
    db = null;
    // A stop between these two leaves the journal beside the file it
    // restores, and playing it back once more changes nothing.
    File(work).renameSync(path);
    _deleteQuietly('$path-journal', const ['']);
    return true;
  } on sqlite.SqliteException catch (error) {
    if (error.resultCode == sqlite.SqlError.SQLITE_NOTADB ||
        error.resultCode == sqlite.SqlError.SQLITE_CORRUPT) {
      return false;
    }
    rethrow;
  } finally {
    db?.close();
    _deleteQuietly(work);
  }
}

// -------------------------------------------------------------- encrypting

/// The steps of a conversion, in order. A test stops at each.
@visibleForTesting
enum MatrixConversionStep { copied, checked, closed }

/// Called after each step, on whichever isolate runs it.
@visibleForTesting
void Function(MatrixConversionStep step)? debugOnMatrixConversionStep;

/// Replaces a plain database by an encrypted copy of itself.
///
/// The copy is written beside it, compared, flushed to the disk and then
/// renamed over the original, so whenever the app stops there is one whole
/// file: the plain one until the rename, the encrypted one from then on.
/// SQLite3MultipleCiphers can also encrypt where the file lies, and Sennit
/// did that before; see [_undoHalfEncryption].
Future<void> _encrypt(String path, String hexKey) async {
  final hook = debugOnMatrixConversionStep;
  await (hook == null
      ? _encryptOnIsolate(path, hexKey)
      : Future.sync(() => _writeEncryptedCopy(path, hexKey, hook)));
}

/// Apart from [_encrypt], whose test hook cannot be sent along.
Future<void> _encryptOnIsolate(String path, String hexKey) =>
    Isolate.run(() => _writeEncryptedCopy(path, hexKey, null));

void _writeEncryptedCopy(
  String path,
  String hexKey,
  void Function(MatrixConversionStep step)? onStep,
) {
  final target = '$path$_copySuffix';
  final List<int> checked;
  final source = sqlite.sqlite3.open(
    path,
    uri: true,
    mode: sqlite.OpenMode.readWrite,
  );
  sqlite.Database? copy;
  try {
    // The log is folded in, and leaving WAL mode needs the file to itself:
    // this fails while any other connection could still write to a file that
    // is about to be replaced.
    source.execute('PRAGMA busy_timeout = 2000');
    source.execute('PRAGMA locking_mode = EXCLUSIVE');
    source.select('PRAGMA wal_checkpoint(TRUNCATE)');
    final mode = source.select('PRAGMA journal_mode = DELETE');
    if (mode.first.values.first != 'delete') {
      throw const _NotEncrypted('it is in use');
    }
    // Writing clears away the finished journal of an earlier attempt.
    source.execute('BEGIN EXCLUSIVE');
    source.userVersion = source.userVersion;
    source.execute('COMMIT');

    final uri = Uri.file(target).replace(queryParameters: {'hexkey': hexKey});
    source.execute('VACUUM INTO ?', ['$uri']);
    onStep?.call(MatrixConversionStep.copied);

    // Never one that makes the file, should the copy be gone.
    copy = sqlite.sqlite3.open(target, mode: sqlite.OpenMode.readWrite);
    // As [_connect] gives it, so a copy only it could not open is noticed.
    copy.execute("PRAGMA hexkey = '$hexKey'");
    _flush(copy);
    checked = _fingerprint(target);
    _compare(source, copy);
    onStep?.call(MatrixConversionStep.checked);
  } finally {
    copy?.close();
    source.close();
  }
  onStep?.call(MatrixConversionStep.closed);
  // Would be read as belonging to the new file.
  if (_hasChangesBeside(path)) throw const _NotEncrypted('it is in use');
  if (!_same(_fingerprint(target), checked)) {
    throw const _NotEncrypted('the copy is not the one that was compared');
  }
  // Suspended for more than a minute, it can have been lost to 1.0.52.
  if (!_OldLock.isHeld(path)) throw const _NotEncrypted('it is in use');
  File(target).renameSync(path);
}

/// Writes [db] through to the disk, not only into the system's cache: a
/// commit does that for the whole file.
void _flush(sqlite.Database db) {
  db.execute('PRAGMA synchronous = FULL');
  db.execute('PRAGMA fullfsync = ON');
  db.execute('BEGIN IMMEDIATE');
  db.userVersion = db.userVersion;
  db.execute('COMMIT');
}

/// Tells one encrypted copy from any other file: its length, and its first
/// and last bytes, which hold random numbers made for it.
List<int> _fingerprint(String path) {
  const size = 4096;
  final file = File(path).openSync();
  try {
    final length = file.lengthSync();
    final head = file.readSync(size);
    file.setPositionSync(max(0, length - size));
    return [length, ...head, ...file.readSync(size)];
  } finally {
    file.closeSync();
  }
}

/// Whether a log or a journal beside [path] has something in it. The third
/// file SQLite may leave, `-shm`, never does: it is an index of the log, made
/// again by whoever opens the database first.
bool _hasChangesBeside(String path) => const ['-wal', '-journal'].any((suffix) {
  final file = File('$path$suffix');
  return file.existsSync() && file.lengthSync() > 0;
});

/// Throws unless [copy] is sound and has every table and row of [source].
void _compare(sqlite.Database source, sqlite.Database copy) {
  if (copy.select('PRAGMA integrity_check').first.values.first != 'ok') {
    throw const _NotEncrypted('the copy is damaged');
  }
  if (source.userVersion != copy.userVersion) {
    throw const _NotEncrypted('the copy has another version');
  }
  _compareRows(
    source,
    copy,
    'SELECT type, name, sql FROM sqlite_master ORDER BY type, name',
    'the copy has other tables',
  );
  final tables = source.select(
    "SELECT name FROM sqlite_master WHERE type = 'table'",
  );
  for (final row in tables) {
    final name = '"${'${row['name']}'.replaceAll('"', '""')}"';
    _compareRows(
      source,
      copy,
      'SELECT * FROM $name',
      'the copy has other rows',
    );
  }
}

/// Reads both a row at a time, so a large table does not have to fit in
/// memory.
void _compareRows(
  sqlite.Database source,
  sqlite.Database copy,
  String sql,
  String otherwise,
) {
  final from = source.prepare(sql);
  final to = copy.prepare(sql);
  try {
    final a = from.selectCursor(const []);
    final b = to.selectCursor(const []);
    while (true) {
      final more = a.moveNext();
      if (more != b.moveNext()) throw _NotEncrypted(otherwise);
      if (!more) return;
      if (!const ListEquality<Object?>(
        _ValueEquality(),
      ).equals(a.current.values, b.current.values)) {
        throw _NotEncrypted(otherwise);
      }
    }
  } finally {
    from.close();
    to.close();
  }
}

/// A column's value: a number, a text, null, or bytes.
class _ValueEquality extends DefaultEquality<Object?> {
  const _ValueEquality();

  @override
  bool equals(Object? e1, Object? e2) =>
      e1 is List<int> && e2 is List<int> ? _same(e1, e2) : e1 == e2;
}

bool _same(List<int> a, List<int> b) => const ListEquality<int>().equals(a, b);

class _NotEncrypted implements Exception {
  const _NotEncrypted(this.why);

  final String why;

  @override
  String toString() => why;
}

/// [error] for the log. A [sqlite.SqliteException] prints the statement that
/// caused it, and here that can hold the key.
String _describe(Object error) => switch (error) {
  sqlite.SqliteException(:final extendedResultCode) =>
    'SQLite $extendedResultCode',
  FileSystemException(:final osError) => 'file system, ${osError?.message}',
  _NotEncrypted() => '$error',
  _ => '${error.runtimeType}',
};

/// SQLITE_NOTADB: what a file encrypted with another key reads as.
bool _isNotADatabase(DatabaseException error) =>
    ((error.getResultCode() ?? 0) & 0xff) == 26 ||
    error.toString().contains('not a database');

bool _isCorrupt(DatabaseException error) =>
    ((error.getResultCode() ?? 0) & 0xff) == 11 ||
    error.toString().contains('malformed');

// ------------------------------------------------------- files beside it

/// The encrypted copy while it is written and checked.
const _copySuffix = '.new';

/// The copy [_undoHalfEncryption] works on.
const _repairSuffix = '.repair';

const _lockSuffix = '.opening';

/// A database that could not be opened, kept for [_keepAside].
const _asideMark = '.unreadable-';
const _keepAside = Duration(days: 30);

const _sidecars = ['-wal', '-shm', '-journal'];

/// Clears away what a stop left behind. A copy that cannot be deleted is no
/// reason not to start: the database itself is whole.
void _tidy(String path) {
  _deleteQuietly('$path$_copySuffix');
  _deleteQuietly('$path$_repairSuffix');
  final now = DateTime.now();
  _deleteAside(
    path,
    (at) => now.millisecondsSinceEpoch - at > _keepAside.inMilliseconds,
  );
}

void _deleteQuietly(
  String path, [
  List<String> suffixes = const ['', ..._sidecars],
]) {
  for (final suffix in suffixes) {
    try {
      final file = File('$path$suffix');
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Tried again on the next start.
    }
  }
}

/// Moves a database nobody can open out of the way, and says where to. Not
/// deleted: what was taken for unreadable has been readable before.
String _moveAside(String path) {
  final aside = _freeAsideName(path);
  _move(path, aside);
  return aside;
}

String _freeAsideName(String path) {
  var at = DateTime.now().millisecondsSinceEpoch;
  while (File('$path$_asideMark$at').existsSync()) {
    at++;
  }
  return '$path$_asideMark$at';
}

/// Moves a database with what lies beside it: all of it, or nothing. Without
/// its log it would lack what was written last.
void _move(String from, String to) {
  final moved = <String>[];
  try {
    // The log first: left beside a new database it would be taken for its own.
    for (final suffix in const [..._sidecars, '']) {
      final file = File('$from$suffix');
      if (!file.existsSync()) continue;
      file.renameSync('$to$suffix');
      moved.add(suffix);
    }
  } on Object {
    for (final suffix in moved) {
      File('$to$suffix').renameSync('$from$suffix');
    }
    rethrow;
  }
}

/// Deletes what [_moveAside] kept beside [path], for a user erasing
/// everything.
Future<void> deleteUnreadableMatrixDatabases(String path) async =>
    _deleteAside(path, (_) => true);

void _deleteAside(String path, bool Function(int movedAt) which) {
  final mark = '${p.basename(path)}$_asideMark';
  try {
    for (final entity in File(path).parent.listSync()) {
      final name = p.basename(entity.path);
      if (entity is! File || !name.startsWith(mark)) continue;
      final digits = RegExp(r'^\d+').stringMatch(name.substring(mark.length));
      if (digits != null && which(int.parse(digits))) entity.deleteSync();
    }
  } on FileSystemException {
    // Tried again on the next start.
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

/// Deletes the closed database at [path] with what SQLite keeps beside it.
/// Throws when one of them stays, as on Windows while somebody has it open.
Future<void> deleteMatrixDatabaseFiles(String path) async {
  if (path == inMemoryDatabasePath) return;
  // The database first: without it the others are of no use to anybody.
  for (final suffix in const ['', '-journal', '-wal', '-shm']) {
    final file = '$path$suffix';
    if (FileSystemEntity.typeSync(file) == FileSystemEntityType.notFound) {
      continue;
    }
    await File(file).delete();
  }
}
