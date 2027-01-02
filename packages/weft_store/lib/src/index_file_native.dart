/// The message index as a file: opening it with its key, and encrypting one
/// that was written before there was a key.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart' show CommonDatabase, SqlError;
import 'package:sqlite3/sqlite3.dart';

import 'file_lock.dart';
import 'index_key.dart';
import 'secrets_unavailable.dart';

/// The encrypted copy while it is written and checked.
const _newSuffix = '.new';

/// The unencrypted original, from the swap until the encrypted file has been
/// used once.
const _oldSuffix = '.old';

/// An index nobody can open, moved out of the way by the user.
const _asideMark = '.unreadable-';

/// There while the index, and what goes with it, is still to be erased.
const _eraseSuffix = '.erase';

/// When to try encrypting again after a failure such as a full disk.
const _retrySuffix = '.retry';

const _sidecars = ['-wal', '-shm', '-journal'];

const Duration _retryAfter = Duration(hours: 12);
const Duration _keepAside = Duration(days: 30);

/// How much of a table [_verify] compares row by row. The tables that exist
/// nowhere else are far smaller; only the search index is larger, and that
/// gets its first and last rows compared besides the counts.
const _compareAllUpTo = 5000;
const _sampleRows = 200;

/// Opens the index at [path] and says whether it is encrypted.
///
/// A new index is encrypted from the start. One from before encryption is
/// converted when [convert] is set — by the app, which can show [onProgress];
/// never by a background start, which has seconds — and otherwise opened as
/// it is. Without anywhere to keep a key it stays unencrypted.
///
/// A conversion needs the file to itself. [beforeConverting] is the moment to
/// have other isolates close theirs.
///
/// Throws [IndexKeyUnavailableException] or [IndexUnreadableException] for an
/// encrypted index that cannot be opened. Neither touches the file. A key
/// store that says nothing for [patience] counts as one that cannot be asked.
///
/// [prepare] runs on the opened index before anyone else may open it, and
/// again from the start when a connection from before has the file locked.
Future<(CommonDatabase, IndexEncryption)> openIndexFile(
  String path, {
  required void Function(CommonDatabase db, IndexEncryption encryption) prepare,
  IndexKeyStore? keys,
  bool convert = false,
  Future<void> Function()? beforeConverting,
  void Function(double progress)? onProgress,
  Duration patience = kKeyStorePatience,
}) => withFileLock('$path.lock', () async {
  final (db, encryption) = await _open(
    path,
    keys == null ? null : _Patient(keys, patience),
    convert,
    beforeConverting,
    onProgress,
  );
  try {
    _whenFree(() => prepare(db, encryption));
  } on Object {
    db.close();
    rethrow;
  }
  return (db, encryption);
});

/// [IndexKeyStore] that gives up on one that says nothing.
class _Patient implements IndexKeyStore {
  _Patient(this._keys, this._patience);

  final IndexKeyStore _keys;
  final Duration _patience;

  @override
  Future<String?> read() => _keys.read().timeout(_patience);

  @override
  Future<void> write(String key) => _keys.write(key).timeout(_patience);
}

