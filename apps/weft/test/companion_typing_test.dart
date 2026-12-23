import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft_design/weft_design.dart';

import 'support/companion_fixtures.dart';

/// The dots while the companion's answer is on its way.
void main() {
  final dots = find.byType(WeftTypingBubble);
  final en = lookupAppL10n(const Locale('en'));
  late CompanionScene scene;

  Future<void> pumpChat(WidgetTester tester, {bool still = false}) async =>
      scene = await CompanionScene.open(tester, still: still);

  test('a second at least, three at most, longer for longer answers', () {
    expect(companionTypingTime(''), const Duration(seconds: 1));
    expect(
      companionTypingTime('x' * 100),
      greaterThan(companionTypingTime('x' * 20)),
    );
    expect(companionTypingTime('x' * 5000), const Duration(seconds: 3));
  });

  testWidgets('shown at once, and for the minimum time after a fast answer', (
    tester,
  ) async {
    await pumpChat(tester);
    expect(dots, findsNothing);
    await scene.say('Hi');
    expect(dots, findsOneWidget);

    await scene.answer(companionSaid('Hello!'));
    expect(dots, findsOneWidget);
    expect(find.text('Hello!'), findsNothing);
    await tester.pump(const Duration(milliseconds: 900));
    expect(dots, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(dots, findsNothing);
    expect(find.text('Hello!'), findsOneWidget);
  });

  testWidgets('a slow model keeps them for minutes, with nothing added', (
    tester,
  ) async {
    await pumpChat(tester);
    await scene.say('Hi');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(minutes: 1));
      expect(dots, findsOneWidget);
    }
    await scene.answer(companionSaid('x' * 400));
    expect(dots, findsNothing);
    expect(find.text('x' * 400), findsOneWidget);
  });

  testWidgets('an error ends them at once and offers another try', (
    tester,
  ) async {
    await pumpChat(tester);
    await scene.say('Hi');
    await scene.answer((answer: null, failure: CompanionFailure.unreachable));
    expect(dots, findsNothing);
    expect(find.text(en.companionFailed), findsOneWidget);

    await tester.tap(find.text(en.commonRetry));
    await tester.pump();
    expect(dots, findsOneWidget);
    expect(find.text(en.companionFailed), findsNothing);
    await scene.answer(companionSaid('Hello!'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Hello!'), findsOneWidget);
  });

  testWidgets('still there after leaving the chat and coming back', (
    tester,
  ) async {
    await pumpChat(tester);
    await scene.say('Hi');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(dots, findsNothing);
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(dots, findsOneWidget);
    await scene.answer(companionSaid('Hello!'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
    expect(find.text('Hello!'), findsOneWidget);
  });

  testWidgets('an answer held back is already stored', (tester) async {
    await pumpChat(tester);
    await scene.say('Hi');
    await scene.answer(companionSaid('Hello!'));
    expect(dots, findsOneWidget);
    // Sennit closed now, and opened again.
    final again = companionService(
      scene.stores,
      l10n: en,
      write: scene.model.write,
      active: false,
    );
    addTearDown(again.dispose);
    expect(again.snapshot.conversation.last.text, 'Hello!');
    expect(again.snapshot.thinking, isFalse);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('writing again shows the held answer and waits for the next', (
    tester,
  ) async {
    await pumpChat(tester);
    await scene.say('Hi');
    await scene.answer(companionSaid('Hello!'));
    await scene.say('And?');
    expect(
      [for (final m in scene.service.snapshot.conversation) m.text],
      ['Hi', 'Hello!', 'And?'],
    );
    expect(dots, findsOneWidget);
    await scene.answer(companionSaid('Well.'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
    expect(find.text('Well.'), findsOneWidget);
  });

  testWidgets('two questions: they stay until the last answer', (tester) async {
    await pumpChat(tester);
    await scene.say('One');
    await scene.say('Two');
    await scene.answer(companionSaid('First'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('First'), findsOneWidget);
    expect(dots, findsOneWidget);
    await scene.answer(companionSaid('Second'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
  });

  testWidgets('switching off or deleting ends them; a late answer is '
      'dropped', (tester) async {
    await pumpChat(tester);
    await scene.say('Hi');
    await scene.service.deleteAll();
    await tester.pump();
    expect(dots, findsNothing);
    await scene.answer(companionSaid('Too late'));
    expect(
      scene.service.snapshot.conversation.single.kind,
      CompanionMessageKind.intro,
    );

    await scene.say('Hi');
    expect(dots, findsOneWidget);
    scene.on = false;
    await scene.service.switched();
    await tester.pump();
    expect(dots, findsNothing);
    await scene.answer(companionSaid('Too late'), request: 1);
    expect(find.text('Too late'), findsNothing);
  });

  testWidgets('helplines the model asks for never wait', (tester) async {
    await pumpChat(tester);
    await scene.say('Everything feels heavy');
    await scene.answer(companionSaid('I hear you.', crisis: true));
    expect(dots, findsNothing);
    expect(find.byKey(const ValueKey('companion-crisis-card')), findsOneWidget);
  });

  testWidgets('a screen reader hears who is writing, and reduced motion '
      'stops the movement', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpChat(tester, still: true);
    await scene.say('Hi');
    expect(find.bySemanticsLabel('Robin is writing…'), findsOneWidget);
    // Past the send button's own ripple.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(dots, findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    // The notices that this is an AI stay beside them.
    expect(find.text(en.companionAiLabel), findsOneWidget);
    expect(find.text(en.companionBannerRemote('Robin')), findsOneWidget);
    semantics.dispose();
  });
}
