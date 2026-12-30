import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

/// Who is asked for another device or a recovery key after signing in, and
/// who is not, against the local Synapse from `tooling/docker`.
///
/// A new user on a first device was asked for a key they had never seen: the
/// session called itself unverified before its first sync had told it
/// anything about the account. So these run the ways to a first device
/// through a proxy that can be slow, or fail, or be cut off halfway.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const homeserver = String.fromEnvironment(
    'WEFT_HOMESERVER',
    defaultValue: 'localhost:8008',
  );
  const password = 'an-invented-password';

  final tempRoot = Directory.systemTemp.createTempSync('weft-first-');
  tearDownAll(() => tempRoot.deleteSync(recursive: true));

  late _Proxy proxy;
  setUp(() async => proxy = await _Proxy.start(homeserver));
  tearDown(() => proxy.close());

  var count = 0;
  String newUser() => 'mira${DateTime.now().microsecondsSinceEpoch}${count++}';

  /// A device: its database, its keychain and every state its session was in.
  Future<_Device> device({_Keychain? keychain, String? database}) async {
    final path = database ?? p.join(tempRoot.path, '${count++}.sqlite');
    final keys = keychain ?? _Keychain();
    final session = WeftMatrixSession(
      clientName: p.basenameWithoutExtension(path),
      recoveryKeys: keys,
      accountCheckTimeout: const Duration(seconds: 2),
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        p.basenameWithoutExtension(path),
        database: await openWeftSqfliteDatabase(path),
      ),
    );
    final states = <WeftSessionState>[];
    session.states.listen(states.add);
    await session.initialize();
    if (database == null) await session.checkHomeserver(proxy.address);
    addTearDown(session.dispose);
    return _Device(session, keys, states, path);
  }

  Future<void> createOnTheWeb(String user) =>
      proxy.post('/_matrix/client/v3/register', {
        'username': user,
        'password': password,
        'inhibit_login': true,
        'auth': {'type': 'm.login.dummy'},
      });

  test('an account made in Sennit is never asked, and gets its keys', () async {
    final phone = await device();
    await phone.session.register(username: newUser(), password: password);
    expect(phone.states, isNot(contains(WeftSessionState.unverified)));
    expect(phone.session.state, WeftSessionState.ready);

    expect(
      await phone.session.accountEncryption.settle(),
      AccountKeysState.ready,
    );
    expect(phone.session.needsVerification, isFalse);
    final backup = MatrixKeyBackup(
      phone.session.client,
      account: phone.session.accountEncryption,
    );
    expect((await backup.status()).state, KeyBackupState.upToDate);
    expect(looksLikeRecoveryKey((await backup.keptKey())!), isTrue);
  });

  test('an account made on the web, on its first phone', () async {
    final user = newUser();
    await createOnTheWeb(user);
    final phone = await device();
    await phone.session.loginWithPassword(username: user, password: password);
    expect(phone.states, isNot(contains(WeftSessionState.unverified)));
    expect(
      await phone.session.accountEncryption.settle(),
      AccountKeysState.ready,
    );
  });

  test('again after a sign-up that was stopped before the keys', () async {
    final user = newUser();
    final first = await device();
    await first.session.register(username: user, password: password);
    // The app is removed: the device stays on the account, answering nothing.
    final again = await device();
    await again.session.loginWithPassword(username: user, password: password);
    expect(again.states, isNot(contains(WeftSessionState.unverified)));
    expect(
      await again.session.accountEncryption.settle(),
      AccountKeysState.ready,
    );
  });

  for (final (name, path) in [
    ('before the keys are uploaded', '/device_signing/upload'),
    ('between the keys and their storage', 'cross_signing'),
    ('before the key is made the default', 'default_key'),
    ('before the backup', '/room_keys/version'),
    ('before this device is signed', '/keys/signatures/upload'),
  ]) {
    test('a setup cut off $name is finished later', () async {
      final phone = await device();
      final user = newUser();
      await phone.session.register(username: user, password: password);
      proxy.refuseWrites.add(path);
      await expectLater(
        phone.session.accountEncryption.settle(),
        throwsA(anything),
      );
      proxy.refuseWrites.clear();

      // The app is started again; the password is gone with the last run.
      phone.session.forgetPassword();
      final settled = await phone.session.accountEncryption
          .settle()
          .then<Object>((s) => s, onError: (Object e) => e);
      if (settled != AccountKeysState.ready) {
        // The server wants the password for replacing keys once uploaded.
        expect(path, isNot('/device_signing/upload'));
        phone.session.onPasswordStage = () async => password;
        expect(
          await phone.session.accountEncryption.settle(),
          AccountKeysState.ready,
          reason: 'after "$settled"',
        );
      }
      final kept = (await phone.keychain.read(phone.session.client.userID!))!;
      expect(kept.finished, isTrue);

      // The key that was kept is the one that opens the account.
      final other = await device();
      await other.session.loginWithPassword(username: user, password: password);
      expect(other.session.state, WeftSessionState.unverified);
      await MatrixKeyBackup(other.session.client).restore(kept.key);
      expect(
        (await other.session.accountEncryption.check()).state,
        AccountKeysState.ready,
      );
    });
  }

  group('an account with keys', () {
    late String user;
    late _Device laptop;
    setUp(() async {
      user = newUser();
      laptop = await device();
      await laptop.session.register(username: user, password: password);
      await laptop.session.accountEncryption.settle();
    });

    test('is asked on another device, and nothing is replaced', () async {
      final facts = await proxy.masterKey(laptop.session);
      final phone = await device();
      await phone.session.loginWithPassword(username: user, password: password);
      expect(phone.session.state, WeftSessionState.unverified);
      final keys = await phone.session.accountEncryption.check();
      expect(keys.hasRecoveryKey, isTrue);
      expect(keys.hasOtherDevices, isTrue);

      expect(
        await phone.session.accountEncryption.settle(),
        AccountKeysState.locked,
      );
      await expectLater(
        phone.session.accountEncryption.createRecovery(),
        throwsA(
          isA<KeyBackupException>().having(
            (e) => e.problem,
            'problem',
            KeyBackupProblem.alreadySetUp,
          ),
        ),
      );
      expect(await proxy.masterKey(laptop.session), facts);
    });

    test('is not asked where the key is still kept', () async {
      final phone = await device(keychain: laptop.keychain);
      await phone.session.loginWithPassword(username: user, password: password);
      expect(phone.states, isNot(contains(WeftSessionState.unverified)));
      expect(
        (await phone.session.accountEncryption.check()).state,
        AccountKeysState.ready,
      );
    });

    for (final (name, breakIt) in <(String, void Function(_Proxy))>[
      ('does not answer', (p) => p.delay = const Duration(seconds: 4)),
      ('fails', (p) => p.failReads = true),
    ]) {
      test('a server that $name is not an account without keys', () async {
        final before = await proxy.masterKey(laptop.session);
        final phone = await device();
        breakIt(proxy);
        await phone.session.loginWithPassword(
          username: user,
          password: password,
        );
        expect(phone.session.state, WeftSessionState.ready);
        if (proxy.failReads) {
          expect(
            await phone.session.accountEncryption.settle(),
            AccountKeysState.unknown,
          );
        }
        proxy
          ..delay = Duration.zero
          ..failReads = false;
        expect(
          await phone.session.accountEncryption.settle(),
          AccountKeysState.locked,
        );
        expect(await proxy.masterKey(laptop.session), before);
      });
    }

    test('starts over only when told to', () async {
      final before = await proxy.masterKey(laptop.session);
      final phone = await device();
      await phone.session.loginWithPassword(username: user, password: password);
      final key = await phone.session.accountEncryption.createRecovery(
        replaceExisting: true,
      );
      expect(await proxy.masterKey(laptop.session), isNot(before));
      expect(
        (await phone.keychain.read(phone.session.client.userID!))?.key,
        key,
      );
      expect(
        (await phone.session.accountEncryption.check()).state,
        AccountKeysState.ready,
      );
    });
  });
}

