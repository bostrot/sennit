import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/web/page_addresses.dart';
import 'package:weft/services/web/phone_connection_errors.dart';
import 'package:weft/services/web/phone_link.dart';
import 'package:weft_remote/weft_remote.dart';

/// Which pairing a page uses and keeps when a link from a phone is opened. The
/// phone is a stand-in that answers with the real handshake.
void main() {
  final relayed = '/${'a' * 22}/';
  final next = '/${'b' * 22}/';

  for (final (where, here) in [
    ('over a relay', relayed),
    ('on the home network', '/'),
  ]) {
    for (final isOlder in [false, true]) {
      group('$where, ${isOlder ? 'an older app' : 'this app'}', () {
        late _Storage storage;
        late PageAddresses addresses;
        late _Phone phone;
        late _Tab tab;

        setUp(() async {
          storage = _Storage();
          addresses = PageAddresses(storage);
          phone = await _Phone.start(isOlder: isOlder);
          tab = await _Tab.open(storage, {here: phone});
        });

        /// Pairs this browser as the start of a test.
        Future<Map<String, String>> pair() async {
          tab.links.open(phone.publicId, phone.newToken());
          await tab.connect(here);
          return {...storage.values};
        }

        test(
          'the first pairing is kept once the phone proved its key',
          () async {
            phone.onHello = () => expect(addresses.phoneAt(here), isNull);
            tab.links.open(phone.publicId, phone.newToken());
            expect(addresses.phoneAt(here), isNull);
            expect(await tab.connect(here), here);
            expect(addresses.phoneAt(here), phone.publicId);
            // And without the link from then on.
            phone.onHello = () {};
            expect(await (await tab.reload()).connect(here), here);
          },
        );

        test('another key than the phone has changes nothing', () async {
          final before = await pair();
          tab.links.open((await StaticKey.generate()).publicId, 'token');
          expect(storage.values, before);
          expect(await tab.connect(here), here);
          expect(storage.values, before);
          // Nor is it tried again.
          expect(tab.links.isOpen, isFalse);
          phone.hellos = 0;
          await tab.connect(here);
          expect(phone.hellos, 1);
        });

        test('nor is it kept without a pairing', () async {
          tab.links.open((await StaticKey.generate()).publicId, 'token');
          await expectLater(
            tab.connect(here),
            throwsA(isA<PhoneConnectionException>()),
          );
          expect(addresses.phoneAt(here), isNull);
          // The right one still works after it.
          tab.links.open(phone.publicId, phone.newToken());
          expect(await tab.connect(here), here);
          expect(addresses.phoneAt(here), phone.publicId);
        });

        test('the right key again, with and without a good token', () async {
          final before = await pair();
          for (final token in [phone.newToken(), 'used up', null]) {
            tab.links.open(phone.publicId, token);
            expect(await tab.connect(here), here);
            expect(storage.values, before);
            expect(tab.links.isOpen, isFalse);
          }
        });

        test('the phone was set up anew', () async {
          await pair();
          final old = phone.publicId;
          await phone.setUpAnew();
          await expectLater(
            tab.connect(here),
            throwsA(isA<PhoneConnectionException>()),
          );
          phone.onHello = () => expect(addresses.phoneAt(here), old);
          tab.links.open(phone.publicId, phone.newToken());
          expect(await tab.connect(here), here);
          expect(addresses.phoneAt(here), phone.publicId);
        });

        test('a link that ran out after the phone was set up anew', () async {
          final before = await pair();
          await phone.setUpAnew();
          tab.links.open(phone.publicId, 'too old');
          await expectLater(
            tab.connect(here),
            throwsA(isA<PhoneConnectionException>()),
          );
          expect(storage.values, before);
        });

        test('the phone is away: the link is tried again', () async {
          final before = await pair();
          await phone.setUpAnew();
          phone.isAway = true;
          tab.links.open(phone.publicId, phone.newToken());
          for (var i = 0; i < 2; i++) {
            await expectLater(tab.connect(here), throwsUnreachable);
            expect(storage.values, before);
          }
          phone.isAway = false;
          expect(await tab.connect(here), here);
          expect(addresses.phoneAt(here), phone.publicId);
        });

        test('the same for the first pairing', () async {
          phone.isAway = true;
          tab.links.open(phone.publicId, phone.newToken());
          await expectLater(tab.connect(here), throwsUnreachable);
          expect(addresses.phoneAt(here), isNull);
          phone.isAway = false;
          expect(await tab.connect(here), here);
          expect(addresses.phoneAt(here), phone.publicId);
        });

        test('away, with another key: the pairing works after it', () async {
          final before = await pair();
          phone.isAway = true;
          tab.links.open((await StaticKey.generate()).publicId, 'token');
          await expectLater(tab.connect(here), throwsUnreachable);
          phone.isAway = false;
          expect(await tab.connect(here), here);
          expect(storage.values, before);
        });

        test('loaded again before the phone answered', () async {
          final before = await pair();
          phone.isAway = true;
          for (final key in [
            phone.publicId,
            (await StaticKey.generate()).publicId,
          ]) {
            tab.links.open(key, 'token');
            await expectLater(tab.connect(here), throwsUnreachable);
            tab = await tab.reload();
            expect(storage.values, before);
          }
          phone.isAway = false;
          expect(await tab.connect(here), here);
          expect(storage.values, before);
        });

        test('the line ends right after the key was proved', () async {
          phone.dropsOnce = true;
          tab.links.open(phone.publicId, phone.newToken());
          await expectLater(tab.connect(here), throwsUnreachable);
          expect(addresses.phoneAt(here), phone.publicId);
          expect(tab.links.isOpen, isFalse);
        });

        test('the key written in another way is kept as usual', () async {
          final before = await pair();
          for (final text in ['${phone.publicId}=', '${phone.publicId}%3D']) {
            tab.links.open(text, phone.newToken());
            expect(tab.links.isOpen, isTrue);
            expect(await tab.connect(here), here);
            expect(storage.values, before);
          }
        });

        test('a link without a key is not tried', () async {
          final before = await pair();
          final key = phone.publicId;
          for (final text in ['', 'ä', '$key#x', '$key,x', 'A' * 42]) {
            tab.links.open(text, 'token');
            expect(tab.links.isOpen, isFalse);
          }
          phone.hellos = 0;
          expect(await tab.connect(here), here);
          expect(phone.hellos, 1);
          expect(storage.values, before);
        });

        test('paired by number while a link waits', () async {
          phone.isAway = true;
          tab.links.open((await StaticKey.generate()).publicId, 'token');
          await expectLater(tab.connect(here), throwsUnreachable);
          phone.isAway = false;
          tab.links.close();
          addresses.pair(here, phone.publicId);
          phone.hellos = 0;
          expect(await tab.connect(here, token: phone.newToken()), here);
          expect(phone.hellos, 1);
        });
      });
    }
  }

  group('with a new address', () {
    late _Storage storage;
    late PageAddresses addresses;
    late _Phone phone;
    late _Tab tab;

    setUp(() async {
      storage = _Storage();
      addresses = PageAddresses(storage);
      phone = await _Phone.start(isOlder: false);
      tab = await _Tab.open(storage, {relayed: phone, next: phone});
      tab.links.open(phone.publicId, phone.newToken());
      await tab.connect(relayed);
      expect(
        addresses.move(
          from: relayed,
          to: next,
          phone: phone.publicId,
          seed: addresses.browserAt(relayed)!,
        ),
        isTrue,
      );
    });

    test('unpaired there too after a link with the key as usual', () async {
      tab.links.open('${phone.publicId}=', phone.newToken());
      await tab.connect(relayed);
      addresses.forget(relayed, phone: phone.publicId);
      expect(storage.values, isEmpty);
    });

    test('a page opened at the old one goes there', () async {
      expect(await (await tab.reload()).connect(relayed), next);
    });

    test('also with another key in the link', () async {
      final before = {...storage.values};
      tab.links.open((await StaticKey.generate()).publicId, 'token');
      expect(await tab.connect(relayed), next);
      expect(storage.values, before);
    });

    test('a good link to the old one counts more', () async {
      tab.links.open(phone.publicId, phone.newToken());
      expect(await tab.connect(relayed), relayed);
    });

    test('the old one is used while the new one does not answer', () async {
      tab.phones.remove(next);
      expect(await tab.connect(relayed), relayed);
    });

    test('a key the phone does not know there is dropped', () async {
      addresses.keepBrowser(
        next,
        await (await StaticKey.generate()).exportSeed(),
      );
      expect(await tab.connect(relayed), relayed);
      expect(addresses.phoneAt(next), isNull);
    });
  });

  group('what is asked', () {
    const refused = PhoneConnectionException(PhoneConnectionProblem.notPaired);
    const away = PhoneConnectionException(PhoneConnectionProblem.unreachable);
    late PageAddresses addresses;
    late String kept;
    late String other;

    /// Every try, and how each of them ends.
    late List<(String path, String phone, String? token)> asked;
    late Future<bool> Function(String phone, void Function() onProved) answer;
    late PhoneLinks<bool> links;

    setUp(() async {
      kept = (await StaticKey.generate()).publicId;
      other = (await StaticKey.generate()).publicId;
      addresses = PageAddresses(_Storage())..pair(relayed, kept);
      asked = [];
      links = PhoneLinks<bool>(
        addresses,
        connectAt: (path, {required phone, token, required onProved}) {
          asked.add((path, phone, token));
          return answer(phone, onProved);
        },
      );
    });

    test('each key with its own token', () async {
      for (final problem in PhoneConnectionProblem.values) {
        answer = (_, _) async => throw PhoneConnectionException(problem);
        for (final matched in ['matched', null]) {
          asked.clear();
          links.open(other, 'from the link');
          await expectLater(
            links.connect(relayed, token: matched),
            throwsA(isA<PhoneConnectionException>()),
          );
          expect(asked, [
            (relayed, other, 'from the link'),
            (relayed, kept, matched),
          ]);
        }
      }
    });

    test('nothing more once the key was proved', () async {
      addresses
        ..pair(next, kept)
        ..keepBrowser(next, 'seed');
      answer = (_, onProved) async {
        onProved();
        throw away;
      };
      links.open(other, 'token');
      await expectLater(links.connect(relayed), throwsUnreachable);
      expect(asked, [(relayed, other, 'token')]);
      expect(addresses.phoneAt(relayed), other);
    });

    // The same link again is another one as well.
    for (final isSame in [false, true]) {
      for (final (how, end) in <(String, bool Function(void Function()))>[
        ('refused', (_) => throw refused),
        (
          'proved',
          (onProved) {
            onProved();
            return true;
          },
        ),
      ]) {
        test('a link that is $how late leaves '
            '${isSame ? 'the same one' : 'a newer one'} open', () async {
          final gate = Completer<void>();
          answer = (_, onProved) async {
            await gate.future;
            return end(onProved);
          };
          links.open(other, 'token');
          final late = links
              .connect(relayed)
              .then((_) {}, onError: (Object _) {});
          final newer = isSame ? other : (await StaticKey.generate()).publicId;
          links.open(newer, 'token');
          gate.complete();
          await late;
          expect(links.isOpen, isTrue);

          asked.clear();
          answer = (_, onProved) async {
            onProved();
            return true;
          };
          await links.connect(relayed);
          expect(asked, [(relayed, newer, 'token')]);
          expect(links.isOpen, isFalse);
        });
      }
    }

    test('a kept pairing that works leaves a newer link open', () async {
      final gate = Completer<void>();
      answer = (_, _) => gate.future.then((_) => true);
      final first = links.connect(relayed);
      links.open(other, 'token');
      gate.complete();
      await first;
      expect(links.isOpen, isTrue);
    });
  });
}

