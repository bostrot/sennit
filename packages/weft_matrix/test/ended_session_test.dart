import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

import 'support/sign_in_server.dart';

/// What happens to this device's data when the server ends the session.
///
/// The SDK empties its database then, encryption keys and all. Here the data
/// has to outlive it, and signing in to the same account again has to go on
/// with it. `integration_test/ended_session_test.dart` in the app checks the
/// same with real encryption against a real server.
void main() {
  late Directory root;
  late SignInServer server;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('weft-ended-');
    server = await SignInServer.start();
  });
  tearDown(() async {
    await server.close();
    root.deleteSync(recursive: true);
  });

  String path() => p.join(root.path, 'a.sqlite');

  /// How many pages a new connection may use, as if the disk were full.
  int? pages;
  Future<Database> connect() async {
    final database = await openWeftSqfliteDatabase(path());
    if (pages case final pages?) {
      await database.rawQuery('PRAGMA max_page_count = $pages');
    }
    return database;
  }

  /// The app started on the same database again and again, and not yet
  /// signed in.
  WeftMatrixSession closed() {
    final session = WeftMatrixSession(
      withEncryption: false,
      accountCheckTimeout: const Duration(milliseconds: 200),
      databaseOverride: () async => WeftMatrixStore.create(
        'ended',
        database: await connect(),
        connect: connect,
      ),
    );
    addTearDown(session.dispose);
    return session;
  }

  Future<WeftMatrixSession> start() async {
    final session = closed();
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

  Future<void> ended(WeftMatrixSession session) => waitUntil(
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
      await waitUntil(() => server.syncs > syncs + 1, 'another sync');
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

  /// As a full disk does: nothing goes from [table], or into it.
  Future<void> stick(
    WeftMatrixSession session,
    String table, {
    String what = 'DELETE',
  }) => (session.client.database as WeftMatrixStore).database!.execute(
    'CREATE TRIGGER stuck BEFORE $what ON $table '
    "BEGIN SELECT RAISE(ABORT, 'full'); END",
  );
  Future<void> makeRoom() async {
    final database = await connect();
    await database.execute('DROP TRIGGER stuck');
    await database.close();
  }

  Future<void> expectNewSignIn(WeftMatrixSession session) async {
    expect(session.state, WeftSessionState.loggedOut);
    expect(session.client.isLogged(), isFalse);
    expect(session.client.rooms, isEmpty);
    await session.checkHomeserver(server.address);
    await session.loginWithPassword(username: 'ben', password: 'invented');
    expect(session.client.userID, '@ben:hs.example');
    await waitUntil(() => session.client.rooms.length == 1, 'the room');
    final syncs = server.syncs;
    await waitUntil(() => server.syncs > syncs + 1, 'another sync');
    await session.dispose();
    final again = await start();
    expect(again.client.userID, '@ben:hs.example');
  }

  group('signing in again as another device on a full disk', () {
    for (final (what, table, action) in [
      ('nothing can be deleted', 'box_rooms', 'DELETE'),
      ('nothing can be written', 'box_inbound_group_session', 'INSERT'),
    ]) {
      test('fails and leaves the keys, when $what', () async {
        var session = await signedIn();
        server.endSessions();
        await ended(session);
        server.ownDeviceIds = true;
        await stick(session, table, what: action);
        await expectLater(
          session.loginWithPassword(username: 'ada', password: 'invented'),
          throwsA(anything),
        );
        expect(session.state, WeftSessionState.softLoggedOut);
        expect(session.endedSession?.userId, '@ada:hs.example');
        expect(await keys(session), ['session-1']);

        await session.dispose();
        await makeRoom();
        session = await start();
        await ended(session);
        expect(await keys(session), ['session-1']);
        await session.checkHomeserver(server.address);
        await session.loginWithPassword(username: 'ada', password: 'invented');
        expect(session.state, WeftSessionState.ready);
        expect(session.client.deviceID, 'SERVER1');
        expect(await keys(session), ['session-1']);
      });
    }
  });

  group('a database that cannot be emptied, as on a full disk,', () {
    Future<WeftMatrixSession> stuck() async {
      final session = await signedIn();
      await stick(session, 'box_client');
      return session;
    }

    test('is deleted, and the same client signs in again', () async {
      final session = await stuck();
      final before = session.client;
      await session.clearLocalData();
      expect(session.client, same(before));
      expect(await keys(session), isEmpty);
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
      // A directory in the way stands for a file somebody holds.
      final journal = Directory('${path()}-journal')..createSync();
      File(p.join(journal.path, 'x')).createSync();
      await expectLater(session.clearLocalData(), throwsA(anything));
      journal.deleteSync(recursive: true);
      await session.clearLocalData();
      await expectNewSignIn(session);
    });

    test('and has no room for the new one either, starts it later', () async {
      final session = await stuck();
      final marks = {?await session.prepareErase()};
      pages = 1;
      addTearDown(() => pages = null);
      await expectLater(
        session.clearLocalData(onlyOf: marks),
        throwsA(anything),
      );
      await expectLater(
        session.clearLocalData(onlyOf: marks),
        throwsA(anything),
      );
      pages = null;
      await session.clearLocalData(onlyOf: marks);
      await expectNewSignIn(session);
    });

    test('opens in the same run once there is room for its tables', () async {
      pages = 1;
      addTearDown(() => pages = null);
      await expectLater(start(), throwsA(anything));
      pages = null;
      expect((await start()).state, WeftSessionState.loggedOut);
    });
  });

  group('an erasing that is finished later', () {
    /// Signed in, asked to go, and stopped there.
    Future<Set<String>> owed() async {
      final session = await signedIn();
      final signIn = await session.prepareErase();
      expect(signIn, matches(RegExp(r'^[0-9a-f]{32}$')));
      await session.dispose();
      return {signIn!};
    }

    test('takes the account before the session opens', () async {
      final signIns = await owed();
      final session = closed();
      await session.clearLocalData(onlyOf: signIns);
      await session.initialize();
      expect(await keys(session), isEmpty);
      await expectNewSignIn(session);
    });

    test('takes it with the client open as well', () async {
      final session = await signedIn();
      final signIn = await session.prepareErase();
      await session.clearLocalData(onlyOf: {signIn!});
      expect(await keys(session), isEmpty);
      await expectNewSignIn(session);
    });

    test('deletes a database it cannot empty', () async {
      final session = await signedIn();
      final signIn = await session.prepareErase();
      await stick(session, 'box_client');
      await session.dispose();
      final next = closed();
      await next.clearLocalData(onlyOf: {signIn!});
      await next.initialize();
      expect(await keys(next), isEmpty);
      await expectNewSignIn(next);
    });

    // What an older version, which does not know of it, lets happen.
    for (final (who, how) in [
      ('ben', 'another account'),
      ('ada', 'the same account'),
    ]) {
      test('spares $how signed in since', () async {
        final signIns = await owed();
        var session = await start();
        await session.logout();
        await session.dispose();
        session = await signedIn(user: who);
        await session.dispose();

        session = closed();
        await session.clearLocalData(onlyOf: signIns);
        await session.initialize();
        expect(session.client.userID, '@$who:hs.example');
        expect(await keys(session), ['session-1']);
      });
    }

    test('spares the account signed in again on the same device', () async {
      final signIns = await owed();
      server.endSessions();
      var session = await start();
      await ended(session);
      final device = await session.client.database
          .getClient('Weft')
          .then((account) => account!['device_id']);
      await session.loginWithPassword(username: 'ada', password: 'invented');
      expect(session.client.deviceID, device);
      await session.dispose();

      session = closed();
      await session.clearLocalData(onlyOf: signIns);
      await session.initialize();
      expect(session.client.userID, '@ada:hs.example');
      expect(await keys(session), ['session-1']);
    });

    test('with no sign-in noted takes nothing', () async {
      final first = await signedIn();
      await first.dispose();
      final session = closed();
      await session.clearLocalData(onlyOf: {});
      await session.initialize();
      expect(await keys(session), ['session-1']);
    });

    test('by another window leaves one that can sign in', () async {
      final session = await signedIn();
      // The other window: the file is emptied, this client knows nothing.
      final other = closed();
      await other.clearLocalData();
      await session.forgetRemoved();
      await expectNewSignIn(session);
    });

    test('is not undone by a new token on its way', () async {
      server.refreshable = true;
      final session = await signedIn();
      final signIn = await session.prepareErase();
      server.expireTokens();
      await expectLater(session.client.refreshAccessToken(), throwsException);
      expect(server.refreshes, 0);
      await session.dispose();
      final next = closed();
      await next.clearLocalData(onlyOf: {signIn!});
      await next.initialize();
      expect(next.state, WeftSessionState.loggedOut);
    });
  });

  group('a token that runs out', () {
    setUp(() => server.refreshable = true);

    test('is replaced without a word', () async {
      final session = await signedIn();
      final states = <WeftSessionState>[];
      session.states.listen(states.add);
      server.expireTokens();
      await waitUntil(() => server.refreshes > 0, 'a refresh');
      final syncs = server.syncs;
      await waitUntil(() => server.syncs > syncs, 'a sync');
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
      await waitUntil(() => server.refreshes > 0, 'a refresh');
      expect(session.state, WeftSessionState.ready);
      server.refreshAnswer = null;
      final syncs = server.syncs;
      await waitUntil(() => server.syncs > syncs, 'a sync');
      expect(session.state, WeftSessionState.ready);
      expect(await keys(session), ['session-1']);
    });
  });
}
