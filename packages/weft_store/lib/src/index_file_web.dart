import 'package:sqlite3/common.dart';

import 'index_key.dart';
import 'sqlite_web.dart';

/// The browser build keeps its index in memory only; there is no file to
/// encrypt.
Future<(CommonDatabase, IndexEncryption)> openIndexFile(
  String path, {
  required void Function(CommonDatabase db, IndexEncryption encryption) prepare,
  IndexKeyStore? keys,
  bool convert = false,
  Future<void> Function()? beforeConverting,
  void Function(double progress)? onProgress,
  Duration patience = kKeyStorePatience,
}) async {
  final db = openSqlite(path);
  prepare(db, IndexEncryption.noFile);
  return (db, IndexEncryption.noFile);
}

Future<void> setAsideIndexFile(String path) async {}

bool hasSetAsideIndex(String path) => false;

bool indexEraseOwed(String path) => false;

Set<String> indexEraseMarks(String path) => const {};

Future<void> eraseIndex(
  String path,
  List<Future<void> Function()> steps, {
  String? mark,
  bool onlyIfOwed = false,
  Duration patience = Duration.zero,
}) async {
  if (onlyIfOwed) return;
  for (final step in steps) {
    await step();
  }
}
