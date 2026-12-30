import 'dart:convert';
import 'dart:math';

import 'package:test/test.dart';
import 'package:weft_remote/weft_remote.dart';

Matcher _fails(PairingFailure failure) => throwsA(
  isA<PairingException>().having((e) => e.failure, 'failure', failure),
);

void main() {
  late StaticKey phone;
  late StaticKey browser;

  setUp(() async {
    phone = await StaticKey.generate();
    browser = await StaticKey.generate();
  });

  /// Runs the three messages; returns both ends, codes worked out.
  Future<(PairingInitiator, PairingResponder)> exchange() async {
    final b = PairingInitiator(self: browser, name: 'Firefox · Linux');
    final p = PairingResponder(self: phone, name: 'Pixel');
    final reveal = await b.answer(await p.answer(await b.start()));
    await p.verify(reveal);
    return (b, p);
  }

  test('both ends show the same code and the token gets through', () async {
    final (b, p) = await exchange();
    expect(b.code, p.code);
    expect(b.code, inInclusiveRange(0, NumberPairing.codeSpace - 1));
    expect(p.browserKey, browser.publicId);
    expect(p.browserName, 'Firefox · Linux');
    expect(b.phonePublicKey, phone.publicKey);

    final verdict = await p.accept(p.code, 'one-time-token');
    // The token is sealed: nobody watching the socket reads it.
    expect(verdict, isNot(contains('one-time-token')));
    final result = await b.finish(verdict);
    expect(result.token, 'one-time-token');
    expect(result.phoneName, 'Pixel');
  });

  test('a fresh run gives a fresh code', () async {
    final codes = <int>{};
    for (var i = 0; i < 5; i++) {
      codes.add((await exchange()).$1.code);
    }
    expect(codes.length, greaterThan(1));
  });

  test('picking the wrong number refuses, and nothing is handed out', () async {
    final (b, p) = await exchange();
    final wrong = (p.code + 1) % NumberPairing.codeSpace;
    final verdict = await p.accept(wrong, 'one-time-token');
    expect(verdict, isNot(contains('one-time-token')));
    await expectLater(b.finish(verdict), _fails(PairingFailure.mismatch));
  });

  test('a declined or timed out request says so in the browser', () async {
    final (b, _) = await exchange();
    await expectLater(
      b.finish(NumberPairing.refusal(PairingFailure.declined)),
      _fails(PairingFailure.declined),
    );
    final other = PairingInitiator(self: browser, name: 'x');
    await other.start();
    await expectLater(
      other.answer(NumberPairing.refusal(PairingFailure.busy)),
      _fails(PairingFailure.busy),
    );
  });

  test('a nonce that does not match the commitment is refused', () async {
    final b = PairingInitiator(self: browser, name: 'Firefox');
    final p = PairingResponder(self: phone, name: 'Pixel');
    await b.answer(await p.answer(await b.start()));
    // A nonce chosen after seeing the phone's: what a party in between would
    // need to steer the code.
    final forged = jsonEncode({
      'n': base64Url.encode(List<int>.filled(32, 7)).replaceAll('=', ''),
    });
    await expectLater(p.verify(forged), _fails(PairingFailure.commitment));
  });

  test(
    'a replayed request and reveal give another code and no token',
    () async {
      // An eavesdropper recorded a whole run...
      final b = PairingInitiator(self: browser, name: 'Firefox');
      final first = await b.start();
      final p1 = PairingResponder(self: phone, name: 'Pixel');
      final reveal = await b.answer(await p1.answer(first));
      await p1.verify(reveal);

      // ...and plays the browser's messages back to the phone.
      final p2 = PairingResponder(self: phone, name: 'Pixel');
      final fresh = await p2.answer(first);
      final replayedCode = await p2.verify(reveal);
      // The phone's fresh nonce moves the code, so the user sees a number the
      // replaying side never showed; and even a lucky pick seals the token to
      // keys it does not hold.
      expect(replayedCode, isNot(b.code));
      final verdict = await p2.accept(replayedCode, 'replayed-token');
      final replayer = PairingInitiator(
        self: await StaticKey.generate(),
        name: 'Firefox',
      );
      await replayer.start();
      await replayer.answer(fresh);
      await expectLater(replayer.finish(verdict), throwsA(anything));
    },
  );

  test('a key swapped in between changes the code on one side', () async {
    // Someone answering in the phone's place, with its own key.
    final b = PairingInitiator(self: browser, name: 'Firefox');
    final impostor = PairingResponder(
      self: await StaticKey.generate(),
      name: 'Pixel',
    );
    final p = PairingResponder(self: phone, name: 'Pixel');
    final relayIn = PairingInitiator(
      self: await StaticKey.generate(),
      name: 'Firefox',
    );
    final request = await b.start();
    final toRelay = await p.answer(await relayIn.start());
    final reveal = await b.answer(await impostor.answer(request));
    await impostor.verify(reveal);
    await p.verify(await relayIn.answer(toRelay));
    expect(impostor.code, b.code);
    expect(relayIn.code, p.code);
    // The phone's offered codes hold its own code; the browser shows the
    // impostor's. They agree only by a one-in-a-million chance.
    expect(b.code, isNot(p.code));
  });

  test('a verdict sealed for another browser does not open', () async {
    final (_, p) = await exchange();
    final (other, _) = await exchange();
    final verdict = await p.accept(p.code, 'token');
    await expectLater(other.finish(verdict), _fails(PairingFailure.crypto));
  });

  test('malformed messages are protocol errors', () async {
    final p = PairingResponder(self: phone, name: 'Pixel');
    await expectLater(p.answer('not json'), _fails(PairingFailure.protocol));
    await expectLater(
      p.answer(jsonEncode({'pair': 1, 's': 'short'})),
      _fails(PairingFailure.protocol),
    );
    await expectLater(
      p.answer(jsonEncode({'pair': 99})),
      _fails(PairingFailure.protocol),
    );
  });

  test('a pairing request is told apart from a handshake', () async {
    final b = PairingInitiator(self: browser, name: 'Firefox');
    expect(NumberPairing.isRequest(await b.start()), isTrue);
    final ik = HandshakeInitiator(
      self: browser,
      phonePublicKey: phone.publicKey,
      name: 'Firefox',
    );
    expect(NumberPairing.isRequest(await ik.start()), isFalse);
    expect(NumberPairing.isRequest('garbage'), isFalse);
  });

  test('the choices hold the code once, among distinct decoys', () {
    for (var seed = 0; seed < 50; seed++) {
      final choices = NumberPairing.choices(123456, Random(seed));
      expect(choices, hasLength(NumberPairing.choiceCount));
      expect(choices.toSet(), hasLength(NumberPairing.choiceCount));
      expect(choices.where((c) => c == 123456), hasLength(1));
    }
    expect(NumberPairing.format(42917), '042 917');
    expect(NumberPairing.format(0), '000 000');
  });

  test('the browser names the phone knows', () {
    for (final name in ['Firefox · Windows', 'Browser · Linux', 'Safari']) {
      expect(browserNameOf(name), name);
    }
    for (final name in ['Opera', 'Opera · macOS', '', null]) {
      expect(browserNameOf(name), '');
    }
  });
}
