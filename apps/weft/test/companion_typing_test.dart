import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft_design/weft_design.dart';

import 'support/companion_fixtures.dart';

/// The dots while the companion's answer is on its way.
void main() {
  final dots = find.byType(WeftTypingBubble);
  final en = lookupAppL10n(const Locale('en'));
  late WeftStores stores;
  late SlowModel model;
  late CompanionService service;
  var on = true;

  Future<void> pumpChat(WidgetTester tester, {bool still = false}) async {
    on = true;
    stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    model = SlowModel();
    service = companionService(
      stores,
      l10n: en,
      write: model.write,
      enabled: () => on,
      active: false,
    );
    addTearDown(service.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          companionServiceProvider.overrideWithValue(service),
          companionOnProvider.overrideWithValue(true),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: const WeftAppearance().themeFor(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openCompanionChat(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.enterText(
      find.byKey(const ValueKey('companion-composer')),
      text,
    );
    await tester.tap(find.byKey(const ValueKey('companion-send')));
    await tester.pump();
    await tester.pump();
  }

  Future<void> answer(
    WidgetTester tester,
    CompanionResult result, {
    int request = 0,
  }) async {
    model.asked[request].complete(result);
    await tester.pump();
    await tester.pump();
  }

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
    await say(tester, 'Hi');
    expect(dots, findsOneWidget);

    await answer(tester, companionSaid('Hello!'));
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
    await say(tester, 'Hi');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(minutes: 1));
      expect(dots, findsOneWidget);
    }
    await answer(tester, companionSaid('x' * 400));
    expect(dots, findsNothing);
    expect(find.text('x' * 400), findsOneWidget);
  });

  testWidgets('an error ends them at once and offers another try', (
    tester,
  ) async {
    await pumpChat(tester);
    await say(tester, 'Hi');
    await answer(tester, (answer: null, failure: CompanionFailure.unreachable));
    expect(dots, findsNothing);
    expect(find.text(en.companionFailed), findsOneWidget);

    await tester.tap(find.text(en.commonRetry));
    await tester.pump();
    expect(dots, findsOneWidget);
    expect(find.text(en.companionFailed), findsNothing);
    await answer(tester, companionSaid('Hello!'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Hello!'), findsOneWidget);
  });

  testWidgets('still there after leaving the chat and coming back', (
    tester,
  ) async {
    await pumpChat(tester);
    await say(tester, 'Hi');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(dots, findsNothing);
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(dots, findsOneWidget);
    await answer(tester, companionSaid('Hello!'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
    expect(find.text('Hello!'), findsOneWidget);
  });

  testWidgets('an answer held back is already stored', (tester) async {
    await pumpChat(tester);
    await say(tester, 'Hi');
    await answer(tester, companionSaid('Hello!'));
    expect(dots, findsOneWidget);
    // Sennit closed now, and opened again.
    final again = companionService(
      stores,
      l10n: en,
      write: model.write,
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
    await say(tester, 'Hi');
    await answer(tester, companionSaid('Hello!'));
    await say(tester, 'And?');
    expect(
      [for (final m in service.snapshot.conversation) m.text],
      ['Hi', 'Hello!', 'And?'],
    );
    expect(dots, findsOneWidget);
    await answer(tester, companionSaid('Well.'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
    expect(find.text('Well.'), findsOneWidget);
  });

  testWidgets('two questions: they stay until the last answer', (tester) async {
    await pumpChat(tester);
    await say(tester, 'One');
    await say(tester, 'Two');
    await answer(tester, companionSaid('First'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('First'), findsOneWidget);
    expect(dots, findsOneWidget);
    await answer(tester, companionSaid('Second'), request: 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dots, findsNothing);
  });

  testWidgets('switching off or deleting ends them; a late answer is '
      'dropped', (tester) async {
    await pumpChat(tester);
    await say(tester, 'Hi');
    await service.deleteAll();
    await tester.pump();
    expect(dots, findsNothing);
    await answer(tester, companionSaid('Too late'));
    expect(
      service.snapshot.conversation.single.kind,
      CompanionMessageKind.intro,
    );

    await say(tester, 'Hi');
    expect(dots, findsOneWidget);
    on = false;
    await service.switched();
    await tester.pump();
    expect(dots, findsNothing);
    await answer(tester, companionSaid('Too late'), request: 1);
    expect(find.text('Too late'), findsNothing);
  });

  testWidgets('helplines the model asks for never wait', (tester) async {
    await pumpChat(tester);
    await say(tester, 'Everything feels heavy');
    await answer(tester, companionSaid('I hear you.', crisis: true));
    expect(dots, findsNothing);
    expect(find.byKey(const ValueKey('companion-crisis-card')), findsOneWidget);
  });

  testWidgets('a screen reader hears who is writing, and reduced motion '
      'stops the movement', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpChat(tester, still: true);
    await say(tester, 'Hi');
    expect(find.bySemanticsLabel('Robin is writing…'), findsOneWidget);
    // Past the send button's own ripple.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(dots, findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    // The notices that this is an AI stay beside them.
    expect(find.text(en.companionAiLabel), findsOneWidget);
    expect(find.text(en.companionBanner('Robin')), findsOneWidget);
    semantics.dispose();
  });
}
