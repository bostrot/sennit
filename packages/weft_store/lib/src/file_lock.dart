import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

/// Runs [body] while no other isolate or process runs one under the same
/// [path], a file of its own beside what it guards.
///
/// SQLite's lock, because it holds between isolates of one process as well
/// as between processes, and the system lets go of it when its holder dies.
/// Throws a [SqliteException] when it is not free within [patience].
Future<T> withFileLock<T>(
  String path,
  Future<T> Function() body, {
  Duration patience = const Duration(minutes: 5),
}) async {
  final lock = sqlite3.open(path);
  try {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        lock.execute('BEGIN EXCLUSIVE');
        break;
      } on SqliteException catch (error) {
        if (error.resultCode != SqlError.SQLITE_BUSY) rethrow;
        if (waited.elapsed > patience) rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return await body();
  } finally {
    lock.close();
  }
}
