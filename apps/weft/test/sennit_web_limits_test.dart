import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/web/limited_socket.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/phone_connection_errors.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_store/weft_store.dart';

import 'support/line_to_phone.dart';

/// The server's size and time limits, and how connections end.
class _Client implements FrameSocket {
  _Client(this.socket) : frames = StreamIterator(socket);
  final WebSocket socket;
  final StreamIterator<Object?> frames;

  @override
  Stream<Object?> get incoming => _rest();
  Stream<Object?> _rest() async* {
    while (await frames.moveNext()) {
      yield frames.current;
    }
  }

  Future<String?> next() async =>
      await frames.moveNext() ? frames.current as String? : null;

  /// Completes when the server ends the connection.
  Future<void> ended() async {
    while (await frames.moveNext()) {}
  }

  @override
  void add(Object frame) => socket.add(frame);
  @override
  Future<void> close() => socket.close();
}

/// A connection that has said nothing yet.
class _Waiting implements FrameSocket {
  final _frames = StreamController<Object?>();
  final ended = Completer<void>();

  @override
  Stream<Object?> get incoming => _frames.stream;
  @override
  void add(Object frame) {}
  @override
  Future<void> close() async {
    unawaited(_frames.close());
    if (!ended.isCompleted) ended.complete();
  }
}

/// A browser that can vanish: from then on nothing answers, and the connection
/// is never closed.
class _Vanishing implements FrameSocket {
  _Vanishing(this.socket) {
    _reading = socket.listen(_frames.add, onDone: _frames.close);
  }
  final WebSocket socket;
  // Closes with the connection.
  // ignore: close_sinks
  final _frames = StreamController<Object?>();
  late final StreamSubscription<Object?> _reading;

  void vanish() => _reading.pause();

  @override
  Stream<Object?> get incoming => _frames.stream;
  @override
  void add(Object frame) => socket.add(frame);
  @override
  Future<void> close() => socket.close();
}

/// Lets a test act in the middle of a handshake.
class _Registry extends PairingRegistry {
  _Registry(super.settings);

  void Function()? onLookUp;

  @override
  bool isPaired(String key) {
    final result = super.isPaired(key);
    final act = onLookUp;
    onLookUp = null;
    act?.call();
    return result;
  }
}

