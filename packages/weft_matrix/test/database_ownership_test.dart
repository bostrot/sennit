/// Who may close the Matrix database.
///
/// The factory hands one shared connection to everybody who opens a path, and
/// closing it closes it for all of them. The picture of the inbox in the first
/// start once ran a session of its own, and leaving that page closed the
/// database under the running app: nothing was stored any more until the next
/// start. So the connection counts its
/// users, and closes with the last.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  late Directory root;
  late String path;
  late _Server server;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('weft-owner-');
    path = p.join(root.path, 'weft.sqlite');
    server = await _Server.start();
  });
  tearDown(() async {
    await server.close();
    root.deleteSync(recursive: true);
  });

  WeftMatrixSession session({void Function()? onOpen}) {
    final session = WeftMatrixSession(
      withEncryption: false,
      accountCheckTimeout: const Duration(milliseconds: 200),
      databaseOverride: () async {
        onOpen?.call();
        return sdk.MatrixSdkDatabase.init(
          'weft',
          database: await openWeftMatrixDatabase(path),
        );
      },
    );
    addTearDown(session.dispose);
    return session;
  }

  Future<WeftMatrixSession> signedIn() async {
    final app = session();
    await app.initialize();
    await app.checkHomeserver(server.address);
    await app.loginWithPassword(username: 'ada', password: 'invented');
    expect(app.state, WeftSessionState.ready);
    await _until(() => app.client.prevBatch != null, 'the first sync');
    return app;
  }

  test('closing one connection leaves the other open', () async {
    final first = await openWeftSqfliteDatabase(path);
    final second = await openWeftSqfliteDatabase(path);
    addTearDown(second.close);
    await first.execute('CREATE TABLE t (n INTEGER)');
    await first.close();
    await second.insert('t', {'n': 1});
    expect(await second.query('t'), hasLength(1));
  });

  test('one user closing twice counts once, the last one closes', () async {
    final first = await openWeftSqfliteDatabase(path);
    final second = await openWeftSqfliteDatabase(path);
    await Future.wait([first.close(), first.close()]);
    expect(first.isOpen, isFalse);
    await expectLater(first.query('sqlite_master'), throwsStateError);
    expect(second.isOpen, isTrue);
    await second.close();
    expect(second.isOpen, isFalse);
    // The file is free: it can go, and a new one is new.
    File(path).deleteSync();
    final third = await openWeftSqfliteDatabase(path);
    addTearDown(third.close);
    await third.execute('CREATE TABLE t (n INTEGER)');
  });

  test('opening while the last user closes gives an open one', () async {
    for (var i = 0; i < 20; i++) {
      final first = await openWeftSqfliteDatabase(path);
      final closing = first.close();
      final second = await openWeftSqfliteDatabase(path);
      await closing;
      expect(await second.rawQuery('SELECT 1'), hasLength(1));
      await second.close();
    }
  });

  test('a second session that ends leaves the first storing', () async {
    final app = await signedIn();
    final other = session();
    await other.initialize();
    expect(other.client.userID, app.client.userID);
    await other.dispose();

    server.send('after');
    await _until(
      () => app.client.getRoomById(_Server.room)?.lastEvent?.body == 'after',
      'a message sent after the other session ended',
    );
    // Counted as received only once it is stored.
    await _until(
      () => app.client.prevBatch == server.latest,
      'the message to be stored',
    );
    final stored = await app.client.database.getClient('Weft');
    expect(stored?['prev_batch'], server.latest);
  });

  test('two sessions writing at once do not hold each other up', () async {
    final app = await signedIn();
    final other = session();
    await other.initialize();
    final watch = Stopwatch()..start();
    await Future.wait([
      for (var i = 0; i < 40; i++)
        for (final s in [app, other])
          s.client.database.transaction(
            () => s.client.database.cacheCustomObject('k$i', {'n': i}),
          ),
    ]);
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('starting twice at once opens one client', () async {
    var opened = 0;
    final app = session(onOpen: () => opened++);
    await Future.wait([app.initialize(), app.initialize()]);
    expect(opened, 1);
    await app.initialize();
    expect(opened, 1);
  });

  test('a session that ends while it opens closes what it opened', () async {
    final opening = Completer<void>();
    final database = await sdk.MatrixSdkDatabase.init(
      'weft',
      database: await openWeftSqfliteDatabase(path),
    );
    final app = WeftMatrixSession(
      withEncryption: false,
      databaseOverride: () async {
        await opening.future;
        return database;
      },
    );
    final started = app.initialize();
    await app.dispose();
    opening.complete();
    await started;
    expect(app.isInitialized, isFalse);
    expect(database.database!.isOpen, isFalse);
  });

  test('a start that failed can be tried again', () async {
    var opened = 0;
    final app = session(
      onOpen: () {
        if (opened++ == 0) throw StateError('not now');
      },
    );
    await expectLater(app.initialize(), throwsStateError);
    expect(await app.initialize(), WeftSessionState.loggedOut);
  });

  test('messages sent while the database was closed come later', () async {
    final app = await signedIn();
    final before = app.client.prevBatch;
    await app.client.database.close();
    server.send('missed');
    await _until(() => server.asked(before) > 2, 'the sync to fail twice');
    // Not stored, and not marked as received either.
    expect(app.client.prevBatch, before);
    await app.dispose();

    final again = session();
    await again.initialize();
    await _until(
      () => again.client.getRoomById(_Server.room)?.lastEvent?.body == 'missed',
      'the message after a restart',
    );
  });
}

Future<void> _until(bool Function() done, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('Waited in vain for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// A homeserver with one account in one room, whose sync gives every message
/// since the token it is asked with.
class _Server {
  _Server(this._http);

  static const room = '!room:hs.example';

  static Future<_Server> start() async {
    final server = _Server(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._http.listen((request) => unawaited(server._answer(request)));
    return server;
  }

  final HttpServer _http;
  final _messages = <String>[];
  final _asked = <String?, int>{};

  String get address => 'http://127.0.0.1:${_http.port}';

  String get latest => 's${_messages.length}';

  /// How often somebody asked for what is new since [token].
  int asked(String? token) => _asked[token] ?? 0;

  void send(String text) => _messages.add(text);

  Future<void> _answer(HttpRequest request) async {
    try {
      await request.drain<void>();
      request.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(await _route(request)));
      await request.response.close();
    } on Object {
      // The device went away.
    }
  }

  Future<Object> _route(HttpRequest request) async {
    final path = request.uri.path;
    if (path.endsWith('/versions')) {
      return {
        'versions': ['v1.11'],
      };
    }
    if (path.endsWith('/login')) {
      return request.method == 'GET'
          ? {
              'flows': [
                {'type': 'm.login.password'},
              ],
            }
          : {
              'access_token': 'token',
              'user_id': '@ada:hs.example',
              'device_id': 'PHONE',
            };
    }
    if (path.endsWith('/keys/query')) {
      return {'device_keys': <String, Object?>{}};
    }
    if (path.endsWith('/filter')) return {'filter_id': '1'};
    if (path.endsWith('/sync')) return _sync(request.uri.queryParameters);
    request.response.statusCode = 404;
    return {'errcode': 'M_NOT_FOUND', 'error': ''};
  }

  Future<Object> _sync(Map<String, String> query) async {
    final since = query['since'];
    _asked[since] = asked(since) + 1;
    final from = since == null ? 0 : int.parse(since.substring(1));
    for (var i = 0; i < 10 && since != null && _messages.length == from; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return {
      'next_batch': latest,
      if (since == null || _messages.length > from)
        'rooms': {
          'join': {
            room: {
              'timeline': {
                'events': [
                  for (var i = from; i < _messages.length; i++)
                    {
                      'type': 'm.room.message',
                      'event_id': '\$$i',
                      'sender': '@bo:hs.example',
                      'origin_server_ts': 1767225600000 + i,
                      'content': {'msgtype': 'm.text', 'body': _messages[i]},
                    },
                ],
              },
            },
          },
        },
    };
  }

  Future<void> close() => _http.close(force: true);
}
