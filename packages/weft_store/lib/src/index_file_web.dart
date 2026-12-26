import 'package:sqlite3/common.dart';

import 'index_key.dart';
import 'sqlite_web.dart';

/// The browser build keeps its index in memory only; there is no file to
/// encrypt.
Future<(CommonDatabase, IndexEncryption)> openIndexFile(
  String path, {
  IndexKeyStore? keys,
  bool convert = false,
  Future<void> Function()? beforeConverting,
  void Function(double progress)? onProgress,
  Duration patience = kKeyStorePatience,
}) async => (openSqlite(path), IndexEncryption.noFile);

Future<void> setAsideIndexFile(String path) async {}

Future<void> deleteSetAsideIndexFiles(String path) async {}
