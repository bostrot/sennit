import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/kept_link.dart';

void main() {
  const link = OpenRoomLink('#garden:example.org');
  const ada = '@ada:example.org';
  const ben = '@ben:example.org';

  test('a link that came to nobody is for whoever signs in, once', () {
    final kept = KeptLink()..keep(link);
    expect(kept.signedOut(), isTrue, reason: 'not told yet');
    expect(kept.signedOut(), isFalse, reason: 'a failed sign-in says no more');
    expect(kept.fromNobody, isTrue);

    kept.claim(ada);
    expect(kept.take(ada), same(link));
    expect(kept.take(ada), isNull);
  });

  test('a link that came to an account goes when it signs out', () {
    final kept = KeptLink()..keep(link, account: ada);
    expect(kept.signedOut(), isFalse);
    expect(kept.link, isNull);
  });

  test('a claimed link is not left for the next account', () {
    final kept = KeptLink()..keep(link);
    kept
      ..signedOut()
      ..claim(ada)
      ..signedOut()
      ..claim(ben);
    expect(kept.take(ben), isNull);
  });

  test('an ended session keeps the link for its own account only', () {
    for (final (who, opens) in [(ada, true), (ben, false)]) {
      final kept = KeptLink()..keep(link);
      expect(kept.sessionEnded(ada), isTrue);
      expect(kept.fromNobody, isFalse);
      kept.claim(who);
      expect(kept.take(who), opens ? same(link) : isNull);
      expect(kept.link, isNull);
    }
  });

  test('a link is not kept for ever', () {
    final came = DateTime(2030);
    for (final (after, opens) in [
      (const Duration(minutes: 59), true),
      (const Duration(minutes: 61), false),
    ]) {
      final kept = KeptLink();
      withClock(Clock.fixed(came), () => kept.keep(link));
      withClock(
        Clock.fixed(came.add(after)),
        () => expect(kept.take(ada), opens ? same(link) : isNull),
      );
      expect(kept.link, isNull);
    }
  });

  test('a newer link takes the place of the one before, and is told', () {
    const newer = OpenRoomLink('#kitchen:example.org');
    final kept = KeptLink()
      ..keep(link)
      ..signedOut()
      ..keep(newer);
    expect(kept.signedOut(), isTrue);
    expect(kept.take(ada), same(newer));
  });
}
