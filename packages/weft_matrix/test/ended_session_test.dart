import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

/// What happens to this device's data when the server ends the session.
///
/// The SDK empties its database then, encryption keys and all. Here the data
/// has to outlive it, and signing in to the same account again has to go on
/// with it. `integration_test/ended_session_test.dart` in the app checks the
/// same with real encryption against a real server.
void main() {
  late Directory root;
  late _Server server;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('weft-ended-');
    server = await _Server.start();
  });
  tearDown(() async {
    await server.close();
    root.deleteSync(recursive: true);
  });

  /// The app started on the same database again and again.
  Future<WeftMatrixSession> start() async {
    final session = WeftMatrixSession(
      withEncryption: false,
      accountCheckTimeout: const Duration(milliseconds: 200),
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        'ended',
        database: await openWeftSqfliteDatabase(p.join(root.path, 'a.sqlite')),
      ),
    );
    addTearDown(session.dispose);
    await session.initialize();
    return session;
  }

  Future<WeftMatrixSession> signedIn({String user = 'ada'}) async {
    final session = await start();
    await session.checkHomeserver(server.address);
    await session.loginWithPassword(username: user, password: 'invented');
    expect(session.state, WeftSessionState.ready);
    await session.client.database.storeInboundGroupSession(
      '!room:hs.example',
      'session-1',
      'pickled',
      '{}',
      '{}',
      '{}',
      'sender',
      '{}',
    );
    return session;
  }

  Future<void> ended(WeftMatrixSession session) => _until(
    () => session.state == WeftSessionState.softLoggedOut,
    'the session to end',
  );

  Future<List<String>> keys(WeftMatrixSession session) async => [
    for (final s in await session.client.database.getAllInboundGroupSessions())
      s.sessionId,
  ];

  test('a session the server ended keeps its chats and keys', () async {
    final session = await signedIn();
    expect(session.client.rooms, hasLength(1));
    server.endSessions();
    await ended(session);

    expect(session.client.isLogged(), isFalse);
    expect(session.endedSession?.userId, '@ada:hs.example');
    expect(await keys(session), ['session-1']);
    expect(await session.client.database.getRoomList(session.client), [
      isA<sdk.Room>(),
    ]);
  });

  test('the next start still asks to sign in, with the account', () async {
    final first = await signedIn();
    server.endSessions();
    await ended(first);
    await first.dispose();

    final again = await start();
    expect(again.state, WeftSessionState.softLoggedOut);
    expect(again.endedSession?.userId, '@ada:hs.example');
    expect(again.endedSession?.homeserver, server.address);
    expect(await keys(again), ['session-1']);
  });

  for (final restarted in [false, true]) {
    test('signing in again goes on as the same device'
        '${restarted ? ', after a restart' : ''}', () async {
      var session = await signedIn();
      final device = session.client.deviceID;
      server.endSessions();
      await ended(session);
      if (restarted) {
        await session.dispose();
        session = await start();
      }
      await session.checkHomeserver(server.address);
      await session.loginWithPassword(username: 'ada', password: 'invented');

      expect(session.state, WeftSessionState.ready);
      expect(session.endedSession, isNull);
      expect(session.client.deviceID, device);
      expect(session.client.rooms, hasLength(1));
      expect(await keys(session), ['session-1']);

      // It syncs on, and the next start is an ordinary one.
      final syncs = server.syncs;
      await _until(() => server.syncs > syncs + 1, 'another sync');
      await session.dispose();
      expect((await start()).state, WeftSessionState.ready);
    });
  }

  test('a wrong password leaves everything as it was', () async {
    final session = await signedIn();
    server.endSessions();
    await ended(session);
    server.refuseLogin = true;
    await expectLater(
      session.loginWithPassword(username: 'ada', password: 'wrong'),
      throwsA(isA<PasswordLoginException>()),
    );
    expect(session.state, WeftSessionState.softLoggedOut);
    expect(await keys(session), ['session-1']);
  });

  test('a server that names another device keeps the keys', () async {
    final session = await signedIn();
    server.endSessions();
    await ended(session);
    server.ownDeviceIds = true;
    await session.loginWithPassword(username: 'ada', password: 'invented');
    expect(session.state, WeftSessionState.ready);
    expect(session.client.deviceID, 'SERVER1');
    expect(await keys(session), ['session-1']);
  });

  test('another account is refused, and nothing is emptied', () async {
    final session = await signedIn();
    server.endSessions();
    await ended(session);
    await expectLater(
      session.loginWithPassword(username: 'ben', password: 'invented'),
      throwsA(
        isA<OtherAccountException>().having(
          (e) => e.kept.userId,
          'kept',
          '@ada:hs.example',
        ),
      ),
    );
    expect(session.state, WeftSessionState.softLoggedOut);
    expect(server.tokens, isEmpty, reason: 'the new session is given back');
    expect(await keys(session), ['session-1']);

    // Asked for: then the device starts over.
    await session.clearLocalData();
    expect(session.state, WeftSessionState.loggedOut);
    expect(await keys(session), isEmpty);
    await session.checkHomeserver(server.address);
    await session.loginWithPassword(username: 'ben', password: 'invented');
    expect(session.client.userID, '@ben:hs.example');
  });

  test('signing out on purpose still empties this device', () async {
    final session = await signedIn();
    await session.logout();
    expect(session.state, WeftSessionState.loggedOut);
    expect(session.endedSession, isNull);
    expect(await keys(session), isEmpty);
  });

  group('a database that cannot be emptied, as on a full disk,', () {
    Future<WeftMatrixSession> stuck({bool held = false}) async {
      final session = WeftMatrixSession(
        withEncryption: false,
        accountCheckTimeout: const Duration(milliseconds: 200),
        databaseOverride: () async => WeftMatrixStore.create(
          'ended',
          database: await openWeftSqfliteDatabase(
            p.join(root.path, 'a.sqlite'),
          ),
        ),
      );
      addTearDown(session.dispose);
      await session.initialize();
      await session.checkHomeserver(server.address);
      await session.loginWithPassword(username: 'ada', password: 'invented');
      final database = session.client.database as WeftMatrixStore;
      await database.database!.execute(
        'CREATE TRIGGER stuck BEFORE DELETE ON box_client '
        "BEGIN SELECT RAISE(ABORT, 'full'); END",
      );
      return session;
    }

    Future<void> expectNewSignIn(WeftMatrixSession session) async {
      expect(session.state, WeftSessionState.loggedOut);
      expect(session.client.isLogged(), isFalse);
      await session.checkHomeserver(server.address);
      await session.loginWithPassword(username: 'ben', password: 'invented');
      expect(session.client.userID, '@ben:hs.example');
      expect(await session.client.database.getClient('weft'), isNotNull);
    }

    test('is deleted, and the next sign-in works', () async {
      final session = await stuck();
      final before = session.client;
      var reopened = 0;
      session.onReopened = () => reopened++;
      await session.clearLocalData();
      expect(session.client, isNot(same(before)));
      expect(reopened, 1);
      await expectNewSignIn(session);
    });

    test('is deleted by signing out as well', () async {
      final session = await stuck();
      await session.logout();
      await session.clearLocalData();
      await expectNewSignIn(session);
    });

    test('and not deleted either is an error, until it can be', () async {
      final session = await stuck();
      final path = p.join(root.path, 'a.sqlite');
      // A directory in the way stands for a file somebody holds.
      final journal = Directory('$path-journal')..createSync();
      File(p.join(journal.path, 'x')).createSync();
      await expectLater(session.clearLocalData(), throwsA(anything));
      journal.deleteSync(recursive: true);
      await session.clearLocalData();
      await expectNewSignIn(session);
    });
  });

  group('a token that runs out', () {
    setUp(() => server.refreshable = true);

    test('is replaced without a word', () async {
      final session = await signedIn();
      final states = <WeftSessionState>[];
      session.states.listen(states.add);
      server.expireTokens();
      await _until(() => server.refreshes > 0, 'a refresh');
      final syncs = server.syncs;
      await _until(() => server.syncs > syncs, 'a sync');
      expect(states, isEmpty);
      expect(session.state, WeftSessionState.ready);
    });

    test('and no new one: the session ends, the data stays', () async {
      final session = await signedIn();
      server
        ..refreshAnswer = (403, 'M_FORBIDDEN')
        ..expireTokens();
      await ended(session);
      expect(await keys(session), ['session-1']);
    });

    test('and a busy server: nothing ends, it is asked again', () async {
      final session = await signedIn();
      server
        ..refreshAnswer = (429, 'M_LIMIT_EXCEEDED')
        ..expireTokens();
      await _until(() => server.refreshes > 0, 'a refresh');
      expect(session.state, WeftSessionState.ready);
      server.refreshAnswer = null;
      final syncs = server.syncs;
      await _until(() => server.syncs > syncs, 'a sync');
      expect(session.state, WeftSessionState.ready);
      expect(await keys(session), ['session-1']);
    });
  });
}

