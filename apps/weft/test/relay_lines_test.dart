import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/remote/remote_protocol.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/relay_connection.dart';
import 'package:weft/services/web/relay_lines.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_store/weft_store.dart';

import 'support/line_to_phone.dart';
import 'support/stand_in_relay.dart';

/// A new relay address, against a stand-in relay on this machine: who hears of
/// it, and that the phone always comes back with an address that works.
void main() {
  late Directory bundle;
  late WeftDatabase db;
  late PairingRegistry registry;
  late SennitWebServer server;
  late StaticKey phoneKey;
  late StandInRelay relay;
  late _Keychain keychain;
  late DateTime now;
  late RelayLines lines;
  final pages = <_Page>[];
  void Function() onChange = () {};

  RelayLines makeLines({Uri? at}) => RelayLines(
    relay: at ?? relay.url,
    server: server,
    secrets: keychain,
    onChange: () => onChange(),
    now: () => now,
    patience: const Duration(seconds: 2),
    goodbye: const Duration(seconds: 5),
    gap: const Duration(milliseconds: 100),
  );

  setUp(() async {
    bundle = Directory.systemTemp.createTempSync('sennit-lines-bundle');
    db = WeftDatabase.openAt(':memory:');
    registry = PairingRegistry(SettingsStore(db));
    phoneKey = await StaticKey.generate();
    final demo = DemoChatRepository(uploadTick: Duration.zero);
    server = SennitWebServer(
      bundle: bundle,
      key: phoneKey,
      registry: registry,
      repository: () => demo,
      deviceName: 'Test phone',
      lan: false,
    );
    relay = await StandInRelay.start();
    keychain = _Keychain();
    now = DateTime(2027);
    onChange = () {};
    lines = makeLines();
  });

  tearDown(() async {
    for (final page in pages) {
      await page.leave();
    }
    pages.clear();
    await lines.stop();
    await server.stop();
    await relay.stop();
    db.dispose();
    bundle.deleteSync(recursive: true);
  });

  Future<void> until(bool Function() isSo, String what) async {
    final waited = Stopwatch()..start();
    while (!isSo()) {
      if (waited.elapsed > const Duration(seconds: 5)) fail('no $what');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Long enough for whatever would have been told.
  Future<void> wait() =>
      Future<void>.delayed(const Duration(milliseconds: 400));

  Future<void> connect() async {
    await lines.start();
    await until(() => lines.status == RelayStatus.connected, 'connection');
  }

  /// The app ends, and starts again.
  Future<void> restart() async {
    await lines.stop();
    lines = makeLines();
    await connect();
  }

  Future<_Page> open(
    String path, {
    StaticKey? browser,
    bool isOld = false,
    Object? answer = true,
  }) async {
    final page = await _Page.open(
      relay.url,
      path,
      browser: browser ?? await StaticKey.generate(),
      phone: phoneKey,
      registry: registry,
      isOld: isOld,
      answer: answer,
    );
    pages.add(page);
    return page;
  }

  String here() => lines.address!.path;

  test('with 7 days, the pages at the old address hear of the new', () async {
    await connect();
    final before = here();
    final page = await open(before);

    expect(await lines.newAddress(atOnce: false), isTrue);
    expect(here(), isNot(before));
    await until(() => page.told.isNotEmpty, 'word to the page');
    expect(page.told.toSet(), {here()});
    expect(relay.paths, {before, here()});
    expect(lines.move.oldUntil, now.add(const Duration(days: 7)));
    expect(lines.move.needCode, isEmpty);

    // The pairing works there, and nobody there is told.
    final moved = await open(here(), browser: page.browser);
    await wait();
    expect(moved.told, isEmpty);
    expect(registry.browsers, hasLength(1));
  });

  test('a closed browser that comes back in time is told', () async {
    await connect();
    final before = here();
    await lines.newAddress(atOnce: false);
    now = now.add(const Duration(days: 6));
    final page = await open(before);
    await until(() => page.told.isNotEmpty, 'word to the page');
    expect(page.told.toSet(), {here()});
  });

  test('at once, nobody is told and the old address is gone', () async {
    await connect();
    final before = here();
    final page = await open(before);
    expect(await lines.newAddress(atOnce: true), isTrue);
    await until(() => page.isOver, 'end of the old line');
    await until(() => relay.paths.length == 1, 'end of the old address');
    expect(page.told, isEmpty);
    expect(relay.paths, {here()});
    expect(lines.move.oldUntil, isNull);
    expect(keychain.values.keys, [SecretStore.sennitWebRelaySecret]);
  });

  test('a browser on the home network is not told', () async {
    await connect();
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final line = LineToPhone(server, address: '192.0.2.1');
    final page = await line.getIn(browser, phoneKey);
    await lines.newAddress(atOnce: false);
    await wait();
    // It would have answered that it does not know the question.
    expect(lines.move.needCode, isEmpty);
    expect(line.isOver, isFalse);
    await page!.dispose();
  });

  test('a removed browser never hears of it', () async {
    await connect();
    final before = here();
    final removed = await open(before);
    registry.revoke(removed.browser.publicId);
    server.disconnect(removed.browser.publicId);
    await lines.newAddress(atOnce: false);
    await expectLater(
      open(before, browser: removed.browser),
      throwsA(isA<HandshakeException>()),
    );
    expect(removed.told, isEmpty);
  });

  test('nor does one that is removed while it is about to be told', () async {
    await connect();
    final before = here();
    final page = await open(before);
    // The new line is not up yet, so nobody was told.
    final moving = lines.newAddress(atOnce: false);
    registry.revoke(page.browser.publicId);
    // Still connected, but no longer paired.
    await moving;
    await wait();
    expect(page.told, isEmpty);
    server.disconnect(page.browser.publicId);
    await wait();
    expect(page.told, isEmpty);
  });

  test('nor one removed in the moment it is told', () async {
    await connect();
    final page = await open(here());
    var isRemoved = false;
    onChange = () {
      // The first change after the word was given and before it is sent.
      if (isRemoved || lines.move.oldUntil == null) return;
      isRemoved = true;
      registry.revoke(page.browser.publicId);
      server.disconnect(page.browser.publicId);
    };
    await lines.newAddress(atOnce: false);
    expect(isRemoved, isTrue);
    await wait();
    expect(page.told, isEmpty);
  });

  test('a page from before does not break, and the app says so', () async {
    await connect();
    final before = here();
    final page = await open(before, isOld: true);
    await lines.newAddress(atOnce: false);
    await until(() => lines.move.needCode.isNotEmpty, 'hint');
    expect(lines.move.needCode, {page.browser.publicId});
    await wait();
    expect(page.isOver, isFalse);
    // Paired there with a new QR code, or loaded again.
    await open(here(), browser: page.browser);
    await until(() => lines.move.needCode.isEmpty, 'end of the hint');
  });

  test('a page that cannot move is named too', () async {
    await connect();
    final page = await open(here(), answer: false);
    await lines.newAddress(atOnce: false);
    await until(() => lines.move.needCode.isNotEmpty, 'hint');
    expect(lines.move.needCode, {page.browser.publicId});
  });

  test('all tabs are told, and a page that did not go is told again', () async {
    await connect();
    final before = here();
    final browser = await StaticKey.generate();
    final tabs = [
      for (var i = 0; i < 4; i++) await open(before, browser: browser),
    ];
    await lines.newAddress(atOnce: false);
    await until(
      () => tabs.every((tab) => tab.told.length > 1),
      'second word to every tab',
    );
  });

  test('the relay does not answer at the new address', () async {
    await connect();
    final before = here();
    final page = await open(before);
    for (final silent in [false, true]) {
      relay
        ..takesNoNew = !silent
        ..ignoresNew = silent;
      expect(await lines.newAddress(atOnce: silent), isFalse);
      expect(lines.move.hasFailed, isTrue);
      expect(lines.move.isBusy, isFalse);
      expect(lines.move.oldUntil, isNull);
      expect(here(), before);
    }
    expect(page.isOver, isFalse);
    expect(page.told, isEmpty);
    relay
      ..takesNoNew = false
      ..ignoresNew = false;
    await restart();
    expect(here(), before);
    expect(await lines.newAddress(atOnce: false), isTrue);
    expect(lines.move.hasFailed, isFalse);
  });

  test('no network', () async {
    await connect();
    final before = here();
    await relay.stop();
    expect(await lines.newAddress(atOnce: true), isFalse);
    expect(here(), before);
    expect(
      RelayConnection.phoneId(
        keychain.values[SecretStore.sennitWebRelaySecret]!,
      ),
      before.replaceAll('/', ''),
    );
  });

  test('the button pressed twice is one new address', () async {
    await connect();
    final before = here();
    final both = await Future.wait([
      lines.newAddress(atOnce: false),
      lines.newAddress(atOnce: true),
    ]);
    expect(both, [true, false]);
    expect(relay.paths, {before, here()});
    expect(relay.dialled, 2);
  });

  test('a second new address during the first', () async {
    await connect();
    final first = here();
    final atFirst = await open(first);
    await lines.newAddress(atOnce: false);
    final second = here();
    final atSecond = await open(second, browser: atFirst.browser);
    now = now.add(const Duration(days: 1));
    await lines.newAddress(atOnce: false);
    final third = here();

    // The pages at the first still hear of the third before it ends.
    await until(
      () => atFirst.told.contains(third) && atSecond.told.contains(third),
      'word to both',
    );
    expect(relay.paths, {first, second, third});
    expect(lines.move.oldUntil, now.add(const Duration(days: 7)));
    now = now.add(const Duration(seconds: 6));
    await until(() => relay.paths.length == 2, 'end of the first');
    expect(relay.paths, {second, third});

    // And the second still works after a restart.
    await restart();
    await until(() => relay.paths.length == 2, 'both lines');
    expect(relay.paths, {second, third});
  });

  test('a second one at once ends all the others', () async {
    await connect();
    final page = await open(here());
    await lines.newAddress(atOnce: false);
    await until(() => page.told.length > 1, 'word to the page');
    await lines.newAddress(atOnce: true);
    await until(() => page.isOver, 'end of the old line');
    expect(lines.move.oldUntil, isNull);
    now = now.add(const Duration(days: 1));
    await restart();
    await wait();
    expect(relay.paths, {here()});
  });

  test('a restart in the middle keeps both addresses, until the end', () async {
    await connect();
    final before = here();
    await lines.newAddress(atOnce: false);
    final after = here();
    final until7 = lines.move.oldUntil;

    now = now.add(const Duration(days: 3));
    await restart();
    expect(here(), after);
    expect(lines.move.oldUntil, until7);
    final page = await open(before);
    await until(() => page.told.isNotEmpty, 'word after the restart');

    now = now.add(const Duration(days: 4));
    await until(() => relay.paths.length == 1, 'end of the old address');
    expect(relay.paths, {after});
    await until(() => page.isOver, 'end of the old line');
    expect(lines.move.oldUntil, isNull);
    await until(
      () => !keychain.values.containsKey(SecretStore.sennitWebRelayOldSecret),
      'forgotten secret',
    );
  });

  test('the time is over while the app is closed', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    final after = here();
    await lines.stop();
    now = now.add(const Duration(days: 8));
    lines = makeLines();
    await connect();
    await wait();
    expect(relay.paths, {after});
    expect(keychain.values.keys, [SecretStore.sennitWebRelaySecret]);
  });

  test('a clock set back does not make it longer than 7 days', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    now = now.subtract(const Duration(days: 300));
    await restart();
    expect(lines.move.oldUntil, now.add(const Duration(days: 7)));
  });

  test('nor while the app runs', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    now = now.subtract(const Duration(days: 300));
    await wait();
    expect(
      lines.move.oldUntil!.difference(now),
      lessThanOrEqualTo(const Duration(days: 7)),
    );
    now = now.add(const Duration(days: 7));
    await until(() => relay.paths.length == 1, 'end of the old address');
  });

  test('what is left stays as short when the clock is set back', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    now = now.add(const Duration(days: 6));
    await wait();
    // Two times, once with the app closed.
    now = now.subtract(const Duration(days: 5));
    await wait();
    expect(lines.move.oldUntil, now.add(const Duration(days: 1)));
    await lines.stop();
    now = now.subtract(const Duration(days: 5));
    lines = makeLines();
    await connect();
    expect(lines.move.oldUntil, now.add(const Duration(days: 1)));
    now = now.add(const Duration(days: 1));
    await until(() => relay.paths.length == 1, 'end of the old address');
  });

  test('a clock that was far ahead, and the app started every day', () async {
    await connect();
    final real = now;
    now = real.add(const Duration(days: 1000));
    await lines.newAddress(atOnce: false);
    for (var day = 0; day < 10; day++) {
      now = real.add(Duration(days: day));
      await restart();
      await wait();
      expect(lines.move.oldUntil, day < 7 ? isNotNull : isNull);
      expect(relay.paths, hasLength(day < 7 ? 2 : 1), reason: 'day $day');
    }
  });

  test('a keychain that hangs does not hold up the end', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    keychain.endsAfter = 0;
    now = now.add(const Duration(days: 6));
    await wait();
    now = now.add(const Duration(days: 1));
    await until(() => relay.paths.length == 1, 'end of the old address');
    expect(lines.move.oldUntil, isNull);
  });

  test('the hint goes with the old address', () async {
    await connect();
    await open(here(), isOld: true);
    await lines.newAddress(atOnce: false);
    await until(() => lines.move.needCode.isNotEmpty, 'hint');
    await lines.endOldAddress();
    expect(lines.move.needCode, isEmpty);

    // By its time as well.
    await open(here(), isOld: true);
    await lines.newAddress(atOnce: false);
    await until(() => lines.move.needCode.isNotEmpty, 'hint');
    now = now.add(const Duration(days: 7));
    await until(() => lines.move.needCode.isEmpty, 'end of the hint');
  });

  test('switched off and on while the new address is being kept', () async {
    await connect();
    final before = here();
    keychain.slow = const Duration(milliseconds: 200);
    final moving = lines.newAddress(atOnce: false);
    await until(
      () => keychain.values.containsKey(SecretStore.sennitWebRelayOldSecret),
      'first write',
    );
    await lines.stop();
    lines = makeLines();
    await lines.start();
    await moving;
    keychain.slow = null;
    await until(() => relay.paths.length == 2, 'both lines');
    expect(relay.paths, {before, here()});
    await restart();
    await until(() => relay.paths.length == 2, 'both lines');
    expect(relay.paths, {before, here()});
  });

  test('a page that has not proved its key is not told', () async {
    await connect();
    // Everything but the first frame under the new keys: what somebody can
    // send who only has a paired browser's name.
    final browser = await StaticKey.generate();
    registry.pair(browser.publicId, 'Chrome · macOS');
    final socket = _Socket(
      await WebSocket.connect(
        '${relay.url.replace(scheme: 'ws', path: here())}ws',
      ),
    );
    final frames = <Object?>[];
    final listening = socket.incoming.listen(frames.add);
    final hello = HandshakeInitiator(
      self: browser,
      phonePublicKey: phoneKey.publicKey,
      name: 'Chrome · macOS',
    );
    socket.add(await hello.start());
    await until(() => frames.length == 1, 'answer of the phone');
    expect(server.sessions.single.isIn, isFalse);
    await lines.newAddress(atOnce: false);
    await wait();
    expect(frames, hasLength(1));
    await listening.cancel();
    await socket.close();
  });

  test('removed during the 7 days: refused at both addresses', () async {
    await connect();
    final before = here();
    final page = await open(before);
    await lines.newAddress(atOnce: false);
    await until(() => page.told.isNotEmpty, 'word to the page');
    registry.revoke(page.browser.publicId);
    server.disconnect(page.browser.publicId);
    for (final at in [before, here()]) {
      await expectLater(
        open(at, browser: page.browser),
        throwsA(isA<HandshakeException>()),
      );
    }
  });

  test('a relay that drops the new line at once: the phone is back', () async {
    await connect();
    relay.dropsNew = true;
    await lines.newAddress(atOnce: true);
    relay.dropsNew = false;
    await until(() => relay.paths.contains(here()), 'an address that works');
  });

  test('ended by hand', () async {
    await connect();
    final page = await open(here());
    await lines.newAddress(atOnce: false);
    await lines.endOldAddress();
    expect(lines.move.oldUntil, isNull);
    await until(() => page.isOver, 'end of the old line');
    await until(() => relay.paths.length == 1, 'end of the old address');
    await restart();
    await wait();
    expect(relay.paths, {here()});
  });

  test('the app ends at any point of keeping it: one address works', () async {
    await connect();
    final before = here();
    final kept = {...keychain.values};
    // After how many changes to the keychain the app ends.
    for (final atOnce in [false, true]) {
      for (var changes = 0; changes <= 2; changes++) {
        keychain
          ..values.clear()
          ..values.addAll(kept);
        await restart();
        keychain.endsAfter = changes;
        final done = lines.newAddress(atOnce: atOnce);
        await done.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {
            return false;
          },
        );
        await lines.stop();
        keychain = keychain.afterRestart();
        lines = makeLines();
        await connect();
        await until(() => relay.paths.contains(here()), 'address');
        if (changes < 2) expect(here(), before);
        if (changes == 2 && !atOnce) {
          await until(() => relay.paths.contains(before), 'old address');
        }
      }
    }
  });

  test('a keychain that takes nothing leaves everything as it was', () async {
    await connect();
    final before = here();
    final kept = {...keychain.values};
    for (final atOnce in [false, true]) {
      for (final fails in [
        SecretStore.sennitWebRelaySecret,
        SecretStore.sennitWebRelayOldSecret,
      ]) {
        keychain.fails = fails;
        expect(await lines.newAddress(atOnce: atOnce), isFalse);
        keychain.fails = null;
        expect(here(), before);
        expect(keychain.values, kept);
      }
    }
  });

  test('an old address that cannot be forgotten is tried again', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    keychain.fails = SecretStore.sennitWebRelayOldSecret;
    await lines.endOldAddress();
    expect(keychain.values, contains(SecretStore.sennitWebRelayOldSecret));
    keychain.fails = null;
    await until(
      () => !keychain.values.containsKey(SecretStore.sennitWebRelayOldSecret),
      'forgotten secret',
    );
  });

  test('switched off in the middle', () async {
    await connect();
    final before = here();
    relay.ignoresNew = true;
    final moving = lines.newAddress(atOnce: false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await lines.stop();
    expect(await moving, isFalse);
    relay.ignoresNew = false;
    lines = makeLines();
    await connect();
    expect(here(), before);
  });

  test('another relay does not get the old address', () async {
    await connect();
    await lines.newAddress(atOnce: false);
    final paths = {...relay.paths};
    await lines.stop();
    final other = await StandInRelay.start();
    addTearDown(other.stop);
    lines = makeLines(at: other.url);
    await connect();
    await wait();
    expect(other.paths, {here()});
    expect(lines.move.oldUntil, isNull);
    // Back at the first relay, it still works.
    await lines.stop();
    lines = makeLines();
    await connect();
    await until(() => relay.paths.length == 2, 'both lines');
    expect(relay.paths, paths);
  });

  test('while the new line is down, nobody is sent there', () async {
    await connect();
    final before = here();
    await lines.newAddress(atOnce: false);
    await lines.stop();
    // Only the old one gets through.
    lines = makeLines();
    final after = RelayConnection.phoneId(
      keychain.values[SecretStore.sennitWebRelaySecret]!,
    );
    relay.refuses = after;
    await lines.start();
    await until(() => relay.paths.contains(before), 'old line');
    final page = await open(before);
    await wait();
    expect(page.told, isEmpty);
    relay.refuses = null;
    await until(() => page.told.isNotEmpty, 'word once the new line is up');
  });
}

