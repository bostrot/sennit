import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' show PresenceType;
import 'package:weft/data/own_presence.dart';

void main() {
  group('ownPresenceFor', () {
    test('online in front, away in the background', () {
      expect(ownPresenceFor(share: true, inFront: true), PresenceType.online);
      expect(
        ownPresenceFor(share: true, inFront: false),
        PresenceType.unavailable,
      );
    });

    test('offline everywhere when sharing is off', () {
      expect(ownPresenceFor(share: false, inFront: true), PresenceType.offline);
      expect(
        ownPresenceFor(share: false, inFront: false),
        PresenceType.offline,
      );
    });
  });

  test('inactive counts as in front, hidden and paused do not', () {
    expect(isInFront(AppLifecycleState.resumed), isTrue);
    expect(isInFront(AppLifecycleState.inactive), isTrue);
    expect(isInFront(null), isTrue);
    expect(isInFront(AppLifecycleState.hidden), isFalse);
    expect(isInFront(AppLifecycleState.paused), isFalse);
    expect(isInFront(AppLifecycleState.detached), isFalse);
  });

  group('OwnPresence', () {
    late List<PresenceType> sent;
    late bool share;

    OwnPresence make({
      Duration awayAfter = Duration.zero,
      AppLifecycleState? initial = AppLifecycleState.resumed,
    }) => OwnPresence(
      announce: (presence) async => sent.add(presence),
      share: () => share,
      awayAfter: awayAfter,
      initialState: initial,
    );

    setUp(() {
      sent = [];
      share = true;
    });

    testWidgets('announces online on start and away in the background', (
      tester,
    ) async {
      final presence = make()..start();
      addTearDown(presence.dispose);
      expect(sent, [PresenceType.online]);

      presence.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(sent, [PresenceType.online]);

      presence.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(sent, [PresenceType.online, PresenceType.unavailable]);

      presence.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(sent, [
        PresenceType.online,
        PresenceType.unavailable,
        PresenceType.online,
      ]);
    });

    testWidgets('starting in the background is away from the first sync', (
      tester,
    ) async {
      final presence = make(initial: AppLifecycleState.paused)..start();
      addTearDown(presence.dispose);
      expect(sent, [PresenceType.unavailable]);
    });

    testWidgets('a desktop window goes away only after the delay', (
      tester,
    ) async {
      final presence = make(awayAfter: const Duration(minutes: 1))..start();
      addTearDown(presence.dispose);

      presence.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 30));
      expect(sent, [PresenceType.online]);

      // Back before the minute is up: nothing changes.
      presence.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump(const Duration(minutes: 2));
      expect(sent, [PresenceType.online]);

      presence.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await tester.pump(const Duration(minutes: 1));
      expect(sent, [PresenceType.online, PresenceType.unavailable]);
    });

    testWidgets('the privacy switch makes it offline, in front or not', (
      tester,
    ) async {
      final presence = make()..start();
      addTearDown(presence.dispose);

      share = false;
      presence.refresh();
      expect(sent, [PresenceType.online, PresenceType.offline]);

      presence.didChangeAppLifecycleState(AppLifecycleState.paused);
      presence.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(sent, [PresenceType.online, PresenceType.offline]);

      share = true;
      presence.refresh();
      expect(sent.last, PresenceType.online);
    });
  });
}