void main() {
  const soon = Duration(seconds: 3);
  late Directory bundle;
  late WeftDatabase db;
  late _Registry registry;
  late SennitWebServer server;
  late StaticKey phoneKey;
  late List<PairingPrompt> prompts;

  setUp(() async {
    bundle = Directory.systemTemp.createTempSync('sennit-web-bundle');
    File('${bundle.path}/index.html').writeAsStringSync('<html>Sennit</html>');
    db = WeftDatabase.openAt(':memory:');
    registry = _Registry(SettingsStore(db));
    phoneKey = await StaticKey.generate();
    final demo = DemoChatRepository(uploadTick: Duration.zero);
    prompts = [];
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => demo,
      deviceName: 'Test phone',
      lan: false,
      askToPair: prompts.add,
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    db.dispose();
    bundle.deleteSync(recursive: true);
  });

  String home() => '127.0.0.1:${server.boundPort}';

  Future<_Client> open({String? host, String? origin}) async => _Client(
    await WebSocket.connect(
      'ws://${home()}/ws',
      headers: {
        'Host': host ?? home(),
        'Origin': origin ?? 'http://${host ?? home()}',
      },
    ),
  );

  Future<HandshakeInitiator> hello(StaticKey browser, {String? token}) async =>
      HandshakeInitiator(
        self: browser,
        phonePublicKey: phoneKey.publicKey,
        name: 'Chrome · macOS',
        pairingToken: token,
      );

  /// Asks to pair and reveals its number; the phone's next word is the verdict.
  Future<(_Client, PairingInitiator)> ask({
    String? host,
    String? origin,
  }) async {
    final client = await open(host: host, origin: origin);
    final pairing = PairingInitiator(
      self: await StaticKey.generate(),
      name: 'Chrome · macOS',
    );
    client.add(await pairing.start());
    client.add(await pairing.answer((await client.next())!));
    return (client, pairing);
  }

  Matcher refused(PairingFailure failure) => throwsA(
    isA<PairingException>().having((e) => e.failure, 'failure', failure),
  );

  /// The upgrade by hand: what the server answers, and whether it hangs up on
  /// [message], the bytes of a WebSocket frame.
  Future<({String answer, bool ended})> knock(List<int> message) async {
    final socket = await Socket.connect('127.0.0.1', server.boundPort!);
    final answer = StringBuffer();
    final upgraded = Completer<void>();
    final ended = Completer<void>();
    void end([Object? _]) {
      if (!ended.isCompleted) ended.complete();
    }

    unawaited(socket.done.then<void>((_) {}, onError: end));
    socket.listen(
      (data) {
        answer.write(latin1.decode(data));
        if (!upgraded.isCompleted && '$answer'.contains('\r\n\r\n')) {
          upgraded.complete();
        }
      },
      onDone: end,
      onError: end,
    );
    socket.write(
      'GET /ws HTTP/1.1\r\nHost: ${home()}\r\nOrigin: http://${home()}\r\n'
      'Connection: Upgrade\r\nUpgrade: websocket\r\n'
      'Sec-WebSocket-Version: 13\r\n'
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
      'Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n',
    );
    await upgraded.future.timeout(soon);
    socket.add(message);
    await ended.future.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {},
    );
    final isEnded = ended.isCompleted;
    socket.destroy();
    return (answer: '$answer'.toLowerCase(), ended: isEnded);
  }

  test('the size limit for the first message', () async {
    final head = [0x81, 0xff, 0, 0, 0, 0, 0, 0x10, 0, 0, 0, 0, 0, 0];
    final long = await knock([
      ...head,
      ...List.filled(SennitWebServer.mostAtFirst, 0x20),
    ]);
    expect(long.ended, isTrue);
    final short = await knock([...head, ...List.filled(1024, 0x20)]);
    expect(short.ended, isFalse);
    // Compression is off.
    expect(short.answer, contains('101'));
    expect(short.answer, isNot(contains('permessage-deflate')));
  });

  test('a first message that is not one of ours ends the connection', () async {
    for (final first in [
      jsonEncode({'v': 1, 'e': '!', 'c': '!'}),
      jsonEncode({'v': 1, 'e': 'AAAA', 'c': 'AAAA'}),
      jsonEncode({'v': 1, 'e': phoneKey.publicId, 'c': 'AAAA'}),
      jsonEncode({'pair': 1, 's': '!', 'e': '!', 'h': '!'}),
    ]) {
      final client = await open();
      client.add(first);
      await client.ended().timeout(soon, onTimeout: () => fail('open: $first'));
    }
  });

  test('pairing by number starts from the served page', () async {
    await expectLater(
      ask(origin: 'http://example.org'),
      refused(PairingFailure.unavailable),
    );
    await expectLater(
      ask(host: 'example.org:8787'),
      refused(PairingFailure.unavailable),
    );
    expect(prompts, isEmpty);
  });

  test('switching off or removing during the exchange ends it', () async {
    final browser = await StaticKey.generate();
    for (final meanwhile in [
      () => unawaited(server.stop()),
      () {
        registry.revoke(browser.publicId);
        server.disconnect(browser.publicId);
      },
    ]) {
      await server.start();
      registry.pair(browser.publicId, 'Chrome · macOS');
      // During the handshake.
      registry.onLookUp = () => scheduleMicrotask(meanwhile);
      final client = await open();
      client.add(await (await hello(browser)).start());
      await client.ended().timeout(soon);
      expect(server.sessions, isEmpty);
    }
  });

  test('the pairing is looked up again with the first frame', () async {
    final browser = await StaticKey.generate();
    final token = registry.issueToken();
    final client = await open();
    final first = await hello(browser, token: token);
    client.add(await first.start());
    final session = await first.finish((await client.next())!);
    registry.pair('another-browser', 'Other');
    final remote = RemoteChatRepository(
      SecureLink(
        client,
        session,
        incoming: client.incoming,
        mostInPieces: SecureLink.mostForPage,
      ),
    );
    await expectLater(remote.connect().timeout(soon), throwsA(anything));
    expect(registry.isPaired(browser.publicId), isFalse);
  });

  test('two browsers can ask one after the other', () async {
    final silent = await open();
    silent.add(
      await PairingInitiator(
        self: await StaticKey.generate(),
        name: 'Firefox',
      ).start(),
    );
    await silent.next();
    final (client, _) = await ask();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(prompts, hasLength(1));
    await silent.close();
    await client.close();
  });

  test('a request that came to nothing is followed by a pause', () async {
    final (client, pairing) = await ask();
    while (prompts.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    prompts.single.choose(null);
    await expectLater(
      pairing.finish((await client.next())!),
      refused(PairingFailure.declined),
    );
    await expectLater(
      ask(),
      throwsA(
        isA<PairingException>()
            .having((e) => e.failure, 'failure', PairingFailure.busy)
            .having((e) => e.wait?.inSeconds, 'wait', inInclusiveRange(10, 15)),
      ),
    );
    expect(prompts, hasLength(1));
  });

  test('the pauses grow, reach everybody, and end', () {
    var now = DateTime(2026);
    final guard = PairingGuard(now: () => now);
    expect(guard.pauseOf('a'), isNull);
    guard.failed('a');
    expect(guard.pauseOf('a'), const Duration(seconds: 15));
    expect(guard.pauseOf('b'), isNull);
    now = now.add(const Duration(seconds: 15));
    expect(guard.pauseOf('a'), isNull);
    guard.failed('a');
    expect(guard.pauseOf('a'), const Duration(minutes: 1));
    guard.failed('b');
    expect(guard.pauseOf('c'), PairingGuard.pauseForAll);
    now = now.add(PairingGuard.pauseForAll);
    expect(guard.pauseOf('c'), isNull);
    guard.failed('c');
    guard.allow();
    expect(guard.pauseOf('c'), isNull);
  });

  test('the time limit for the first frame', () async {
    await server.stop();
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => DemoChatRepository(uploadTick: Duration.zero),
      deviceName: 'Test phone',
      lan: false,
      patience: const Duration(milliseconds: 200),
    );
    await server.start();
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final client = await open();
    client.add(await (await hello(browser)).start());
    await client.ended().timeout(soon);
    expect(server.sessions, isEmpty);
  });

  test('a paired browser stays paired under any name', () async {
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final client = await open(host: 'phone.example.org', origin: 'https://x.y');
    final first = await hello(browser);
    client.add(await first.start());
    final session = await first.finish((await client.next())!);
    final remote = RemoteChatRepository(
      SecureLink(
        client,
        session,
        incoming: client.incoming,
        mostInPieces: SecureLink.mostForPage,
      ),
    );
    await remote.connect().timeout(soon);
    expect(await remote.watchChats().first, isNotEmpty);
    await remote.dispose();
  });

  test('which pages may ask by number', () {
    bool may(String host, [String scheme = 'http']) =>
        SennitWebServer.isOwnPage(host: host, origin: '$scheme://$host');
    expect(may('192.168.1.20:8787'), isTrue);
    expect(may('[fd00::1]:8787'), isTrue);
    expect(may('localhost:8787'), isTrue);
    expect(may('phone.local:8787'), isTrue);
    for (final own in ['phone.lan', 'phone.home.arpa:8787', 'phone.internal']) {
      expect(may(own), isTrue, reason: own);
    }
    expect(may('phone.example.org'), isFalse);
    expect(may('phone.fritz.box:8787'), isFalse);
    expect(SennitWebServer.isOwnPage(host: '192.168.1.20:8787'), isFalse);
  });

  test('only so many requests in a minute', () async {
    Duration? wait;
    for (var i = 0; i <= PairingGuard.mostStarts; i++) {
      expect(wait, isNull);
      final client = await open();
      final pairing = PairingInitiator(
        self: await StaticKey.generate(),
        name: 'Chrome',
      );
      client.add(await pairing.start());
      try {
        await pairing.answer((await client.next())!);
      } on PairingException catch (e) {
        wait = e.wait;
      }
      await client.close();
    }
    expect(wait, isNotNull);
    expect(prompts, isEmpty);
  });

  test('requests are counted by address and in all', () {
    var now = DateTime(2026);
    final guard = PairingGuard(now: () => now);
    for (var i = 0; i < PairingGuard.mostStarts; i++) {
      expect(guard.start('a'), isNull);
      now = now.add(const Duration(seconds: 1));
    }
    expect(guard.start('a'), const Duration(seconds: 55));
    for (
      var i = PairingGuard.mostStarts;
      i < PairingGuard.mostStartsInAll;
      i++
    ) {
      expect(guard.start('b$i'), isNull);
    }
    expect(guard.start('c'), isNotNull);
    now = now.add(PairingGuard.startsWithin);
    expect(guard.start('a'), isNull);
  });

  test('closing takes at most a moment', () async {
    final listener = await LimitedListener.bind(
      '127.0.0.1',
      0,
      limit: 1024,
      places: Places(most: 8, mostFrom: 8),
    );
    final web = HttpServer.listenOn(listener);
    final served = Completer<LimitedWebSocket>();
    web.listen(
      (request) async =>
          served.complete(await upgradeWithLimit(request, listener)),
    );
    final browser = await WebSocket.connect('ws://127.0.0.1:${web.port}/');
    final socket = await served.future;
    for (var i = 0; i < 64; i++) {
      socket.add('x' * (256 * 1024));
    }
    unawaited(socket.close());
    await socket.connection.done
        .then<void>((_) {}, onError: (_) {})
        .timeout(soon);
    unawaited(browser.close());
    await listener.close();
    await web.close(force: true);
  });

  /// Whether a browser gets all the way in.
  Future<bool> getsIn(StaticKey browser, {String? token}) async {
    final client = await open();
    final first = await hello(browser, token: token);
    client.add(await first.start());
    final reply = await client.next().timeout(soon);
    if (reply == null) return false;
    final remote = RemoteChatRepository(
      SecureLink(
        client,
        await first.finish(reply),
        incoming: client.incoming,
        mostInPieces: SecureLink.mostForPage,
      ),
    );
    await remote.connect().timeout(soon);
    return true;
  }

  test('48 tabs of one browser come back at once', () async {
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    // Another browser with as many tabs is in.
    for (var i = 0; i < 48; i++) {
      final line = LineToPhone(server, address: '10.0.0.1');
      expect(await line.getIn(browser, phoneKey), isNotNull);
    }
    // What the page's files come over, and all tabs before the first is in.
    final files = [
      for (var i = 0; i < 6; i++)
        await Socket.connect('127.0.0.1', server.boundPort!),
    ];
    final tabs = [for (var i = 0; i < 48; i++) await open()];
    final areIn = await Future.wait([
      for (final tab in tabs)
        () async {
          final first = await hello(browser);
          tab.add(await first.start());
          final reply = await tab.next();
          if (reply == null) return false;
          final remote = RemoteChatRepository(
            SecureLink(
              tab,
              await first.finish(reply),
              incoming: tab.incoming,
              mostInPieces: SecureLink.mostForPage,
            ),
          );
          await remote.connect();
          return true;
        }().timeout(const Duration(seconds: 20), onTimeout: () => false),
    ]);
    expect(areIn, everyElement(isTrue));
    expect(server.sessions, hasLength(96));
    for (final socket in files) {
      socket.destroy();
    }
  });

  test('web and browser connections together', () async {
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final browsers = [
      for (var i = 0; i < 96; i++) LineToPhone(server, address: '10.0.1.$i'),
    ];
    for (final line in browsers) {
      expect(await line.getIn(browser, phoneKey), isNotNull);
    }
    // Browsers that say nothing yet, and web connections without a request.
    final waiting = [
      for (var i = 0; i < 80; i++)
        LineToPhone(server, address: '10.0.0.${i % 4}'),
    ];
    final ended = <int>{};
    final web = <Socket>[];
    for (var i = 0; i < 50; i++) {
      final socket = await Socket.connect('127.0.0.1', server.boundPort!);
      void end([Object? _]) => ended.add(i);
      unawaited(socket.done.then<void>(end, onError: end));
      socket.listen((_) {}, onDone: end, onError: end);
      web.add(socket);
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final count =
        browsers.where((line) => !line.isOver).length +
        waiting.where((line) => !line.isOver).length +
        web.length -
        ended.length;
    // Half of what a system may allow. The rest is for the app.
    expect(count, 128);
    // Who is in stays in.
    expect(browsers.where((line) => line.isOver), isEmpty);
    expect(server.sessions, hasLength(96));

    // A page still loads, and hears to try again later.
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('http://${home()}/'));
    final page = await (await request.close()).transform(utf8.decoder).join();
    expect(page, contains('Sennit'));
    client.close(force: true);
    final another = await open();
    another.add(await (await hello(browser)).start());
    await another.ended().timeout(soon);
    expect(another.socket.closeCode, kTryAgainLater);
    expect(server.sessions, hasLength(96));

    // It gets in once another leaves.
    await browsers.first.close();
    await pumpEventQueue();
    expect(await getsIn(browser), isTrue);
    for (final socket in web) {
      socket.destroy();
    }
  });

  group('browsers that are in are asked whether they are still there', () {
    const every = Duration(milliseconds: 400);
    late StaticKey browser;

    setUp(() async {
      await server.stop();
      server = SennitWebServer(
        bundle: bundle,
        key: phoneKey,
        registry: registry,
        repository: () => DemoChatRepository(uploadTick: Duration.zero),
        deviceName: 'Test phone',
        lan: false,
        pingEvery: every,
      );
      await server.start();
      browser = await StaticKey.generate();
      registry.pair(browser.publicId, 'Chrome · macOS');
    });

    Future<(_Vanishing, RemoteChatRepository)> comeIn() async {
      final tab = _Vanishing(await WebSocket.connect('ws://${home()}/ws'));
      final frames = StreamIterator(tab.incoming);
      final first = await hello(browser);
      tab.add(await first.start());
      expect(await frames.moveNext(), isTrue);
      final session = await first.finish(frames.current! as String);
      final rest = StreamController<Object?>();
      unawaited(() async {
        while (await frames.moveNext()) {
          rest.add(frames.current);
        }
        await rest.close();
      }());
      final remote = RemoteChatRepository(
        SecureLink(
          tab,
          session,
          incoming: rest.stream,
          mostInPieces: SecureLink.mostForPage,
        ),
      );
      await remote.connect().timeout(soon);
      return (tab, remote);
    }

    test('the places of those that are gone become free', () async {
      final tabs = <_Vanishing>[];
      for (var i = 0; i < SennitWebServer.mostBrowsers; i++) {
        final (tab, _) = await comeIn();
        tabs.add(tab..vanish());
      }
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (server.sessions.isNotEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(server.sessions, isEmpty);
      final (_, remote) = await comeIn();
      expect(await remote.watchChats().first, isNotEmpty);
    });

    test('one that is only quiet stays', () async {
      final (tab, remote) = await comeIn();
      await Future<void>.delayed(every * 6);
      expect(tab.socket.readyState, WebSocket.open);
      expect(server.sessions, hasLength(1));
      expect(await remote.watchChats().first, isNotEmpty);
    });
  });

  test('whatever a browser sends is a sign of life', () async {
    const every = Duration(milliseconds: 300);
    final listener = await LimitedListener.bind(
      '127.0.0.1',
      0,
      limit: 1024,
      places: Places(most: 8, mostFrom: 8),
    );
    final web = HttpServer.listenOn(listener);
    final served = Completer<LimitedWebSocket>();
    web.listen(
      (request) async =>
          served.complete(await upgradeWithLimit(request, listener)),
    );
    // Ends with the phone's side.
    // ignore: close_sinks
    final browser = await WebSocket.connect('ws://127.0.0.1:${web.port}/');
    final phone = await served.future;
    var got = 0;
    var isOver = false;
    final there = phone.incoming.listen(
      (_) => got++,
      onDone: () => isOver = true,
    );
    // Not listened to, it answers no ping.
    phone.watch(every);
    for (var i = 0; i < 20; i++) {
      browser.add('x');
      await Future<void>.delayed(every ~/ 3);
    }
    expect(got, 20);
    expect(isOver, isFalse);
    await Future<void>.delayed(every * 4);
    expect(isOver, isTrue);
    await there.cancel();
    phone.connection.destroy();
    await web.close(force: true);
    await listener.close();
  });

  test('a slow line has the time it needs', () async {
    const every = Duration(milliseconds: 200);
    const pieces = 128;
    final listener = await LimitedListener.bind(
      '127.0.0.1',
      0,
      limit: 1024,
      places: Places(most: 8, mostFrom: 8),
    );
    final web = HttpServer.listenOn(listener);
    final served = Completer<LimitedWebSocket>();
    web.listen(
      (request) async =>
          served.complete(await upgradeWithLimit(request, listener)),
    );
    // Ends with the phone's side.
    // ignore: close_sinks
    final browser = await WebSocket.connect('ws://127.0.0.1:${web.port}/');
    var got = 0;
    final all = Completer<void>();
    final reading = browser.listen((data) {
      if (++got == pieces) all.complete();
    });
    final phone = await served.future;
    final there = phone.incoming.listen((_) {});
    phone.watch(every);
    reading.pause();
    for (var i = 0; i < pieces; i++) {
      phone.add('x' * (256 * 1024));
    }
    // Takes nothing for much longer than it has for an answer.
    await Future<void>.delayed(every * 6);
    expect(phone.connection.isBehind, isTrue);
    reading.resume();
    await all.future.timeout(const Duration(seconds: 20));
    expect(phone.connection.isBehind, isFalse);
    expect(browser.readyState, WebSocket.open);
    // Then it is asked again.
    reading.pause();
    await phone.connection.done
        .then<void>((_) {}, onError: (_) {})
        .timeout(
          const Duration(seconds: 3),
          onTimeout: () => fail('nobody asked'),
        );
    await reading.cancel();
    await there.cancel();
    await web.close(force: true);
    await listener.close();
  });

  test('a slow line holds no file open', () async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    const size = 24 * 1024 * 1024;
    final big = File('${bundle.path}/main.dart.js')
      ..writeAsBytesSync(Uint8List(size)..fillRange(0, size, 7));
    final path = big.resolveSymbolicLinksSync();
    // The files this process has open, by name.
    Future<int> held() async {
      if (Platform.isLinux) {
        return Directory('/proc/self/fd').listSync().where((fd) {
          try {
            return Link(fd.path).targetSync() == path;
          } on FileSystemException {
            return false;
          }
        }).length;
      }
      final all = await Process.run('lsof', ['-a', '-p', '$pid', path]);
      return '${all.stdout}'.split('\n').where((l) => l.contains(path)).length;
    }

    final slow = [
      for (var i = 0; i < 12; i++)
        await Socket.connect('127.0.0.1', server.boundPort!),
    ];
    for (final socket in slow) {
      // Asks, and takes nothing.
      socket
        ..listen((_) {}).pause()
        ..write('GET /main.dart.js HTTP/1.1\r\nHost: ${home()}\r\n\r\n');
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(await held(), 0);
    // Whole for one that takes it.
    final client = HttpClient();
    final request = await client.getUrl(
      Uri.parse('http://${home()}/main.dart.js'),
    );
    var got = 0;
    await for (final data in await request.close()) {
      expect(data.every((byte) => byte == 7), isTrue);
      got += data.length;
    }
    expect(got, size);
    client.close(force: true);
    for (final socket in slow) {
      socket.destroy();
    }
  });

  test('paired browsers and the QR code beside many connections', () async {
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    var isOver = false;
    // More than there are places, each one coming back when it was ended.
    Future<void> comeBack(int i) async {
      while (!isOver) {
        // ignore: close_sinks
        final waiting = _Waiting();
        unawaited(server.serveSocket(waiting, address: '10.0.0.${i % 4}'));
        await waiting.ended.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    final others = [for (var i = 0; i < 120; i++) comeBack(i)];
    for (var i = 0; i < 10; i++) {
      expect(await getsIn(browser), isTrue);
      expect(
        await getsIn(await StaticKey.generate(), token: registry.issueToken()),
        isTrue,
      );
    }
    isOver = true;
    await server.stop();
    await Future.wait(others).timeout(soon);
  });

  test('the browser the phone is asking about keeps its place', () async {
    final (client, pairing) = await ask();
    while (prompts.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (var i = 0; i < 200; i++) {
      unawaited(server.serveSocket(_Waiting(), address: '127.0.0.1'));
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    prompts.single.choose(pairing.code);
    final result = await pairing.finish((await client.next().timeout(soon))!);
    expect(result.token, isNotEmpty);
  });

  test('who makes room', () {
    final places = Places<String>(most: 4, mostFrom: 3);
    expect(places.take('a1', 'a'), isNull);
    expect(places.take('b1', 'b'), isNull);
    expect(places.take('b2', 'b'), isNull);
    expect(places.take('b3', 'b'), isNull);
    // The address has its share: its own oldest.
    expect(places.take('b4', 'b'), 'b1');
    // All taken: the oldest of the address with the most.
    expect(places.take('c1', 'c'), 'b2');
    places.leave('a1');
    expect(places.take('c2', 'c'), isNull);
  });

  test('who is kept makes no room', () {
    final places = Places<String>(most: 4, mostFrom: 3, mostKept: 2)
      ..take('a1', 'a')
      ..take('a2', 'a')
      ..take('a3', 'a');
    expect([places.keep('a1'), places.keep('a2')], everyElement(isTrue));
    expect(places.isFull, isTrue);
    expect(places.keep('a3'), isFalse);
    expect(places.take('a4', 'a'), isNull);
    expect(places.take('b1', 'b'), 'a3');
    expect(places.take('b2', 'b'), 'a4');
    expect(places.length, 4);
    // One that ends goes before the others.
    places.release('a2');
    expect(places.take('b3', 'b'), 'b1');
    expect(places.take('b4', 'b'), 'b2');
    expect(places.take('c1', 'c'), 'b3');
    places.leave('a1');
    expect(places.length, 3);
  });

  test('the limits for web requests', () async {
    await server.stop();
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => DemoChatRepository(uploadTick: Duration.zero),
      deviceName: 'Test phone',
      lan: false,
      patience: const Duration(milliseconds: 400),
    );
    await server.start();

    Future<({Socket socket, Future<void> ended})> begin(int size) async {
      // ignore: close_sinks
      final socket = await Socket.connect('127.0.0.1', server.boundPort!);
      final ended = Completer<void>();
      void end([Object? _]) {
        if (!ended.isCompleted) ended.complete();
      }

      unawaited(socket.done.then<void>(end, onError: end));
      socket
        ..listen((_) {}, onDone: end, onError: end)
        ..write('GET / HTTP/1.1\r\nX: ${'x' * size}');
      return (socket: socket, ended: ended.future);
    }

    // By size, and by time.
    for (final size in [SennitWebServer.mostAtFirst, 10]) {
      final request = await begin(size);
      await request.ended.timeout(soon);
      request.socket.destroy();
    }
    // Requests one after the other on one connection each count by themselves.
    final client = HttpClient()..maxConnectionsPerHost = 1;
    for (var i = 0; i < 30; i++) {
      final request = await client.getUrl(Uri.parse('http://${home()}/'));
      request.headers.set('X', 'x' * 2048);
      final response = await request.close();
      expect(response.statusCode, 200);
      await response.drain<void>();
    }
    client.close(force: true);
  });

  test('the phone says when many requests make others wait', () async {
    expect(server.isHeldUp, isFalse);
    final changed = server.changes.where((_) => server.isHeldUp).first;
    for (var i = 0; i < PairingGuard.mostStartsInAll; i++) {
      server.guard.start('10.0.0.$i');
    }
    await expectLater(ask(), refused(PairingFailure.busy));
    await changed.timeout(soon);

    var now = DateTime(2026);
    final guard = PairingGuard(now: () => now);
    for (var i = 0; i < PairingGuard.mostStartsInAll; i++) {
      guard.start('$i');
    }
    // Nobody had to wait yet.
    expect(guard.isHeldUp, isFalse);
    guard.start('other');
    expect(guard.isHeldUp, isTrue);
    now = now.add(PairingGuard.heldUpFor);
    expect(guard.isHeldUp, isFalse);
  });

  test('the notice comes again, and goes with a pairing', () async {
    final said = <bool>[];
    final listening = server.changes.listen((_) => said.add(server.isHeldUp));
    addTearDown(listening.cancel);

    /// Browsers wait because of many requests; what the screen heard.
    Future<List<bool>> hold() async {
      said.clear();
      for (var i = 0; i < PairingGuard.mostStartsInAll; i++) {
        server.guard.start('10.0.0.$i');
      }
      for (var i = 0; i < 2; i++) {
        await expectLater(ask(), refused(PairingFailure.busy));
      }
      await pumpEventQueue();
      return [...said];
    }

    expect(await hold(), [true]);
    said.clear();
    expect(
      await getsIn(await StaticKey.generate(), token: registry.issueToken()),
      isTrue,
    );
    await pumpEventQueue();
    expect(said.last, isFalse);
    expect(await hold(), [true]);
    // Off and on again.
    await server.stopListening();
    await server.start();
    await pumpEventQueue();
    expect(said.last, isFalse);
    expect(await hold(), [true]);
  });

  test('a wrong pick is not one of many requests', () async {
    final guard = PairingGuard();
    for (var i = 0; i < PairingGuard.mostInARow; i++) {
      guard.failed('a', wrongPick: true);
    }
    expect(guard.pauseOf('b'), isNotNull);
    expect(guard.isHeldUp, isFalse);
    for (var i = 0; i < PairingGuard.mostInARow; i++) {
      guard.failed('c$i');
    }
    expect(guard.pauseOf('b'), isNotNull);
    expect(guard.isHeldUp, isTrue);

    // The number of another browser is a wrong pick, "None of these" is not.
    for (final (pick, isWrongPick) in [
      (
        (PairingPrompt p, int code) => p.choices.firstWhere((c) => c != code),
        true,
      ),
      ((PairingPrompt p, int code) => -1, false),
    ]) {
      server.guard.allow();
      for (var i = 1; i < PairingGuard.mostInARow; i++) {
        server.guard.failed('10.0.0.$i');
      }
      prompts.clear();
      final (client, pairing) = await ask();
      while (prompts.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      prompts.single.choose(pick(prompts.single, pairing.code));
      await expectLater(
        pairing.finish((await client.next())!),
        refused(PairingFailure.mismatch),
      );
      await expectLater(ask(), refused(PairingFailure.busy));
      expect(server.isHeldUp, !isWrongPick);
    }
  });

  test('the time limit for the body of a request', () async {
    await server.stop();
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => DemoChatRepository(uploadTick: Duration.zero),
      deviceName: 'Test phone',
      lan: false,
      patience: const Duration(milliseconds: 400),
    );
    await server.start();

    Future<String> send(String head, [String body = '']) async {
      final socket = await Socket.connect('127.0.0.1', server.boundPort!);
      final answer = StringBuffer();
      socket.write('$head HTTP/1.1\r\nHost: ${home()}\r\n');
      final all = socket
          .listen((data) => answer.write(latin1.decode(data)))
          .asFuture<void>()
          .catchError((Object _) {});
      socket.write(body);
      await all.timeout(soon, onTimeout: () => fail('still open: $head'));
      socket.destroy();
      return '$answer';
    }

    final answers = await Future.wait([
      for (final method in ['GET', 'HEAD', 'POST', 'PUT'])
        for (final body in [
          'Content-Length: 100\r\n\r\n',
          'Content-Length: 100\r\n\r\nhalf',
          'Transfer-Encoding: chunked\r\n\r\n5\r\nhe',
        ])
          send('$method /', body),
    ]);
    expect(answers, everyElement(isEmpty));
    // One that arrives is answered as before.
    expect(
      await send(
        'POST /',
        'Connection: close\r\nContent-Length: 4\r\n\r\nhere',
      ),
      contains('405'),
    );
  });

  test('a paired browser may take its time', () async {
    await server.stop();
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => DemoChatRepository(uploadTick: Duration.zero),
      deviceName: 'Test phone',
      lan: false,
      patience: const Duration(milliseconds: 400),
      extraHandlers: {'size': (p) async => (p['data']! as String).length},
    );
    await server.start();
    // A slow line in front of the server.
    final line = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(line.close);
    line.listen((near) async {
      final far = await Socket.connect('127.0.0.1', server.boundPort!);
      unawaited(near.addStream(far).catchError((Object _) {}));
      try {
        await for (final data in near) {
          for (var at = 0; at < data.length; at += 16 * 1024) {
            far.add(data.skip(at).take(16 * 1024).toList());
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
      } on Object {
        // Over.
      }
      far.destroy();
    });
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final client = _Client(
      await WebSocket.connect('ws://127.0.0.1:${line.port}/ws'),
    );
    final first = await hello(browser);
    client.add(await first.start());
    final peer = RpcPeer(
      SecureLink(
        client,
        await first.finish((await client.next())!),
        incoming: client.incoming,
      ),
    );
    await peer.call('hello');
    final watch = Stopwatch()..start();
    const size = 2 * 1024 * 1024;
    expect(await peer.call('size', {'data': 'x' * size}), size);
    // Several times what an unknown browser gets.
    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 1200)));
    await peer.close();
  });

  test('connections that end at once leave nothing behind', () async {
    final listener = await LimitedListener.bind(
      '127.0.0.1',
      0,
      limit: 1024,
      places: Places(most: 256, mostFrom: 256),
    );
    final web = HttpServer.listenOn(listener);
    final errors = <Object>[];
    web.listen((request) async {
      await request.response.close();
    }, onError: errors.add);

    final port = web.port;
    final ready = ReceivePort();
    final tell = ready.sendPort;
    final all = Isolate.run(() async {
      tell.send(null);
      for (var i = 0; i < 40; i++) {
        final socket = await Socket.connect('127.0.0.1', port);
        // Ends without a goodbye.
        final (level, option) = Platform.isLinux || Platform.isAndroid
            ? (1, 13)
            : (0xffff, 0x80);
        socket
          ..setRawOption(
            RawSocketOption(
              level,
              option,
              Uint8List.sublistView(Int32List.fromList([1, 0])),
            ),
          )
          ..destroy();
      }
    });
    await ready.first;
    // The server gets to them only after they have ended.
    sleep(const Duration(milliseconds: 500));
    await all;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(errors, isEmpty);
    expect(web.connectionsInfo().total, 0);

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port/'));
    expect((await request.close()).statusCode, 200);
    client.close(force: true);
    await web.close(force: true);
  });
}
