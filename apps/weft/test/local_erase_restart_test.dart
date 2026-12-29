import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/matrix_database_keys.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/account/account_deletion.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../../packages/weft_matrix/test/support/sign_in_server.dart';

/// Removing the account that was stopped half way — a part that could not go,
/// or the app killed in the middle — and the start after it. The app's own
/// start, with its real files; only the keychain and the server are stand-ins.
void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const keychain = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  late Directory root;
  late SignInServer server;
  late Map<String, String> secrets;

  setUp(() async {
    // The binding answers every request itself otherwise.
    HttpOverrides.global = null;
    // Where the keychain is asked without more ado.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    root = Directory.systemTemp.createTempSync('weft-erase-restart-');
    server = await SignInServer.start();
    secrets = {};
    messenger
      ..setMockMethodCallHandler(paths, (call) async => root.path)
      ..setMockMethodCallHandler(keychain, (call) async {
        final arguments = call.arguments as Map;
        final key = arguments['key'] as String?;
        switch (call.method) {
          case 'read':
            return secrets[key];
          case 'readAll':
            return Map.of(secrets);
          case 'containsKey':
            return secrets.containsKey(key);
          case 'write':
            secrets[key!] = arguments['value'] as String;
          case 'delete':
            secrets.remove(key);
          case 'deleteAll':
            secrets.clear();
        }
        return null;
      });
  });
  void letGo() => IOOverrides.global = null;

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    letGo();
    messenger
      ..setMockMethodCallHandler(paths, null)
      ..setMockMethodCallHandler(keychain, null);
    await server.close();
    root.deleteSync(recursive: true);
  });

  /// One run of the app.
  Future<ProviderContainer> start() async {
    final container = ProviderContainer(
      overrides: [
        matrixSessionProvider.overrideWith((ref) {
          final session = WeftMatrixSession(
            withEncryption: false,
            accountCheckTimeout: const Duration(milliseconds: 200),
            databaseKeys: KeychainMatrixDatabaseKeys(),
          );
          ref.onDispose(session.dispose);
          return session;
        }),
      ],
    );
    container
      ..listen(storesBootstrapProvider, (_, _) {})
      ..listen(sessionBootstrapProvider, (_, _) {});
    await container.read(storesBootstrapProvider.future);
    return container;
  }

  Future<void> stop(ProviderContainer app) async {
    final session = app.read(matrixSessionProvider);
    await session.dispose();
    app.dispose();
  }

  WeftStores storesOf(ProviderContainer app) => app.read(storesProvider);

  Future<void> signIn(ProviderContainer app, String user) async {
    await app.read(sessionBootstrapProvider.future);
    final session = app.read(matrixSessionProvider);
    await session.checkHomeserver(server.address);
    await session.loginWithPassword(username: user, password: 'invented');
    expect(session.state, WeftSessionState.ready);
    await session.client.database.storeInboundGroupSession(
      '!room:hs.example',
      'session-$user',
      'pickled',
      '{}',
      '{}',
      '{}',
      'sender',
      '{}',
    );
    storesOf(app).settings.setString('saved', user);
    secrets['recovery_key.@$user:hs.example'] = 'invented';
  }

  Future<List<String>> keys(ProviderContainer app) async => [
    for (final stored
        in await app
            .read(matrixSessionProvider)
            .client
            .database
            .getAllInboundGroupSessions())
      stored.sessionId,
  ];

  /// The Matrix database can be neither emptied nor deleted, as on a full disk
  /// while another program holds it.
  Future<void> hold(ProviderContainer app) async {
    final session = app.read(matrixSessionProvider);
    await (session.client.database as WeftMatrixStore).database!.execute(
      'CREATE TRIGGER stuck BEFORE DELETE ON box_client '
      "BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    IOOverrides.global = _Held(p.join(root.path, 'matrix', 'weft.sqlite'));
  }

  Future<void> expectRemoved(ProviderContainer app) async {
    expect(storesOf(app).db.eraseOwed, isFalse);
    expect(
      await app.read(sessionBootstrapProvider.future),
      WeftSessionState.loggedOut,
    );
    expect(app.read(matrixSessionProvider).client.userID, isNull);
    expect(await keys(app), isEmpty);
    expect(storesOf(app).settings.getString('saved'), isNull);
    expect(secrets.keys, isNot(contains(startsWith('recovery_key'))));
    // And the device is there for the next one.
    await signIn(app, 'ben');
    expect(app.read(matrixSessionProvider).client.userID, '@ben:hs.example');
  }

  test(
    'after a failed Matrix step the next start removes the account',
    () async {
      var app = await start();
      await signIn(app, 'ada');
      await hold(app);
      await app.read(forgetAccountProvider)();
      expect(app.read(localEraseProvider), LocalErase.owed);
      await stop(app);

      letGo();
      app = await start();
      await expectRemoved(app);
      await stop(app);
    },
  );

  test('while it stays, no start signs the account in', () async {
    var app = await start();
    await signIn(app, 'ada');
    await hold(app);
    await app.read(forgetAccountProvider)();
    await stop(app);

    app = await start();
    expect(storesOf(app).db.eraseOwed, isTrue);
    final syncs = server.syncs;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(app.read(sessionBootstrapProvider).isLoading, isTrue);
    expect(app.read(matrixSessionProvider).isInitialized, isFalse);
    expect(server.syncs, syncs);

    // "Try again", with the file let go of.
    letGo();
    await app.read(localEraseProvider.notifier).erase();
    expect(app.read(localEraseProvider), LocalErase.none);
    await expectRemoved(app);
    await stop(app);
  });

  test(
    'a start on a full disk asks for room, and not to start again',
    () async {
      var app = await start();
      await signIn(app, 'ada');
      final db = storesOf(app).db;
      db.raw.execute('DELETE FROM settings');
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        db.raw.execute(
          'CREATE TRIGGER full_$action BEFORE $action ON settings '
          "BEGIN SELECT RAISE(ABORT, 'full'); END",
        );
      }
      db.raw.execute(
        'CREATE TRIGGER kept BEFORE DELETE ON sync_state '
        "BEGIN SELECT RAISE(ABORT, 'full'); END",
      );
      db.raw.execute(
        "INSERT INTO sync_state (key, hlc, tracked) VALUES ('a', 'b', 0)",
      );
      await app.read(forgetAccountProvider)();
      await stop(app);

      app = await start().timeout(const Duration(seconds: 5));
      expect(storesOf(app).db.eraseOwed, isTrue);
      expect(app.read(sessionBootstrapProvider).isLoading, isTrue);
      await stop(app);
    },
  );

  test('the session goes on when another window has finished it', () async {
    var app = await start();
    await signIn(app, 'ada');
    storesOf(app).db.raw.execute(
      'CREATE TRIGGER stuck BEFORE DELETE ON settings '
      "BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    await app.read(forgetAccountProvider)();
    await stop(app);
    app = await start();
    final db = storesOf(app).db;
    expect(db.eraseOwed, isTrue);
    expect(app.read(sessionBootstrapProvider).isLoading, isTrue);
    for (final mark in db.eraseMarks) {
      File('${db.path}.erase-$mark').deleteSync();
    }
    expect(
      await app
          .read(sessionBootstrapProvider.future)
          .timeout(const Duration(seconds: 5)),
      WeftSessionState.loggedOut,
    );
    await stop(app);
  });

  for (final (moment, after) in [
    ('before the Matrix step', false),
    ('after the Matrix step', true),
  ]) {
    test('killed $moment, the next start finishes it', () async {
      var app = await start();
      await signIn(app, 'ada');
      final session = app.read(matrixSessionProvider);
      final db = storesOf(app).db;
      // What a kill leaves: the note, and the steps that were done.
      final name = await session.prepareErase();
      if (after) await session.clearLocalData();
      File('${db.path}.erase-$name').createSync();
      await stop(app);

      app = await start();
      await expectRemoved(app);
      await stop(app);
    });
  }

  test('an old note does not take who signed in since', () async {
    var app = await start();
    await signIn(app, 'ada');
    final session = app.read(matrixSessionProvider);
    final db = storesOf(app).db;
    final name = await session.prepareErase();
    // An older version, which does not know the note.
    await session.logout();
    await signIn(app, 'kim');
    File('${db.path}.erase-$name').createSync();
    await stop(app);

    app = await start();
    expect(storesOf(app).db.eraseOwed, isFalse);
    expect(
      await app.read(sessionBootstrapProvider.future),
      WeftSessionState.ready,
    );
    expect(app.read(matrixSessionProvider).client.userID, '@kim:hs.example');
    expect(await keys(app), ['session-kim']);
    await stop(app);
  });

  test('a full disk leaves the client the app was started with', () async {
    final app = await start();
    await signIn(app, 'ada');
    final session = app.read(matrixSessionProvider);
    final before = session.client;
    // What the notifications, the automatic replies and the transcription
    // listen to, once per run.
    final heard = <String>[];
    final listening = before.onSync.stream.listen(
      (update) => heard.add(update.nextBatch),
    );
    await (before.database as WeftMatrixStore).database!.execute(
      'CREATE TRIGGER stuck BEFORE DELETE ON box_client '
      "BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    await app.read(forgetAccountProvider)();
    expect(app.read(localEraseProvider), LocalErase.none);
    expect(app.read(matrixSessionProvider), same(session));
    expect(session.client, same(before));
    await signIn(app, 'ben');
    heard.clear();
    await waitUntil(() => heard.length > 1, 'news of the new account');
    await listening.cancel();
    await stop(app);
  });
}

/// Refuses to look at one file, which is what deleting it begins with.
final class _Held extends IOOverrides {
  _Held(this._path);

  final String _path;

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      path == _path
      ? throw FileSystemException('held', path)
      : super.fseGetTypeSync(path, followLinks);
}
