import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/remote/remote_chat_host.dart';
import 'package:weft/services/remote/remote_protocol.dart';
import 'package:weft/services/web/phone_watch.dart';
import 'package:weft_remote/weft_remote.dart';

/// A page's line that can go dead: nothing comes or goes, and nobody says so.
class _Line implements RemoteLink {
  _Line(this._link);
  final RemoteLink _link;
  bool isDead = false;
  int sent = 0;

  @override
  Stream<Map<String, Object?>> get incoming =>
      _link.incoming.where((_) => !isDead);

  @override
  void send(Map<String, Object?> frame) {
    sent++;
    if (!isDead) _link.send(frame);
  }

  @override
  Future<void> close() => _link.close();
}

class _Socket implements FrameSocket {
  _Socket({this.incoming = const Stream.empty(), this.out});
  @override
  final Stream<Object?> incoming;
  final StreamController<Object?>? out;
  final List<Object> sent = [];
  bool isClosed = false;

  @override
  void add(Object frame) {
    sent.add(frame);
    if (!(out?.isClosed ?? true)) out!.add(frame);
  }

  @override
  Future<void> close() async {
    isClosed = true;
    unawaited(out?.close());
  }
}

void main() {
  late StreamController<void> wakes;
  late RemoteChatHost phone;
  late _Line line;
  late RemoteChatRepository page;
  late bool isOver;
  late void Function(Map<String, Object?> frame) answer;

  /// A page that has a line to the phone.
  void open() {
    wakes = StreamController<void>.broadcast();
    final (:a, :b) = linkedPair();
    phone = RemoteChatHost(DemoChatRepository(uploadTick: Duration.zero), a);
    line = _Line(b);
    page = RemoteChatRepository(line);
    isOver = false;
    unawaited(page.done.then((_) => isOver = true));
  }

  /// A page that is connected.
  Future<void> connect(WidgetTester tester) async {
    open();
    var isIn = false;
    unawaited(connectAndWatch(page, wakes.stream).then((_) => isIn = true));
    await tester.pump(const Duration(seconds: 1));
    expect(isIn, isTrue);
  }

  Future<void> leave(WidgetTester tester) async {
    phone.dispose();
    unawaited(page.dispose());
    unawaited(wakes.close());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets('a phone that answers stays connected', (tester) async {
    await connect(tester);
    for (var i = 0; i < 5; i++) {
      wakes.add(null);
      await tester.pump(const Duration(minutes: 1));
    }
    expect(isOver, isFalse);
    await leave(tester);
  });

  testWidgets('a line that died while the page slept is given up', (
    tester,
  ) async {
    await connect(tester);
    line.isDead = true;
    // Nothing is asked while nothing happens.
    final before = line.sent;
    await tester.pump(const Duration(hours: 1));
    expect(line.sent, before);
    expect(isOver, isFalse);

    // Several signs of waking at once are one question.
    wakes
      ..add(null)
      ..add(null);
    await tester.pump(const Duration(seconds: 9));
    expect(line.sent, before + 1);
    expect(isOver, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(isOver, isTrue);
    await leave(tester);
  });

  testWidgets('an answer has longer behind something large', (tester) async {
    await connect(tester);
    line.isDead = true;
    page.fetchMedia('mxc://example.org/large').ignore();
    wakes.add(null);
    await tester.pump(const Duration(seconds: 29));
    expect(isOver, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(isOver, isTrue);
    await leave(tester);
  });

  group('a line that dies before the chats are here', () {
    /// Hello is answered, but nothing comes after it.
    Future<List<Object>> connecting(WidgetTester tester) async {
      wakes = StreamController<void>.broadcast();
      final (:a, :b) = linkedPair();
      final heard = StreamController<Map<String, Object?>>();
      addTearDown(heard.close);
      a.incoming.listen(heard.add);
      page = RemoteChatRepository(b);
      final failed = <Object>[];
      unawaited(
        connectAndWatch(
          page,
          wakes.stream,
        ).then((_) {}, onError: (Object e) => failed.add(e)),
      );
      answer = a.send;
      final hello = heard.stream.first;
      await tester.pump(Duration.zero);
      a.send({
        't': 'res',
        'id': (await hello)['id'],
        'r': {'protocol': kRemoteProtocolVersion},
      });
      await tester.pump(Duration.zero);
      return failed;
    }

    testWidgets('is given up after a silence', (tester) async {
      final failed = await connecting(tester);
      await tester.pump(RemoteChatRepository.longestSilence * 0.9);
      expect(failed, isEmpty);
      await tester.pump(RemoteChatRepository.longestSilence * 0.2);
      expect(
        failed.single,
        isA<RemoteException>().having(
          (e) => e.code,
          'code',
          RemoteException.disconnected,
        ),
      );
      unawaited(page.dispose());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('but not while something still comes', (tester) async {
      final failed = await connecting(tester);
      for (var i = 0; i < 20; i++) {
        await tester.pump(RemoteChatRepository.longestSilence * 0.9);
        answer({'t': 'piece'});
      }
      await tester.pump(Duration.zero);
      expect(failed, isEmpty);
      unawaited(page.dispose());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('is given up sooner when the page wakes', (tester) async {
      final failed = await connecting(tester);
      wakes.add(null);
      await tester.pump(const Duration(seconds: 11));
      expect(failed, hasLength(1));
      unawaited(page.dispose());
      await tester.pump(const Duration(minutes: 1));
    });
  });

  testWidgets('a connection that does not open is closed', (tester) async {
    final socket = _Socket();
    Object? problem;
    unawaited(
      openWithin(
        const Duration(seconds: 10),
        socket,
        Completer<void>().future,
      ).then((_) {}, onError: (Object e) => problem = e),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(socket.isClosed, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(problem, isA<TimeoutException>());
    expect(socket.isClosed, isTrue);

    final open = _Socket();
    await openWithin(const Duration(seconds: 10), open, Future.value());
    expect(open.isClosed, isFalse);
  });

  test('a try nobody waits for any more is hung up', () async {
    final tries = <Completer<RemoteChatRepository>>[];
    final container = ProviderContainer(
      overrides: [
        phoneConnectorProvider.overrideWithValue(() {
          tries.add(Completer());
          return tries.last.future;
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(remoteRepositoryProvider, (_, _) {});
    container.invalidate(remoteRepositoryProvider);
    container.read(remoteRepositoryProvider);
    expect(tries, hasLength(2));

    final (:a, :b) = linkedPair();
    RpcPeer(a);
    final first = RemoteChatRepository(b);
    tries.first.complete(first);
    await first.done.timeout(const Duration(seconds: 5));
  });

  test('something large comes in pieces, to a page that knows them', () async {
    for (final knows in [true, false]) {
      final self = await StaticKey.generate();
      final other = await StaticKey.generate();
      final hello = HandshakeInitiator(
        self: self,
        phonePublicKey: other.publicKey,
        name: 'Firefox',
      );
      final reply = await HandshakeResponder(
        self: other,
        name: 'Pixel',
      ).respond(await hello.start(), admit: (_, _, _) async => true);
      // Closed by the sockets.
      // ignore: close_sinks
      final here = StreamController<Object?>();
      // ignore: close_sinks
      final there = StreamController<Object?>();
      final toPage = _Socket(incoming: there.stream, out: here);
      final toPhone = _Socket(incoming: here.stream, out: there);
      final large = 'x' * 200000;
      final host = RemoteChatHost(
        DemoChatRepository(uploadTick: Duration.zero),
        SecureLink(toPage, reply.session),
        extraHandlers: {'large': (_) async => large},
      );
      final peer = RpcPeer(
        SecureLink(
          toPhone,
          await hello.finish(reply.reply),
          mostInPieces: SecureLink.mostForPage,
        ),
      );
      await peer.call(RemoteMethods.hello, {if (knows) 'pieces': true});
      expect(await peer.call('large'), large);
      final longest = toPage.sent
          .whereType<List<int>>()
          .map((frame) => frame.length)
          .reduce(max);
      expect(longest, knows ? SecureLink.pieceSize : greaterThan(200000));
      host.dispose();
      await peer.close();
    }
  });
}