final Matcher throwsUnreachable = throwsA(
  isA<PhoneConnectionException>().having(
    (e) => e.problem,
    'problem',
    PhoneConnectionProblem.unreachable,
  ),
);

/// A page, which knows no more than the storage after it was loaded again.
class _Tab {
  _Tab._(this._storage, this.phones);

  static Future<_Tab> open(
    _Storage storage,
    Map<String, _Phone> phones,
  ) async => _Tab._(storage, phones);

  final _Storage _storage;

  /// Who answers at which address.
  final Map<String, _Phone> phones;

  late final _addresses = PageAddresses(_storage);
  late final links = PhoneLinks<bool>(
    _addresses,
    connectAt: (path, {required phone, token, required onProved}) async {
      final there = phones[path];
      if (there == null) {
        throw const PhoneConnectionException(
          PhoneConnectionProblem.unreachable,
        );
      }
      final StaticKey self;
      if (_addresses.browserAt(path) case final seed?) {
        self = await StaticKey.fromSeed(base64.decode(seed));
      } else {
        self = await StaticKey.generate();
        _addresses.keepBrowser(path, await self.exportSeed());
      }
      return there.answer(self, phone, token, onProved);
    },
  );

  Future<String> connect(String here, {String? token}) async =>
      (await links.connect(here, token: token)).path;