/// A page in a browser, at one of the phone's addresses on the relay.
class _Page {
  _Page._(this.browser, this._repository, this.told);

  final StaticKey browser;
  final RemoteChatRepository _repository;

  /// The addresses the phone named.
  final List<String> told;

  bool get isOver => _repository.isOver;

  Future<void> leave() => _repository.dispose();

  static Future<_Page> open(
    Uri relay,
    String path, {
    required StaticKey browser,
    required StaticKey phone,
    required PairingRegistry registry,
    required bool isOld,
    required Object? answer,
  }) async {
    final socket = _Socket(
      await WebSocket.connect('${relay.replace(scheme: 'ws', path: path)}ws'),
    );
    final isKnown = _known.contains(browser.publicId);
    final hello = HandshakeInitiator(
      self: browser,
      phonePublicKey: phone.publicKey,
      name: 'Chrome · macOS',
      pairingToken: isKnown ? null : registry.issueToken(),
    );
    _known.add(browser.publicId);
    socket.add(await hello.start());
    final frames = StreamIterator(socket.incoming);
    await frames.moveNext();
    final session = await hello.finish(frames.current! as String);
    final rest = StreamController<Object?>();
    unawaited(() async {
      while (await frames.moveNext()) {
        rest.add(frames.current);
      }
      await rest.close();
    }());
    final told = <String>[];
    final repository = RemoteChatRepository(
      SecureLink(
        socket,
        session,
        incoming: rest.stream,
        mostInPieces: SecureLink.mostForPage,
      ),
      handlers: {
        if (!isOld)
          RemoteMethods.addressMove: (p) async {
            told.add(p['path']! as String);
            return answer;
          },
      },
    );
    await repository.connect();
    return _Page._(browser, repository, told);
  }

  static final Set<String> _known = {};
}

class _Socket implements FrameSocket {
  _Socket(this._socket);
  final WebSocket _socket;

  @override
  Stream<Object?> get incoming => _socket;

  @override
  void add(Object frame) => _socket.add(frame);

  @override
  Future<void> close() async => unawaited(_socket.close());
}

class _Keychain extends SecretStore {
  final Map<String, String> values = {};

  /// The entry that cannot be changed.
  String? fails;

  /// Takes so many more changes; the app is gone after that.
  int? endsAfter;
  bool _isEnded = false;

  /// How long a change takes to come back.
  Duration? slow;

  /// The same entries for the app when it is started again: nothing waits for
  /// what the one before was doing.
  _Keychain afterRestart() => _Keychain()..values.addAll(values);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (key == fails) throw StateError('locked');
    if (endsAfter case final left?) {
      if (_isEnded || left == 0) {
        _isEnded = true;
        return Completer<void>().future;
      }
      endsAfter = left - 1;
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (slow case final time?) await Future<void>.delayed(time);
  }

  @override
  Future<void> writeSaved(String key, String value) => write(key, value);
}
