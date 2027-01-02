import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/shared_opening.dart';

/// What a background process opens once, over the hours it may live.
void main() {
  late List<String> steps;
  late List<Completer<String>> openings;
  late SharedOpening<String> shared;

  setUp(() {
    steps = [];
    openings = [];
    shared = SharedOpening(
      open: () {
        steps.add('open');
        openings.add(Completer());
        return openings.last.future;
      },
      close: (opened) async {
        steps.add('closing $opened');
        await Future<void>.delayed(const Duration(seconds: 1));
        steps.add('closed');
      },
    );
  });

  /// Asks, and gives the answer once there is one.
  List<Object> ask() {
    final answer = <Object>[];
    unawaited(shared().then(answer.add, onError: answer.add));
    return answer;
  }

  testWidgets('everybody who asks shares one opening', (tester) async {
    final answers = [ask(), ask()];
    await tester.pump();
    answers.add(ask());
    openings.single.complete('index');
    await tester.pump();
    answers.add(ask());
    await tester.pump();
    expect(answers, everyElement(['index']));
    expect(steps, ['open']);
  });

  testWidgets('one that failed is tried again by the next to ask, after a '
      'pause, and by nobody else', (tester) async {
    final first = ask();
    await tester.pump();
    openings.last.completeError('busy');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(first, ['busy']);
    expect(steps, ['open', 'closing null', 'closed']);

    // A burst, at once.
    final burst = [ask(), ask(), ask()];
    await tester.pump(const Duration(seconds: 1));
    expect(openings, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(openings, hasLength(2));
    openings.last.completeError('busy');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(burst, everyElement(['busy']));

    await tester.pump(const Duration(hours: 5));
    expect(openings, hasLength(2));

    final last = ask();
    await tester.pump();
    openings.last.complete('index');
    await tester.pump();
    expect(last, ['index']);
  });

  testWidgets('is never open twice: the next waits until the released one is '
      'closed', (tester) async {
    ask();
    await tester.pump();
    var released = false;
    unawaited(shared.release().then((_) => released = true));
    final next = ask();
    await tester.pump(const Duration(seconds: 3));
    expect(openings, hasLength(1));
    openings.first.complete('first');
    await tester.pump();
    expect(steps, ['open', 'closing first']);
    expect(released, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(released, isTrue);
    expect(steps, ['open', 'closing first', 'closed', 'open']);
    openings.last.complete('second');
    await tester.pump();
    expect(next, ['second']);
  });

  testWidgets('one released while it failed leaves the next one alone', (
    tester,
  ) async {
    ask();
    await tester.pump();
    unawaited(shared.release());
    final next = ask();
    openings.first.completeError('busy');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 2));
    expect(openings, hasLength(2));
    openings.last.complete('index');
    await tester.pump();
    expect(next, ['index']);
    ask();
    await tester.pump();
    expect(openings, hasLength(2));
  });

  testWidgets('released with nothing open is done at once', (tester) async {
    await shared.release();
    expect(steps, isEmpty);
  });

  group('nobody asks again', () {
    testWidgets('so it does by itself, one at a time, with pauses that grow up '
        'to a limit', (tester) async {
      final begun = <Duration>[];
      var running = 0;
      var most = 0;
      final trying = KeepTrying(() async {
        begun.add(tester.binding.clock.now().difference(DateTime(2026)));
        running++;
        if (running > most) most = running;
        await Future<void>.delayed(const Duration(seconds: 10));
        running--;
        return begun.length == 9;
      });
      var over = false;
      unawaited(trying.run().then((_) => over = true));
      for (var i = 0; i < 3600 && !over; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(over, isTrue);
      expect(most, 1);
      final pauses = [
        for (var i = 1; i < begun.length; i++)
          (begun[i] - begun[i - 1]).inSeconds - 10,
      ];
      expect(pauses, [15, 30, 60, 120, 240, 300, 300, 300]);
    });

    testWidgets('with a limit that depends on the failure', (tester) async {
      final begun = <int>[];
      var seconds = 0;
      final trying = KeepTrying(() async {
        begun.add(seconds);
        return false;
      }, most: () => Duration(minutes: begun.length < 5 ? 1 : 5));
      unawaited(trying.run());
      for (; seconds < 700; seconds++) {
        await tester.pump(const Duration(seconds: 1));
      }
      trying.stop();
      await tester.pump();
      final pauses = [
        for (var i = 1; i < begun.length; i++) begun[i] - begun[i - 1],
      ];
      // The first one began before the first second.
      expect(pauses.skip(1), [30, 60, 60, 120, 240]);
    });

    testWidgets('until it is told to stop, also in a pause', (tester) async {
      var begun = 0;
      final trying = KeepTrying(() async {
        begun++;
        return false;
      });
      var over = false;
      unawaited(trying.run().then((_) => over = true));
      await tester.pump(const Duration(seconds: 20));
      expect(begun, 2);
      trying.stop();
      await tester.pump();
      expect(over, isTrue);
      await tester.pump(const Duration(hours: 1));
      expect(begun, 2);
    });
  });
}
