import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/review/review_prompt.dart';

void main() {
  final now = DateTime(2026, 11, 25, 12);

  ReviewCounters happy({
    Duration installed = const Duration(days: 20),
    int activeDays = 9,
    int messagesSent = 40,
    DateTime? lastPrompt,
    String? lastPromptVersion,
  }) => ReviewCounters(
    firstSeen: now.subtract(installed),
    activeDays: activeDays,
    messagesSent: messagesSent,
    lastPrompt: lastPrompt,
    lastPromptVersion: lastPromptVersion,
  );

  bool ask({
    ReviewStore store = ReviewStore.play,
    ReviewCounters? counters,
    String version = '1.0.27',
  }) => shouldRequestReview(
    store: store,
    counters: counters ?? happy(),
    now: now,
    version: version,
  );

  group('shouldRequestReview', () {
    test('asks a settled, active user', () {
      expect(ask(), isTrue);
      expect(ask(store: ReviewStore.appStore), isTrue);
    });

    test('never asks from a build no store distributed', () {
      expect(ask(store: ReviewStore.none), isFalse);
    });

    test('waits until the install is old enough', () {
      expect(
        ask(counters: happy(installed: const Duration(days: 13))),
        isFalse,
      );
      expect(ask(counters: happy(installed: const Duration(days: 14))), isTrue);
    });

    test('waits for enough active days', () {
      expect(ask(counters: happy(activeDays: 6)), isFalse);
      expect(ask(counters: happy(activeDays: 7)), isTrue);
    });

    test('waits for enough sent messages', () {
      expect(ask(counters: happy(messagesSent: 19)), isFalse);
      expect(ask(counters: happy(messagesSent: 20)), isTrue);
    });

    test('at most once per version', () {
      final counters = happy(
        lastPrompt: now.subtract(const Duration(days: 200)),
        lastPromptVersion: '1.0.27',
      );
      expect(ask(counters: counters), isFalse);
      expect(ask(counters: counters, version: '1.0.28'), isTrue);
    });

    test('three times a year at most, even across versions', () {
      expect(
        ask(
          counters: happy(
            lastPrompt: now.subtract(const Duration(days: 121)),
            lastPromptVersion: '1.0.20',
          ),
        ),
        isFalse,
      );
      expect(
        ask(
          counters: happy(
            lastPrompt: now.subtract(const Duration(days: 122)),
            lastPromptVersion: '1.0.20',
          ),
        ),
        isTrue,
      );
    });
  });

  group('ReviewStore.resolve', () {
    ReviewStore resolve(String define, TargetPlatform platform) =>
        ReviewStore.resolve(define, platform: platform, isWeb: false);

    test('Play builds ask only on Android', () {
      expect(resolve('play', TargetPlatform.android), ReviewStore.play);
      expect(resolve('play', TargetPlatform.iOS), ReviewStore.none);
    });

    test('App Store builds ask on iOS and macOS', () {
      expect(resolve('appstore', TargetPlatform.iOS), ReviewStore.appStore);
      expect(resolve('appstore', TargetPlatform.macOS), ReviewStore.appStore);
      expect(resolve('appstore', TargetPlatform.android), ReviewStore.none);
    });

    test('release-page, desktop, F-Droid and web builds never ask', () {
      expect(resolve('', TargetPlatform.android), ReviewStore.none);
      expect(resolve('', TargetPlatform.macOS), ReviewStore.none);
      expect(resolve('play', TargetPlatform.windows), ReviewStore.none);
      expect(resolve('appstore', TargetPlatform.linux), ReviewStore.none);
      expect(
        ReviewStore.resolve(
          'play',
          platform: TargetPlatform.android,
          isWeb: true,
        ),
        ReviewStore.none,
      );
    });
  });

  group('ReviewPrompter', () {
    late WeftStores stores;
    late DateTime clock;
    late int requests;

    ReviewPrompter prompter({String version = '1.0.27'}) => ReviewPrompter(
      stores.settings,
      store: ReviewStore.play,
      version: version,
      clock: () => clock,
      request: () async => requests++,
    );

    setUp(() {
      stores = WeftStores.inMemory();
      clock = DateTime(2026, 11, 1, 9);
      requests = 0;
    });
    tearDown(() => stores.dispose());

    test('counts each day once and every send', () {
      final p = prompter()..recordActive();
      p.recordActive();
      clock = clock.add(const Duration(hours: 3));
      p
        ..noteMessageSent()
        ..noteMessageSent();
      clock = clock.add(const Duration(days: 1));
      p.recordActive();

      final counters = p.counters();
      expect(counters.activeDays, 2);
      expect(counters.messagesSent, 2);
      expect(counters.firstSeen, DateTime(2026, 11, 1, 9));
    });

    /// Two weeks of use, two messages on each day.
    void settle(ReviewPrompter p) {
      for (var day = 0; day < 14; day++) {
        p
          ..noteMessageSent()
          ..noteMessageSent();
        expect(p.due, isFalse, reason: 'not on day $day');
        clock = clock.add(const Duration(days: 1));
      }
    }

    test('a send never asks, it only makes it due', () {
      final p = prompter();
      settle(p);
      expect(p.due, isTrue);
      p.noteMessageSent();
      expect(requests, 0);
    });

    test('once asked, not again this version, and not for 122 days', () async {
      final p = prompter();
      settle(p);
      await p.ask();
      expect(requests, 1);
      expect(p.due, isFalse);

      final next = prompter(version: '1.0.28');
      clock = clock.add(const Duration(days: 121));
      expect(next.due, isFalse);
      clock = clock.add(const Duration(days: 1));
      expect(p.due, isFalse, reason: 'the same version');
      expect(next.due, isTrue);
    });

    test('a store that throws still counts as asked', () async {
      final p = ReviewPrompter(
        stores.settings,
        store: ReviewStore.play,
        version: '1.0.27',
        clock: () => clock,
        request: () async => throw StateError('no Play services'),
      );
      settle(p);
      await p.ask();
      expect(p.due, isFalse);
    });
  });
}