  Future<_Tab> reload() => open(_storage, phones);
}

class _Phone {
  _Phone._(this._key, this.isOlder);

  static Future<_Phone> start({required bool isOlder}) async =>
      _Phone._(await StaticKey.generate(), isOlder);

  StaticKey _key;

  /// Hangs up on a browser with another key, without a word.
  final bool isOlder;
  final Set<String> _paired = {};
  String? _token;
  int _tokens = 0;

  bool isAway = false;
  bool dropsOnce = false;
  int hellos = 0;
  void Function() onHello = () {};

  String get publicId => _key.publicId;

  String newToken() => _token = 'token ${_tokens++}';

  Future<void> setUpAnew() async {
    _key = await StaticKey.generate();
    _paired.clear();
  }

  Future<bool> answer(
    StaticKey browser,
    String phone,
    String? token,
    void Function() onProved,
  ) async {
    const unreachable = PhoneConnectionException(
      PhoneConnectionProblem.unreachable,
    );
    if (isAway) throw unreachable;
    hellos++;
    onHello();
    final hello = HandshakeInitiator(
      self: browser,
      phonePublicKey: base64Url.decode(base64Url.normalize(phone)),
      name: 'Chrome · macOS',
      pairingToken: token,
    );
    final String reply;
    try {
      final answer = await HandshakeResponder(self: _key, name: 'Phone')
          .respond(
            await hello.start(),
            admit: (key, _, token) async =>
                _paired.contains(key) || (token != null && token == _token),
          );
      reply = answer.reply;
    } on HandshakeException catch (e) {
      throw PhoneConnectionException(
        isOlder && e.failure != HandshakeFailure.notPaired
            ? PhoneConnectionProblem.crowded
            : PhoneConnectionProblem.notPaired,
      );
    }
    await hello.finish(reply);
    onProved();
    if (dropsOnce) {
      dropsOnce = false;
      throw unreachable;
    }
    _paired.add(browser.publicId);
    if (token == _token) _token = null;
    return true;
  }
}

class _Storage implements PageStorage {
  final Map<String, String> values = {};

  @override
  Iterable<String> get keys => values.keys;

  @override
  String? read(String key) => values[key];

  @override
  void remove(String key) => values.remove(key);

  @override
  void write(String key, String value) => values[key] = value;
}