class _Device {
  _Device(this.session, this.keychain, this.states, this.database);

  final WeftMatrixSession session;
  final _Keychain keychain;
  final List<WeftSessionState> states;
  final String database;
}

/// Goes through text, as the platform's keychain does.
class _Keychain implements RecoveryKeyStore {
  final _entries = <String, String>{};

  @override
  Future<KeptRecoveryKey?> read(String userId) async =>
      KeptRecoveryKey.decode(_entries[userId]);

  @override
  Future<void> write(String userId, KeptRecoveryKey key) async =>
      _entries[userId] = key.encode();

  @override
  Future<void> delete(String userId) async => _entries.remove(userId);
}

/// Stands between the devices and the server, and lets a test be the bad
/// network.
class _Proxy {
  _Proxy(this._server, this._target);

  static Future<_Proxy> start(String target) async {
    final proxy = _Proxy(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      'http://$target',
    );
    proxy._server.listen((request) => unawaited(proxy._forward(request)));
    return proxy;
  }

  final HttpServer _server;
  final String _target;
  final _http = HttpClient();

  /// How long the questions about the account's keys take.
  Duration delay = Duration.zero;

  /// Whether those questions are answered with a gateway error.
  bool failReads = false;

  /// Parts of paths whose changes are refused.
  final refuseWrites = <String>{};