Future<(CommonDatabase, IndexEncryption)> _open(
  String path,
  IndexKeyStore? keys,
  bool convert,
  Future<void> Function()? beforeConverting,
  void Function(double progress)? onProgress,
) async {
  final file = File(path);
  final old = File('$path$_oldSuffix');
  _deleteFiles('$path$_newSuffix');
  _deleteExpiredAside(path);
  // Stopped between the two renames of the swap.
  if (!file.existsSync() && old.existsSync()) old.renameSync(path);

  String? key;
  var keyStoreAnswers = keys != null;
  // What an unencrypted index is when no key could be asked for.
  var withoutAnswer = IndexEncryption.noKeyStore;
  if (keys != null) {
    try {
      final stored = await keys.read();
      key = isIndexKey(stored) ? stored : null;
    } on Object catch (error) {
      keyStoreAnswers = false;
      if (error is SecretsBusy || error is TimeoutException) {
        withoutAnswer = IndexEncryption.pending;
      }
    }
  }

  // `length` and `existsSync` only: opening and closing a database file
  // outside SQLite drops the locks SQLite holds on it in this process.
  final fresh = !file.existsSync() || file.lengthSync() == 0;
  if (fresh) {
    if (key == null && keyStoreAnswers) {
      (key, withoutAnswer) = await _makeKey(keys!);
    }
    return key == null
        ? (_connect(path)!, withoutAnswer)
        : (_connect(path, key: key)!, IndexEncryption.on);
  }

  // With the original still beside it, what is here is the encrypted copy,
  // whatever it opens as.
  final unencrypted = !old.existsSync() && _isUnencrypted(path);

  if (key != null && !unencrypted) {
    Database? db;
    try {
      db = _connect(path, key: key);
      if (db != null && old.existsSync()) _finishSwap(db, path);
    } on SqliteException {
      db?.close();
      db = null;
      // Damaged, with nothing to go back to.
      if (!old.existsSync()) rethrow;
    }
    if (db != null) return (db, IndexEncryption.on);
  }

  final plain = unencrypted ? _connect(path) : null;
  if (plain == null) {
    if (keys != null && !keyStoreAnswers) {
      throw const IndexKeyUnavailableException();
    }
    if (old.existsSync()) {
      _moveAside(path);
      old.renameSync(path);
      _postpone(path);
      return _open(path, keys, false, null, null);
    }
    throw IndexUnreadableException(keyMissing: key == null);
  }

  if (!keyStoreAnswers) return (plain, withoutAnswer);
  if (!convert || !_mayConvert(path)) return (plain, IndexEncryption.pending);
  plain.close();

  if (key == null) (key, withoutAnswer) = await _makeKey(keys!);
  if (key == null) return (_connect(path)!, withoutAnswer);
  try {
    await beforeConverting?.call();
    await _convert(path, key, onProgress);
    _swap(path);
  } on _Busy {
    debugPrint('weft: the index is in use; it is encrypted another time');
    _deleteFiles('$path$_newSuffix');
    return (_connect(path)!, IndexEncryption.pending);
  } on Object catch (error) {
    // Never the error itself where it could carry the statement and with it
    // the key.
    debugPrint('weft: the index was not encrypted: ${_describe(error)}');
    _deleteFiles('$path$_newSuffix');
    if (!file.existsSync() && old.existsSync()) old.renameSync(path);
    _postpone(path);
    // Whichever file is in place now; the swap may have been through.
    return _open(path, keys, false, null, null);
  }
  return _open(path, keys, false, null, null);
}

/// A key the store has kept and given back, or null when it does not, with
/// what the index is without it.
Future<(String?, IndexEncryption)> _makeKey(IndexKeyStore keys) async {
  final key = newIndexKey();
  var without = IndexEncryption.noKeyStore;
  try {
    await keys.write(key);
    if (await keys.read() == key) return (key, without);
  } on SecretsBusy {
    without = IndexEncryption.pending;
  } on Object {
    // Falls through to the same answer.
  }
  debugPrint('weft: the key was not kept; the index stays unencrypted');
  return (null, without);
}

/// Whether [path] is an index from before there was a key.
///
/// Asked before anything opens the file for writing. SQLite plays back a
/// journal left by a process that was stopped as soon as it can write, and
/// with the wrong idea of the encryption that loses the rollback: half a
/// transaction would stay in the file. Reading only, it leaves it alone.
bool _isUnencrypted(String path) {
  final uri = Uri.file(path).replace(queryParameters: {'mode': 'ro'});
  try {
    final db = _connect('$uri', uri: true);
    db?.close();
    return db != null;
  } on SqliteException catch (error) {
    if (error.resultCode != SqlError.SQLITE_READONLY) rethrow;
  }
  // There is a journal to play back, so nobody has the file locked, and
  // looking at it outside SQLite takes no lock away from anyone.
  final file = File(path).openSync();
  try {
    return latin1.decode(file.readSync(15)) == 'SQLite format 3';
  } finally {
    file.closeSync();
  }
}

