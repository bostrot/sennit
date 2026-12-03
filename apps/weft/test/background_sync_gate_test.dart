import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/background_sync.dart';

void main() {
  late List<bool> syncing;
  late int catchUps;
  late bool covered;

  BackgroundSyncGate gate() => BackgroundSyncGate(
    setSyncing: ({required enabled}) => syncing.add(enabled),
    catchUp: () async => catchUps++,
    pushCovers: () async => covered,
    grace: const Duration(milliseconds: 20),
  );

  setUp(() {
    syncing = [];
    catchUps = 0;
    covered = true;
  });

  Future<void> pastGrace() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  test('pauses after the grace period when push covers delivery', () async {
    final g = gate()..appInFront(inFront: false);
    expect(syncing, isEmpty);
    await pastGrace();
    expect(g.paused, isTrue);
    expect(syncing, [false]);

    g.appInFront(inFront: true);
    expect(g.paused, isFalse);
    expect(syncing, [false, true]);
  });

  test('a quick trip to another app does not pause', () async {
    final g = gate()
      ..appInFront(inFront: false)
      ..appInFront(inFront: true);
    await pastGrace();
    expect(g.paused, isFalse);
    expect(syncing, isEmpty);
  });

  test('keeps syncing when no gateway covers the background', () async {
    covered = false;
    final g = gate()..appInFront(inFront: false);
    await pastGrace();
    expect(g.paused, isFalse);
    expect(syncing, isEmpty);
  });

  test('keeps syncing when asking about push fails', () async {
    final g = BackgroundSyncGate(
      setSyncing: ({required enabled}) => syncing.add(enabled),
      catchUp: () async {},
      pushCovers: () async => throw StateError('no stores'),
      grace: const Duration(milliseconds: 20),
    )..appInFront(inFront: false);
    await pastGrace();
    expect(g.paused, isFalse);
  });

  test('a push syncs once first only while paused', () async {
    final g = gate();
    await g.beforePush();
    expect(catchUps, 0);

    g.appInFront(inFront: false);
    await pastGrace();
    await g.beforePush();
    expect(catchUps, 1);
  });

  test('a failed catch-up does not stop the push', () async {
    final g = BackgroundSyncGate(
      setSyncing: ({required enabled}) {},
      catchUp: () async => throw Exception('offline'),
      pushCovers: () async => true,
      grace: const Duration(milliseconds: 20),
    )..appInFront(inFront: false);
    await pastGrace();
    await expectLater(g.beforePush(), completes);
  });
}