  String get address => 'http://127.0.0.1:${_server.port}';

  static final _asksForKeys = RegExp(
    r'keys/query|room_keys/version|account_data/m\.(secret|cross|megolm)',
  );

  Future<void> _forward(HttpRequest request) async {
    try {
      final body = await request.fold(
        <int>[],
        (all, part) => all..addAll(part),
      );
      final path = Uri.decodeFull(request.uri.path);
      final asks =
          _asksForKeys.hasMatch(path) &&
          (request.method == 'GET' || path.endsWith('keys/query'));
      if (asks) await Future<void>.delayed(delay);
      final refused =
          (asks && failReads) ||
          (request.method != 'GET' && refuseWrites.any(path.contains));
      if (refused) {
        request.response.statusCode = HttpStatus.badGateway;
        return await request.response.close();
      }
      final out = await _http.openUrl(
        request.method,
        Uri.parse('$_target${request.uri}'),
      );
      out.headers.contentType = ContentType.json;
      if (request.headers.value('authorization') case final token?) {
        out.headers.set('authorization', token);
      }
      out.add(body);
      final answer = await out.close();
      final text = await utf8.decodeStream(answer);
      request.response
        ..statusCode = answer.statusCode
        ..headers.contentType = ContentType.json
        // The server names its own address here, past this proxy.
        ..add(utf8.encode(text.replaceAll('"well_known"', '"well_known_"')));
      await request.response.close();
    } on Object {
      // The device went away in the middle of a request.
    }
  }

  Future<Map<String, Object?>> post(
    String path,
    Map<String, Object?> body, {
    String? token,
  }) async {
    final request = await _http.postUrl(Uri.parse('$_target$path'));
    request.headers.contentType = ContentType.json;
    if (token != null) request.headers.set('authorization', 'Bearer $token');
    request.add(utf8.encode(jsonEncode(body)));
    final answer = await request.close();
    expect(answer.statusCode, 200);
    return jsonDecode(await utf8.decodeStream(answer)) as Map<String, Object?>;
  }

  /// The account's public key as the server has it.
  Future<Object?> masterKey(WeftMatrixSession session) async {
    final user = session.client.userID!;
    final keys = await post('/_matrix/client/v3/keys/query', {
      'device_keys': {user: <String>[]},
    }, token: session.client.accessToken);
    final master = (keys['master_keys']! as Map<String, Object?>)[user];
    return ((master! as Map<String, Object?>)['keys']! as Map).values.single;
  }

  Future<void> close() async {
    _http.close(force: true);
    await _server.close(force: true);
  }
}