/// Opens [path], or returns null when it is not a database to this key (or,
/// without one, not an unencrypted database).
Database? _connect(String path, {String? key, bool uri = false}) {
  final db = sqlite3.open(path, uri: uri);
  try {
    if (key != null) {
      // Named rather than left to the library's defaults, so a file made
      // today opens with a version whose default has moved on. The `raw:` form
      // takes the 256 bits as the key itself: stretching a random key gains
      // nothing and costs every start.
      _secretly(() {
        db.execute("PRAGMA cipher = 'chacha20'");
        db.execute("PRAGMA key = 'raw:$key'");
      });
    }
    db.execute('PRAGMA busy_timeout = 5000');
    _whenFree(() => db.select('SELECT count(*) FROM sqlite_master'));
    return db;
  } on SqliteException catch (error) {
    db.close();
    if (error.resultCode == SqlError.SQLITE_NOTADB) return null;
    rethrow;
  } on Object {
    db.close();
    rethrow;
  }
}

/// Runs [action] again while another isolate has the file locked.
///
/// The busy timeout alone is not enough: while another connection opens or
/// closes the same file, SQLite now and then says "locked" without waiting.
T _whenFree<T>(T Function() action) {
  final waited = Stopwatch()..start();
  while (true) {
    try {
      return action();
    } on SqliteException catch (error) {
      if (error.resultCode != SqlError.SQLITE_BUSY) rethrow;
      if (waited.elapsed > const Duration(seconds: 5)) rethrow;
    }
    sleep(const Duration(milliseconds: 10));
  }
}

/// Runs [action], whose statements hold the key, without letting an error
/// carry it: a [SqliteException] prints the statement that caused it, and
/// SQLite's own message can quote the file name with the key in it.
T _secretly<T>(T Function() action) {
  try {
    return action();
  } on SqliteException catch (error) {
    throw SqliteException(
      extendedResultCode: error.extendedResultCode,
      message: 'in a statement with the key',
    );
  }
}

String _describe(Object error) => switch (error) {
  SqliteException(:final extendedResultCode, :final message) =>
    'SQLite $extendedResultCode, $message',
  _ConversionMismatch() => '$error',
  FileSystemException(:final osError) => 'file system, ${osError?.message}',
  _ => '${error.runtimeType}',
};

// -------------------------------------------------------------- converting

/// The steps of a conversion, in order. A test stops at each.
@visibleForTesting
enum IndexConversionStep {
  exclusive,
  copied,
  checked,
  flushed,
  movedOld,
  swapped,
}

/// Called after each step, on whichever isolate runs it.
@visibleForTesting
void Function(IndexConversionStep step)? debugOnIndexConversionStep;

class _Busy implements Exception {}

class _ConversionMismatch implements Exception {
  _ConversionMismatch(this.what);

  final String what;

  @override
  String toString() => 'the copy differs in $what';
}

/// Writes the encrypted, checked copy of [path] beside it.
///
/// On an isolate of its own, so the app keeps drawing. The copy is encrypted
/// as it is written; no second readable file ever exists.
Future<void> _convert(
  String path,
  String key,
  void Function(double progress)? onProgress,
) async {
  final total = File(path).lengthSync();
  final copy = File('$path$_newSuffix');
  onProgress?.call(0);
  // Copying is the part that can be measured, by the size of what is written.
  // The checks cannot be, but take about three times as long as it did.
  final clock = Stopwatch()..start();
  Duration? copying;
  final ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
    final spent = copying;
    if (spent == null) {
      final written = copy.existsSync() ? copy.lengthSync() : 0;
      onProgress?.call(total == 0 ? 0 : (written / total).clamp(0, 1) * 0.25);
    } else {
      final checking = clock.elapsedMilliseconds - spent.inMilliseconds;
      final share = checking / (3 * spent.inMilliseconds + 1);
      onProgress?.call(0.25 + share.clamp(0, 0.95) * 0.75);
    }
  });
  final copied = ReceivePort()..listen((_) => copying = clock.elapsed);
  final sender = copied.sendPort;
  try {
    final hook = debugOnIndexConversionStep;
    await (hook == null
        ? _onIsolate(path, key, sender)
        : Future.sync(() => _copyEncrypted(path, key, hook)));
  } finally {
    ticker.cancel();
    copied.close();
  }
}

