import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Opens [path] for one more user, who has to close what comes back.
///
/// A file has one connection in an isolate, however many open it: they all
/// run on one worker, where a second connection waiting for the write lock
/// keeps the first from ever giving it back. [connect] makes it. It counts
/// its users and closes with the last, so nobody closes it for another — the
/// factory's own sharing does exactly that, and it once cost the running app
/// its database.
///
/// A database in memory is always the caller's alone.
Future<Database> openSharedDatabase(
  String path,
  Future<Database> Function() connect,
) {
  if (path == inMemoryDatabasePath) return connect();
  final key = p.canonicalize(path);
  return _inTurn(key, () async {
    final connection = _connections[key] ??= _Connection(await connect());
    connection.users++;
    return _SharedDatabase(key, connection);
  });
}

class _Connection {
  _Connection(this.database);

  final Database database;
  int users = 0;
}

final _connections = <String, _Connection>{};

/// The last opening or closing of each file still under way: one that opens
/// while the last user closes must not be given what is about to go.
final _turns = <String, Future<void>>{};

Future<T> _inTurn<T>(String key, Future<T> Function() action) {
  final result = (_turns[key] ?? Future<void>.value()).then((_) => action());
  late final Future<void> turn;
  turn = result.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
    if (identical(_turns[key], turn)) _turns.remove(key);
  });
  _turns[key] = turn;
  return result;
}

/// One user's hold on a [_Connection].
class _SharedDatabase implements Database {
  _SharedDatabase(this._key, this._connection);

  final String _key;
  final _Connection _connection;
  Future<void>? _closing;

  Database get _open {
    if (_closing != null) throw StateError('This database was closed');
    return _connection.database;
  }

  @override
  Future<void> close() => _closing ??= _inTurn(_key, () async {
    if (--_connection.users > 0) return;
    _connections.remove(_key);
    await _connection.database.close();
  });

  @override
  bool get isOpen => _closing == null && _connection.database.isOpen;

  @override
  String get path => _connection.database.path;

  @override
  Database get database => this;

  @override
  Batch batch() => _open.batch();

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) async => _open.transaction(action, exclusive: exclusive);

  @override
  Future<T> readTransaction<T>(
    Future<T> Function(Transaction txn) action,
  ) async => _open.readTransaction(action);

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async =>
      _open.execute(sql, arguments);

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) async =>
      _open.rawInsert(sql, arguments);

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async => _open.insert(
    table,
    values,
    nullColumnHack: nullColumnHack,
    conflictAlgorithm: conflictAlgorithm,
  );

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async => _open.query(
    table,
    distinct: distinct,
    columns: columns,
    where: where,
    whereArgs: whereArgs,
    groupBy: groupBy,
    having: having,
    orderBy: orderBy,
    limit: limit,
    offset: offset,
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async => _open.rawQuery(sql, arguments);

  @override
  Future<QueryCursor> rawQueryCursor(
    String sql,
    List<Object?>? arguments, {
    int? bufferSize,
  }) async => _open.rawQueryCursor(sql, arguments, bufferSize: bufferSize);

  @override
  Future<QueryCursor> queryCursor(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
    int? bufferSize,
  }) async => _open.queryCursor(
    table,
    distinct: distinct,
    columns: columns,
    where: where,
    whereArgs: whereArgs,
    groupBy: groupBy,
    having: having,
    orderBy: orderBy,
    limit: limit,
    offset: offset,
    bufferSize: bufferSize,
  );

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async =>
      _open.rawUpdate(sql, arguments);

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async => _open.update(
    table,
    values,
    where: where,
    whereArgs: whereArgs,
    conflictAlgorithm: conflictAlgorithm,
  );

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) async =>
      _open.rawDelete(sql, arguments);

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async => _open.delete(table, where: where, whereArgs: whereArgs);

  @override
  @Deprecated('Dev only')
  Future<T> devInvokeMethod<T>(String method, [Object? arguments]) async =>
      _open.devInvokeMethod(method, arguments);

  @override
  @Deprecated('Dev only')
  Future<T> devInvokeSqlMethod<T>(
    String method,
    String sql, [
    List<Object?>? arguments,
  ]) async => _open.devInvokeSqlMethod(method, sql, arguments);
}