Future<void> _until(bool Function() done, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('waited for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Just enough of a homeserver to sign in to, sync with and be thrown out of.
class _Server {
  _Server(this._http);

  static Future<_Server> start() async {
    final server = _Server(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._http.listen((request) => unawaited(server._answer(request)));
    return server;
  }

  final HttpServer _http;

  /// The valid tokens and whose they are.
  final tokens = <String, ({String user, String device})>{};
  final _expired = <String, ({String user, String device})>{};
  var _count = 0;
  int syncs = 0;
  int refreshes = 0;
  bool refuseLogin = false;
  bool ownDeviceIds = false;
  bool refreshable = false;
  (int, String)? refreshAnswer;

  String get address => 'http://127.0.0.1:${_http.port}';

  void endSessions() => tokens.clear();

  void expireTokens() {
    _expired.addAll(tokens);
    tokens.clear();
  }

  Future<void> _answer(HttpRequest request) async {
    try {
      final text = await utf8.decodeStream(request);
      final body = text.isEmpty
          ? const <String, Object?>{}
          : jsonDecode(text) as Map<String, Object?>;
      final (status, answer) = await _route(request, body);
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await request.response.close();
    } on Object {
      // The device went away.
    }
  }

  Map<String, Object?> _grant(String user, String device) {
    final token = 'token-${++_count}';
    tokens[token] = (user: user, device: device);
    return {
      'access_token': token,
      'user_id': user,
      'device_id': device,
      if (refreshable) ...{
        'refresh_token': 'refresh-$token',
        'expires_in_ms': 3600000,
      },
    };
  }

  Future<(int, Object)> _route(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final path = request.uri.path;
    if (path.endsWith('/versions')) {
      return (
        200,
        {
          'versions': ['v1.11'],
        },
      );
    }
    if (path.endsWith('/login')) {
      if (request.method == 'GET') {
        return (
          200,
          {
            'flows': [
              {'type': 'm.login.password'},
            ],
          },
        );
      }
      if (refuseLogin) return (403, {'errcode': 'M_FORBIDDEN', 'error': ''});
      final name = (body['identifier']! as Map)['user'] as String;
      return (
        200,
        _grant(
          '@$name:hs.example',
          ownDeviceIds
              ? 'SERVER1'
              : body['device_id'] as String? ?? 'DEVICE${++_count}',
        ),
      );
    }
    if (path.endsWith('/refresh')) {
      refreshes++;
      if (refreshAnswer case (final status, final code)?) {
        return (status, {'errcode': code, 'error': ''});
      }
      final old = (body['refresh_token']! as String).substring(8);
      final owner = _expired.remove(old) ?? tokens.remove(old)!;
      return (200, _grant(owner.user, owner.device));
    }
    final token = request.headers.value('authorization')?.substring(7);
    final owner = tokens[token];
    if (owner == null) {
      return (
        401,
        {
          'errcode': 'M_UNKNOWN_TOKEN',
          'error': '',
          if (refreshable) 'soft_logout': true,
        },
      );
    }
    if (path.endsWith('/logout')) {
      tokens.remove(token);
      return (200, <String, Object?>{});
    }
    if (path.endsWith('/keys/query')) {
      return (200, {'device_keys': <String, Object?>{}});
    }
    if (path.endsWith('/filter')) return (200, {'filter_id': '1'});
    if (path.endsWith('/sync')) {
      syncs++;
      final first = request.uri.queryParameters['since'] == null;
      if (!first) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return (
        200,
        {
          'next_batch': 'batch-$syncs',
          if (first)
            'rooms': {
              'join': {
                '!room:hs.example': {
                  'timeline': {'events': <Object>[]},
                },
              },
            },
        },
      );
    }
    return (404, {'errcode': 'M_NOT_FOUND', 'error': ''});
  }

  Future<void> close() => _http.close(force: true);
}