/// Apart from [_convert], whose timer and callback cannot be sent along.
Future<void> _onIsolate(String path, String key, SendPort copied) =>
    Isolate.run(
      () => _copyEncrypted(path, key, (step) {
        if (step == IndexConversionStep.copied) copied.send(null);
      }),
    );

void _copyEncrypted(
  String path,
  String key,
  void Function(IndexConversionStep step)? onStep,
) {
  final target = '$path$_newSuffix';
  final source = sqlite3.open(path, uri: true);
  Database? copy;
  try {
    _claim(source);
    onStep?.call(IndexConversionStep.exclusive);

    // Written through to the disk, not left in the system's cache.
    source.execute('PRAGMA synchronous = FULL');
    source.execute('PRAGMA fullfsync = ON');
    final uri = Uri.file(
      target,
    ).replace(queryParameters: {'cipher': 'chacha20', 'key': 'raw:$key'});
    _secretly(() => source.execute('VACUUM INTO ?', ['$uri']));
    onStep?.call(IndexConversionStep.copied);

    copy = _connect(target, key: key);
    if (copy == null) throw _ConversionMismatch('its key');
    _verify(source, copy);
    onStep?.call(IndexConversionStep.checked);
  } finally {
    copy?.close();
    source.close();
  }
  // Checking opened it in SQLite's default mode, so nothing sits beside it.
  final file = File(target).openSync(mode: FileMode.append);
  try {
    file.flushSync();
  } finally {
    file.closeSync();
  }
  onStep?.call(IndexConversionStep.flushed);
}

/// Folds the write-ahead log into [source] and keeps everyone else out.
///
/// Leaving WAL mode needs the file to itself, so this also proves no other
/// connection — a background start from before this one — could still write to
/// a file that is about to be replaced.
void _claim(Database source) {
  try {
    source.execute('PRAGMA busy_timeout = 2000');
    source.execute('PRAGMA locking_mode = EXCLUSIVE');
    source.select('PRAGMA wal_checkpoint(TRUNCATE)');
    final mode = source.select('PRAGMA journal_mode = DELETE');
    if (mode.first.values.first != 'delete') throw _Busy();
    // A conversion that was stopped leaves its finished journal behind, which
    // [_swap] could not tell from somebody else's. Writing makes SQLite clear
    // it away.
    final version = source.select('PRAGMA user_version').first.values.first;
    source.execute('BEGIN EXCLUSIVE');
    source.execute('PRAGMA user_version = $version');
    source.execute('COMMIT');
  } on SqliteException catch (error) {
    if (error.resultCode == SqlError.SQLITE_BUSY ||
        error.resultCode == SqlError.SQLITE_LOCKED) {
      throw _Busy();
    }
    rethrow;
  }
}

