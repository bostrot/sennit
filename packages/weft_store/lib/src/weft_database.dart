import 'package:sqlite3/common.dart';

import 'index_file_native.dart'
    if (dart.library.js_interop) 'index_file_web.dart';
import 'index_key.dart';
import 'migrations.dart';
import 'settings_store.dart';
import 'sqlite_native.dart' if (dart.library.js_interop) 'sqlite_web.dart';

/// Weft's own database, separate from the Matrix SDK's.
///
/// The SDK owns protocol state — rooms, events, keys. This owns everything
/// Weft adds on top: the identity graph, per-chat preferences, settings, and
/// the search index. Keeping them apart means a Matrix SDK upgrade that
/// rebuilds its schema never takes the user's merge decisions with it.
class WeftDatabase {
  WeftDatabase._(this.raw, this.path, {required this.encryption});

  final CommonDatabase raw;

  /// File path, or `:memory:`.
  final String path;

  final IndexEncryption encryption;

  bool get encrypted => encryption == IndexEncryption.on;

  /// Opens the app's database in the platform's support directory, encrypted
  /// with the key in [keys].
  ///
  /// [convert] lets it encrypt an index from before encryption, which can take
  /// a while; [onProgress] then hears how far it is, from 0 to 1. Only the app
  /// itself asks for that. See [openIndexFile] for what it throws.
  static Future<WeftDatabase> open({
    String? directoryOverride,
    IndexKeyStore? keys,
    bool convert = false,
    Future<void> Function()? beforeConverting,
    void Function(double progress)? onProgress,
    Duration patience = kKeyStorePatience,
  }) async {
    await loadSqlite();
    final path = await _path(directoryOverride);
    final (db, encryption) = await openIndexFile(
      path,
      prepare: (db, encryption) => _prepare(db, path, encryption),
      keys: keys,
      convert: convert,
      beforeConverting: beforeConverting,
      onProgress: onProgress,
      patience: patience,
    );
    return WeftDatabase._(db, path, encryption: encryption);
  }

  static Future<String> _path(String? directory) async =>
      directory != null ? databasePathIn(directory) : defaultDatabasePath();

  /// Moves an index that cannot be opened out of the way, so the next [open]
  /// starts a new one. The old file is kept for thirty days.
  static Future<void> setAside({String? directoryOverride}) async =>
      setAsideIndexFile(await _path(directoryOverride));

  /// Whether an older index was put out of the way for this one.
  bool get replacesSetAside => path != ':memory:' && hasSetAsideIndex(path);

  /// Loads the SQLite engine where it is not linked in — the browser build,
  /// which fetches it as WebAssembly. A no-op everywhere else. [openAt] needs
  /// it to have finished.
  static Future<void> loadEngine() => loadSqlite();

  /// Opens (or creates) an unencrypted database at [path]. Pass `:memory:`
  /// for tests.
  factory WeftDatabase.openAt(String path) {
    final db = openSqlite(path);
    final encryption = path == ':memory:'
        ? IndexEncryption.noFile
        : IndexEncryption.pending;
    try {
      _prepare(db, path, encryption);
    } on Object {
      db.close();
      rethrow;
    }
    return WeftDatabase._(db, path, encryption: encryption);
  }

  /// Sets the connection up and brings the tables up to date. Safe to repeat.
  static void _prepare(
    CommonDatabase db,
    String path,
    IndexEncryption encryption,
  ) {
    // First, so the statements below already wait for another isolate.
    db.execute('PRAGMA busy_timeout = 5000');
    // WAL lets the UI read while a backfill writes. Meaningless in memory,
    // and sqlite refuses it there, so it is skipped.
    if (path != ':memory:') db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA synchronous = NORMAL');
    // Pages stay decrypted in this cache. At SQLite's default of 2 MB a
    // search in a large index decrypts the same pages again every time.
    if (encryption == IndexEncryption.on) {
      db.execute('PRAGMA cache_size = -16000');
    }

    migrate(db);
  }

  int get schemaVersion =>
      raw.select('PRAGMA user_version').first.values.first! as int;

  /// Runs [action] in a transaction, rolling back if it throws.
  T transaction<T>(T Function() action) {
    raw.execute('BEGIN');
    try {
      final result = action();
      raw.execute('COMMIT');
      return result;
    } catch (_) {
      raw.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Deletes every row this database holds and leaves the schema as it is,
  /// so the app carries on against an empty database as it would after a
  /// fresh install.
  ///
  /// Rows rather than the file because the file is open — the app's stores
  /// hold it for the whole run. The `VACUUM` afterwards is the part that makes
  /// it a wipe: sqlite only marks deleted pages free, and until they are
  /// rewritten the messages in the search index are still in the file.
  ///
  /// One thing stays: whether the window is kept out of screen capture. It
  /// says nothing about the account, and whoever signs in next used Sennit
  /// before. It goes in together with the deleting, so that no end in between
  /// leaves the settings without it.
  void wipe() {
    final tables = raw.select(
      "SELECT name, sql FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%'",
    );
    final virtual = [
      for (final row in tables)
        if ((row['sql'] as String? ?? '').toUpperCase().startsWith(
          'CREATE VIRTUAL',
        ))
          row['name'] as String,
    ];
    // A virtual table keeps its data in shadow tables named after it, which
    // only the module that owns them may write.
    bool shadow(String name) =>
        virtual.any((table) => name.startsWith('${table}_'));

    transaction(() {
      final shielded = SettingsStore(this).screenShieldToKeep;
      for (final row in tables) {
        final name = row['name'] as String;
        if (virtual.contains(name) || shadow(name)) continue;
        raw.execute('DELETE FROM "$name"');
      }
      // The search index is an external-content FTS table over a table that is
      // now empty; rebuilding it from that leaves nothing behind.
      for (final name in virtual) {
        raw.execute('INSERT INTO "$name"("$name") VALUES (\'rebuild\')');
      }
      if (shielded != null) {
        SettingsStore(
          this,
        ).setBool(WeftSettings.screenShieldDefault, value: shielded);
      }
    });
    raw.execute('VACUUM');
    if (path != ':memory:') raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  /// Whether an [erase] is still to be finished.
  bool get eraseOwed => path != ':memory:' && indexEraseOwed(path);

  /// The `mark` of each [erase] still to be finished that was given one.
  Set<String> get eraseMarks =>
      path == ':memory:' ? const {} : indexEraseMarks(path);

  /// Empties the index, deletes every one [setAside] kept, and runs [also] for
  /// whatever else is to go with it. Every step is tried even when another
  /// fails.
  ///
  /// Throws [IndexEraseException] when something is left. That is noted on
  /// disk, and nobody may sign in before the rest is gone: call this again
  /// with [onlyIfOwed], which does nothing once another window has done it.
  ///
  /// [mark] is noted with it and says whose data is to go, for whoever
  /// finishes it: letters and digits.
  ///
  /// [patience] is for whoever has the index's lock just now.
  Future<void> erase({
    List<Future<void> Function()> also = const [],
    String? mark,
    bool onlyIfOwed = false,
    Duration patience = const Duration(seconds: 10),
  }) async {
    final steps = [...also, () async => wipe()];
    if (path != ':memory:') {
      return eraseIndex(
        path,
        steps,
        mark: mark,
        onlyIfOwed: onlyIfOwed,
        patience: patience,
      );
    }
    Object? failure;
    for (final step in steps) {
      try {
        await step();
      } on Object catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw IndexEraseException(failure);
  }

  void dispose() => raw.close();
}
