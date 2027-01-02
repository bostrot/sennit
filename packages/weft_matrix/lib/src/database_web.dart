import 'package:sqflite_common/sqlite_api.dart';

import 'database_key.dart';

export 'package:sqflite_common/sqlite_api.dart'
    show Database, inMemoryDatabasePath;

/// The browser build holds no Matrix session of its own, so it never opens the
/// SDK's database. Reaching this is a wiring mistake, said loudly.
Future<Database> openWeftSqfliteDatabase(String path) =>
    throw UnsupportedError('The browser build has no Matrix database');

Future<Database> openWeftMatrixDatabase(
  String path, {
  MatrixDatabaseKeyStore? keys,
  void Function(String line) log = print,
  void Function()? onPlain,
  bool mayStartOver = true,
}) => throw UnsupportedError('The browser build has no Matrix database');

Future<void> deleteUnreadableMatrixDatabases(String path) async {}

Future<void> deleteMatrixDatabaseFiles(String path) async {}
