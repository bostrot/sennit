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
}
