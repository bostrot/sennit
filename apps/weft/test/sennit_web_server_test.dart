import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/web/one_browser.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_store/weft_store.dart';

/// dart:io's WebSocket as the browser would use it.
class _ClientSocket implements FrameSocket {
  _ClientSocket(this._socket) : incoming = _socket.asBroadcastStream();
  final WebSocket _socket;
  @override
  final Stream<Object?> incoming;
  @override
  void add(Object frame) => _socket.add(frame);
  @override
  Future<void> close() => _socket.close();
}

void main() {
  late Directory bundle;
  late WeftDatabase db;
  late PairingRegistry registry;
  late SennitWebServer server;
  late StaticKey phoneKey;
  // What the phone's user does with a number-matching request.
  late void Function(PairingPrompt prompt) onPrompt;
  late List<PairingPrompt> prompts;

  setUp(() async {
    bundle = Directory.systemTemp.createTempSync('sennit-web-bundle');
    File('${bundle.path}/index.html').writeAsStringSync('<html>Sennit</html>');
    File('${bundle.path}/.sennit-web.json').writeAsStringSync('{}');
    db = WeftDatabase.openAt(':memory:');
    registry = PairingRegistry(SettingsStore(db));
    phoneKey = await StaticKey.generate();
    final demo = DemoChatRepository(uploadTick: Duration.zero);
    prompts = [];
    onPrompt = (_) {};
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => demo,
      deviceName: 'Test phone',
      lan: false,
      askToPair: (prompt) {
        prompts.add(prompt);
        onPrompt(prompt);
      },
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    db.dispose();
    bundle.deleteSync(recursive: true);
  });

  /// As a browser on the served page does, naming that page.
  Future<WebSocket> openSocket() => WebSocket.connect(
    'ws://127.0.0.1:${server.boundPort}/ws',
    headers: {'Origin': 'http://127.0.0.1:${server.boundPort}'},
  );

  Uri at(String path) => Uri.parse('http://127.0.0.1:${server.boundPort}$path');

  Future<HttpClientResponse> get(String path) async {
    final client = HttpClient();
    final request = await client.getUrl(at(path));
    return request.close();
  }

  test('serves the bundle and nothing outside it', () async {
    final index = await get('/');
    expect(index.statusCode, 200);
    expect(index.headers.contentType?.mimeType, 'text/html');
    await index.drain<void>();
    for (final path in [
      '/../pubspec.yaml',
      '/%2e%2e/etc/passwd',
      '/.sennit-web.json',
    ]) {
      final response = await get(path);
      expect(response.statusCode, 404, reason: path);
      await response.drain<void>();
    }
  });

  Future<(RemoteChatRepository, SecureLink)> connect(
    StaticKey browser, {
    String? token,
    Map<String, RpcHandler> handlers = const {},
  }) async {
    final socket = _ClientSocket(await openSocket());
    final initiator = HandshakeInitiator(
      self: browser,
      phonePublicKey: phoneKey.publicKey,
      name: 'Chrome · macOS',
      pairingToken: token,
    );
    socket.add(await initiator.start());
    final iterator = StreamIterator(socket.incoming);
    await iterator.moveNext();
    final session = await initiator.finish(iterator.current! as String);
    final rest = StreamController<Object?>();
    unawaited(() async {
      while (await iterator.moveNext()) {
        rest.add(iterator.current);
      }
      await rest.close();
    }());
    final link = SecureLink(
      socket,
      session,
      incoming: rest.stream,
      mostInPieces: SecureLink.mostForPage,
    );
    final repository = RemoteChatRepository(link, handlers: handlers);
    await repository.connect();
    return (repository, link);
  }

  test('a browser pairs with the token, then reconnects without it', () async {
    final browser = await StaticKey.generate();
    final token = registry.issueToken();
    final (first, _) = await connect(browser, token: token);
    expect(await first.watchChats().first, isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(registry.isPaired(browser.publicId), isTrue);
    await first.dispose();

    // The token was spent; the key is what counts now.
    expect(registry.tokenMatches(token), isFalse);
    final (second, _) = await connect(browser);
    expect(await second.watchChats().first, isNotEmpty);
    await second.dispose();
  });

  test('an unpaired browser without a token is turned away', () async {
    final stranger = await StaticKey.generate();
    await expectLater(
      connect(stranger),
      throwsA(
        isA<HandshakeException>().having(
          (e) => e.failure,
          'failure',
          HandshakeFailure.notPaired,
        ),
      ),
    );
  });

  test('revoking a browser ends its session and its next attempt', () async {
    final browser = await StaticKey.generate();
    final (repository, _) = await connect(
      browser,
      token: registry.issueToken(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    registry.revoke(browser.publicId);
    server.disconnect(browser.publicId);
    await repository.done.timeout(const Duration(seconds: 2));
    await expectLater(connect(browser), throwsA(isA<HandshakeException>()));
  });

  /// The browser's side of number matching, over a real socket: [onCode]
  /// gets the code it shows; returns the token, or throws the
  /// [PairingException].
  Future<String> pairByNumber(
    StaticKey browser, {
    void Function(int code)? onCode,
  }) async {
    final socket = _ClientSocket(await openSocket());
    final frames = StreamIterator(socket.incoming);
    try {
      final initiator = PairingInitiator(self: browser, name: 'Chrome · macOS');
      socket.add(await initiator.start());
      await frames.moveNext();
      socket.add(await initiator.answer(frames.current! as String));
      onCode?.call(initiator.code);
      await frames.moveNext();
      final result = await initiator.finish(frames.current! as String);
      expect(initiator.phonePublicKey, phoneKey.publicKey);
      expect(result.phoneName, 'Test phone');
      return result.token;
    } finally {
      await frames.cancel();
      await socket.close();
    }
  }

  Matcher fails(PairingFailure failure) => throwsA(
    isA<PairingException>().having((e) => e.failure, 'failure', failure),
  );

  group('number matching', () {
    test('picking the number the browser shows pairs it', () async {
      final shown = Completer<int>();
      onPrompt = (prompt) {
        expect(prompt.browserName, 'Chrome · macOS');
        expect(prompt.address, '127.0.0.1');
        expect(prompt.choices, hasLength(NumberPairing.choiceCount));
        unawaited(shown.future.then(prompt.choose));
      };
      final browser = await StaticKey.generate();
      final token = await pairByNumber(browser, onCode: shown.complete);
      expect(prompts.single.choices, contains(await shown.future));
      // Not paired yet: the browser still has to prove its key.
      expect(registry.isPaired(browser.publicId), isFalse);

      final (repository, _) = await connect(browser, token: token);
      expect(await repository.watchChats().first, isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(registry.isPaired(browser.publicId), isTrue);
      await repository.dispose();
    });

    test('picking another number refuses and pairs nothing', () async {
      final shown = Completer<int>();
      onPrompt = (prompt) => unawaited(
        shown.future.then(
          (code) => prompt.choose(prompt.choices.firstWhere((c) => c != code)),
        ),
      );
      final browser = await StaticKey.generate();
      await expectLater(
        pairByNumber(browser, onCode: shown.complete),
        fails(PairingFailure.mismatch),
      );
      expect(registry.isPaired(browser.publicId), isFalse);
    });

    test('saying no on the phone refuses', () async {
      onPrompt = (prompt) => prompt.choose(null);
      await expectLater(
        pairByNumber(await StaticKey.generate()),
        fails(PairingFailure.declined),
      );
    });

    test('the token only works for the key it was handed to', () async {
      final shown = Completer<int>();
      onPrompt = (prompt) => unawaited(shown.future.then(prompt.choose));
      final browser = await StaticKey.generate();
      final token = await pairByNumber(browser, onCode: shown.complete);
      final thief = await StaticKey.generate();
      await expectLater(
        connect(thief, token: token),
        throwsA(isA<HandshakeException>()),
      );
      expect(registry.isPaired(thief.publicId), isFalse);
    });

    test('a second request while one is open is told to wait', () async {
      final first = Completer<void>();
      onPrompt = (_) => first.complete();
      final open = pairByNumber(await StaticKey.generate());
      await first.future;
      await expectLater(
        pairByNumber(await StaticKey.generate()),
        fails(PairingFailure.busy),
      );
      prompts.single.choose(null);
      await expectLater(open, fails(PairingFailure.declined));
    });

    test('the prompt closes when the browser leaves', () async {
      final asked = Completer<PairingPrompt>();
      onPrompt = asked.complete;
      final socket = _ClientSocket(await openSocket());
      final frames = StreamIterator(socket.incoming);
      final initiator = PairingInitiator(
        self: await StaticKey.generate(),
        name: 'Chrome · macOS',
      );
      socket.add(await initiator.start());
      await frames.moveNext();
      socket.add(await initiator.answer(frames.current! as String));
      final prompt = await asked.future;
      await socket.close();
      await prompt.gone.timeout(const Duration(seconds: 2));
      await frames.cancel();
    });

    test('the relay path does not pair by number', () async {
      final toPhone = StreamController<Object?>();
      final fromPhone = <Object>[];
      final relayed = _ListSocket(toPhone.stream, fromPhone);
      final initiator = PairingInitiator(
        self: await StaticKey.generate(),
        name: 'Chrome · macOS',
      );
      toPhone.add(await initiator.start());
      await server.serveSocket(relayed, relayed: true);
      expect(prompts, isEmpty);
      await expectLater(
        initiator.answer(fromPhone.single as String),
        fails(PairingFailure.unavailable),
      );
      await toPhone.close();
    });
  });

  test('one key in two places is noted and nothing else happens', () async {
    await server.stop();
    final demo = DemoChatRepository(uploadTick: Duration.zero);
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => demo,
      deviceName: 'Test phone',
      lan: false,
      checkGap: const Duration(milliseconds: 20),
    );
    await server.start();
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');

    final storages = <String, String?>{};
    Future<RemoteChatRepository> open(String place) async {
      final (repository, _) = await connect(
        browser,
        handlers: BrowserNotes(
          hasKey: () => true,
          write: (note) => storages[place] = note,
          read: () => storages[place],
          tell: (_) {},
        ).handlers,
      );
      return repository;
    }

    // Two tabs, and a page from before the question.
    final open1 = [await open('here'), await open('here')];
    final (old, _) = await connect(browser);
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(registry.browsers.single.twoPlaces, isNull);

    final told = server.changes
        .where((_) => registry.browsers.single.twoPlaces != null)
        .first;
    final there = await open('there');
    await told.timeout(const Duration(seconds: 10));
    expect(server.sessions, hasLength(4));
    expect(await there.watchChats().first, isNotEmpty);
    for (final repository in [...open1, old, there]) {
      await repository.dispose();
    }
  });
}

class _ListSocket implements FrameSocket {
  _ListSocket(this.incoming, this.sent);
  @override
  final Stream<Object?> incoming;
  final List<Object> sent;
  @override
  void add(Object frame) => sent.add(frame);
  @override
  Future<void> close() async {}
}