void _verify(Database source, Database copy) {
  final health = copy.select('PRAGMA integrity_check').first.values.first;
  if (health != 'ok') throw _ConversionMismatch('integrity');

  Object? version(Database db) =>
      db.select('PRAGMA user_version').first.values.first;
  if (version(source) != version(copy)) throw _ConversionMismatch('version');

  const equal = DeepCollectionEquality();
  List<List<Object?>> schema(Database db) => [
    for (final row in db.select(
      'SELECT type, name, tbl_name, sql FROM sqlite_master '
      'ORDER BY type, name',
    ))
      row.values,
  ];
  final tables = schema(source);
  if (!equal.equals(tables, schema(copy))) throw _ConversionMismatch('schema');

  for (final [type, name, _, sql] in tables) {
    if (type != 'table') continue;
    // A virtual table's rows are in its shadow tables, which are listed too.
    if ('$sql'.toUpperCase().startsWith('CREATE VIRTUAL')) continue;
    final table = '"${'$name'.replaceAll('"', '""')}"';

    int count(Database db) =>
        db.select('SELECT count(*) FROM $table').first.values.first! as int;
    final rows = count(source);
    if (rows != count(copy)) throw _ConversionMismatch('rows of $name');

    List<List<Object?>> read(Database db, String tail) => [
      for (final row in db.select('SELECT * FROM $table $tail')) row.values,
    ];
    final tails = rows <= _compareAllUpTo
        ? const ['']
        : [
            'LIMIT $_sampleRows',
            'LIMIT $_sampleRows OFFSET ${rows ~/ 2}',
            'LIMIT $_sampleRows OFFSET ${rows - _sampleRows}',
          ];
    for (final tail in tails) {
      if (!equal.equals(read(source, tail), read(copy, tail))) {
        throw _ConversionMismatch('the content of $name');
      }
    }
  }
}

/// Puts the encrypted copy in place and the original beside it.
///
/// Two renames, because the original stays until the copy has been used. A
/// stop between them is noticed by the next [_open], which moves the original
/// back.
void _swap(String path) {
  for (final sidecar in _sidecars) {
    final file = File('$path$sidecar');
    // Would be read as belonging to the new file.
    if (file.existsSync() && file.lengthSync() > 0) throw _Busy();
  }
  File(path).renameSync('$path$_oldSuffix');
  debugOnIndexConversionStep?.call(IndexConversionStep.movedOld);
  File('$path$_newSuffix').renameSync(path);
  debugOnIndexConversionStep?.call(IndexConversionStep.swapped);
}

/// Uses the encrypted index once — a write, a read, a search — and then
/// deletes the unencrypted original.
///
/// Deleting is all an app can do: flash storage may keep remnants of a deleted
/// file until it reuses the space.
void _finishSwap(Database db, String path) {
  final version = db.select('PRAGMA user_version').first.values.first! as int;
  db.execute('PRAGMA user_version = $version');
  db.select('SELECT count(*) FROM sqlite_master');
  final searchable = db.select(
    "SELECT 1 FROM sqlite_master WHERE name = 'search_fts'",
  );
  if (searchable.isNotEmpty) {
    db.select(
      "SELECT rowid FROM search_fts WHERE search_fts MATCH '\"a\"' LIMIT 1",
    );
  }
  try {
    _deleteFiles('$path$_oldSuffix');
    _deleteFiles('$path$_retrySuffix');
  } on FileSystemException {
    // Still held open somewhere (Windows); the next start deletes it.
  }
}

// ---------------------------------------------------------------- retrying

bool _mayConvert(String path) {
  final marker = File('$path$_retrySuffix');
  if (!marker.existsSync()) return true;
  final since = DateTime.now().difference(marker.lastModifiedSync());
  return since > _retryAfter || since.isNegative;
}

void _postpone(String path) {
  try {
    File('$path$_retrySuffix')
      ..writeAsStringSync('')
      ..setLastModifiedSync(DateTime.now());
  } on FileSystemException {
    // No room even for that: the next start tries again, and finds out early.
  }
}

// ------------------------------------------------------------ setting aside

/// Moves an index nobody can open out of the way, so the next [openIndexFile]
/// starts a new one. The file is kept for thirty days.
Future<void> setAsideIndexFile(String path) =>
    withFileLock('$path.lock', () async => _moveAside(path));

void _moveAside(String path) {
  final aside =
      '$path$_asideMark${DateTime.now().millisecondsSinceEpoch.toString()}';
  // The log first: left beside a new index it would be taken for that one's.
  for (final suffix in [..._sidecars, '']) {
    final file = File('$path$suffix');
    if (file.existsSync()) file.renameSync('$aside$suffix');
  }
}

