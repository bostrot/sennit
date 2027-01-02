import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/kept.dart';

void main() {
  const link = OpenRoomLink('#garden:example.org');
  const ada = '@ada:example.org';
  const ben = '@ben:example.org';

  test('a link that came to nobody is for whoever signs in, once', () {
    final kept = Kept<WeftLink>()..keep(link);
    expect(kept.signedOut(), isTrue, reason: 'not told yet');
    expect(kept.signedOut(), isFalse, reason: 'a failed sign-in says no more');
    expect(kept.fromNobody, isTrue);

    kept.claim(ada);
    expect(kept.take(ada), same(link));
    expect(kept.take(ada), isNull);
  });

  test('a link that came to an account goes when it signs out', () {
    final kept = Kept<WeftLink>()..keep(link, account: ada);
    expect(kept.signedOut(), isFalse);
    expect(kept.item, isNull);
  });

  test('a claimed link is not left for the next account', () {
    final kept = Kept<WeftLink>()..keep(link);
    kept
      ..signedOut()
      ..claim(ada)
      ..signedOut()
      ..claim(ben);
    expect(kept.take(ben), isNull);
  });

  test('an ended session keeps the link for its own account only', () {
    for (final (who, opens) in [(ada, true), (ben, false)]) {
      final kept = Kept<WeftLink>()..keep(link);
      expect(kept.sessionEnded(ada), isTrue);
      expect(kept.fromNobody, isFalse);
      kept.claim(who);
      expect(kept.take(who), opens ? same(link) : isNull);
      expect(kept.item, isNull);
    }
  });

  test('a link is not kept for ever', () {
    final came = DateTime(2030);
    for (final (after, opens) in [
      (const Duration(minutes: 59), true),
      (const Duration(minutes: 61), false),
    ]) {
      final kept = Kept<WeftLink>();
      withClock(Clock.fixed(came), () => kept.keep(link));
      withClock(
        Clock.fixed(came.add(after)),
        () => expect(kept.take(ada), opens ? same(link) : isNull),
      );
      expect(kept.item, isNull);
    }
  });

  test('a newer link takes the place of the one before, and is told', () {
    const newer = OpenRoomLink('#kitchen:example.org');
    final kept = Kept<WeftLink>()
      ..keep(link)
      ..signedOut()
      ..keep(newer);
    expect(kept.signedOut(), isTrue);
    expect(kept.take(ada), same(newer));
  });

  test('what is thrown away is told, what is opened is not', () {
    const other = OpenRoomLink('#kitchen:example.org');
    final gone = <WeftLink>[];
    Kept<WeftLink>(onDrop: gone.add)
      ..keep(link)
      ..keep(other)
      ..take(ada);
    expect(gone, [link], reason: 'a newer one took its place');

    gone.clear();
    Kept<WeftLink>(onDrop: gone.add)
      ..keep(link, account: ada)
      ..signedOut();
    expect(gone, [link], reason: 'signed out');

    gone.clear();
    Kept<WeftLink>(onDrop: gone.add)
      ..keep(link, account: ada)
      ..take(ben);
    expect(gone, [link], reason: 'another account');
  });

  testWidgets('it goes by itself after an hour', (tester) async {
    final gone = <WeftLink>[];
    final kept = Kept<WeftLink>(onDrop: gone.add)..keep(link);
    await tester.pump(const Duration(minutes: 59));
    expect(gone, isEmpty);
    await tester.pump(const Duration(minutes: 2));
    expect(gone, [link]);
    expect(kept.item, isNull);
  });

  test('the hour counts from when it was shared', () {
    final now = DateTime(2030);
    withClock(Clock.fixed(now), () {
      final gone = <WeftLink>[];
      final kept = Kept<WeftLink>(onDrop: gone.add)
        ..keep(link, since: now.subtract(const Duration(hours: 2)));
      expect(gone, [link]);
      expect(kept.signedOut(), isFalse, reason: 'nothing to promise');
    });
  });
}