/// Whether [setAsideIndexFile] kept something beside the index at [path].
bool hasSetAsideIndex(String path) {
  final mark = '${p.basename(path)}$_asideMark';
  try {
    return File(path).parent.listSync().any(
      (entity) => p.basename(entity.path).startsWith(mark),
    );
  } on FileSystemException {
    return false;
  }
}

// --------------------------------------------------------------- erasing

/// Whether an [eraseIndex] of the index at [path] is still to be finished.
bool indexEraseOwed(String path) => _eraseNotes(path).isNotEmpty;

/// What [eraseIndex] was told to note, for each that is still to be finished.
Set<String> indexEraseMarks(String path) => {
  for (final note in _eraseNotes(path))
    if (p.basename(note.path).split('$_eraseSuffix-') case [_, final mark])
      mark,
};

/// The notes are empty and say it in their name: a full disk has no room for
/// what a file holds, and a name is there from the first moment.
List<File> _eraseNotes(String path) {
  final plain = '${p.basename(path)}$_eraseSuffix';
  try {
    return [
      for (final entity in File(path).parent.listSync())
        if (entity is File)
          if (p.basename(entity.path) case final name
              when name == plain || name.startsWith('$plain-'))
            entity,
    ];
  } on FileSystemException {
    return const [];
  }
}

/// Deletes what [setAsideIndexFile] kept and runs every one of [steps], which
/// empty the index at [path] and what goes with it. One that fails does not
/// keep the others from running.
///
/// Throws [IndexEraseException] with the first failure; the erasing is then
/// owed, and noted on disk where that is possible.
///
/// [mark] is for whoever finishes it, see [indexEraseMarks]. Letters and
/// digits only.
///
/// With [onlyIfOwed] nothing happens when it is not, or no more: somebody else
/// has finished it, and what is there now may be of a new sign-in.
Future<void> eraseIndex(
  String path,
  List<Future<void> Function()> steps, {
  String? mark,
  bool onlyIfOwed = false,
  Duration patience = const Duration(seconds: 10),
}) async {
  Object? failure;
  var started = false;
  Future<void> erase() async {
    if (onlyIfOwed && !indexEraseOwed(path)) return;
    started = true;
    final note = File('$path$_eraseSuffix${mark == null ? '' : '-$mark'}');
    void write() {
      if (onlyIfOwed) return;
      try {
        note.createSync();
      } on FileSystemException catch (error) {
        debugPrint('weft: erasing is not noted: ${_describe(error)}');
      }
    }

    write();
    _deleteAside(path, (_) => true);
    for (final step in steps) {
      try {
        await step();
      } on Object catch (error) {
        debugPrint('weft: not everything is erased: ${_describe(error)}');
        failure ??= error;
      }
    }
    try {
      if (failure == null) {
        for (final note in _eraseNotes(path)) {
          note.deleteSync();
        }
      }
    } on FileSystemException catch (error) {
      failure = error;
    }
    // A step may have made room for it.
    if (failure != null) write();
  }

  try {
    await withFileLock('$path.lock', erase, patience: patience);
  } on SqliteException catch (error) {
    // No lock. A wipe that was asked for goes ahead without it; one that is
    // only owed waits, because nobody can say whose data it would be.
    if (started) rethrow;
    if (onlyIfOwed) {
      failure = error;
    } else {
      await erase();
    }
  }
  if (failure case final failure?) throw IndexEraseException(failure);
}

void _deleteExpiredAside(String path) {
  final now = DateTime.now().millisecondsSinceEpoch;
  _deleteAside(path, (at) => now - at > _keepAside.inMilliseconds);
}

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

void _deleteFiles(String path) {
  for (final suffix in ['', ..._sidecars]) {
    final file = File('$path$suffix');
    if (file.existsSync()) file.deleteSync();
  }
}
