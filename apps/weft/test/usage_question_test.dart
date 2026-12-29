import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/attention_providers.dart';
import 'package:weft/app/counts_opened.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/usage_question.dart';
import 'package:weft/app/usage_stats_providers.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/lock/app_lock.dart';
import 'package:weft/features/lock/lock_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/features/settings/usage_stats_consent.dart';
import 'package:weft/services/analytics/usage_consent.dart';
import 'package:weft/services/review/review_prompt.dart';
import 'package:weft/services/tips/attention.dart';
import 'package:weft_store/weft_store.dart';

import 'support/attention_scene.dart';
import 'support/golden_harness.dart';

/// When the question about usage statistics comes, to whom, and that an
/// answer is the end of it.
void main() {
  final en = lookupAppL10n(const Locale('en'));
  late AttentionScene scene;
  setUp(() {
    reviewSessionHadError = false;
    scene = AttentionScene()..settled();
    scene.settings.remove(WeftSettings.usageStatsAsked);
  });

  Future<AttentionKind?> look() async {
    final c = await scene.launch();
    final kind = c
        .read(attentionProvider.notifier)
        .look(returned: false, typing: false);
    c.dispose();
    return kind;
  }

  Future<List<int>> daysAsked({int days = 60, void Function()? onAsked}) async {
    final asked = <int>[];
    for (var day = 0; day < days; day++) {
      if (await look() == AttentionKind.statistics) {
        asked.add(day);
        onAsked?.call();
      }
      scene.wait(days: 1);
    }
    return asked;
  }

  group('who is asked', () {
    test('who has no answer yet, once, after the first days', () async {
      scene.settings.setInt(
        WeftSettings.reviewFirstSeenMs,
        scene.now.millisecondsSinceEpoch,
      );
      expect(
        await daysAsked(
          onAsked: () => answerUsageStats(scene.settings, allowed: true),
        ),
        [3],
      );
    });

    test('somebody here for long who never saw it, before the rest', () async {
      scene
        ..open()
        ..contacts = true
        ..design = true;
      scene.settings.setBool(WeftSettings.contactsOffered, value: true);
      expect(
        await daysAsked(
          onAsked: () => answerUsageStats(scene.settings, allowed: false),
        ),
        [0],
      );
    });

    for (final yes in [true, false]) {
      test('never again after an earlier ${yes ? 'yes' : 'no'}', () async {
        scene.open();
        scene.settings
          ..setBool(WeftSettings.usageStatsAsked, value: true)
          ..setBool(WeftSettings.usageStats, value: yes);
        expect(await daysAsked(), isEmpty);
      });
    }

    test('not beside an open chat, during a call or the first start', () async {
      scene.open();
      final c = await scene.launch();
      addTearDown(c.dispose);
      AttentionKind? now() => c
          .read(attentionProvider.notifier)
          .look(returned: false, typing: false);
      c.read(selectedChatProvider.notifier).select('a');
      expect(now(), isNot(AttentionKind.statistics));
      // That was somebody else's turn, or nobody's.
      scene.settings
        ..remove(WeftSettings.attentionLastMs)
        ..remove(WeftSettings.attentionCard);

      scene.inCall = true;
      expect(await look(), isNull);
      scene.inCall = false;
      scene.settings.setBool(WeftSettings.onboardingDone, value: false);
      expect(await look(), isNull);
      scene.settings.setBool(WeftSettings.onboardingDone, value: true);
      expect(await look(), AttentionKind.statistics);
    });
  });

  for (final answer in [
    en.usageStatsConsentAllow,
    en.usageStatsConsentDecline,
    en.commonSkip,
  ]) {
    testWidgets('not again after the first start, left with "$answer"', (
      tester,
    ) async {
      FirstStart(scene.settings)
        ..creating()
        ..page = 9;
      var done = false;
      await scene.pump(tester, FirstStartScreen(onDone: () => done = true));
      expect(find.text(en.usageStatsConsentTitle), findsOneWidget);
      await tester.pump(UsageAnswers.rest);
      await tester.tap(find.text(answer));
      expect(done, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await tester.runAsync(daysAsked), isEmpty);
    });
  }

  testWidgets('not over the lock screen, but after it', (tester) async {
    scene.open();
    scene.settings.setBool(AppLockSettings.enabled, value: true);
    final container = await scene.pump(
      tester,
      // Below the navigator here; the app has it above, to the same effect.
      AppLockGate(
        child: Scaffold(body: InboxNotes(onSignIn: (_) {})),
      ),
    );
    await tester.pump(const Duration(seconds: 20));
    expect(scene.statistics, 0);
    container.read(appLockSessionProvider.notifier).unlock();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(scene.statistics, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(scene.statistics, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('counted in front only, and at once after a yes', (tester) async {
    final sent = <Map<String, String>>[];
    final stores = scene.stores;
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    void to(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          clockProvider.overrideWithValue(() => scene.now),
          usageSenderProvider.overrideWithValue(
            ({required name, required page, required props}) async =>
                sent.add({'name': name, ...props}),
          ),
        ],
        child: const CountsOpened(child: SizedBox()),
      ),
    );
    final revision = ProviderScope.containerOf(
      tester.element(find.byType(SizedBox)),
    ).read(settingsRevisionProvider.notifier);
    Future<void> settle() => tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    to(AppLifecycleState.inactive);
    to(AppLifecycleState.hidden);
    // A yes that comes from another device while this one is in a pocket.
    answerUsageStats(stores.settings, allowed: true);
    revision.bump();
    await tester.pump();
    await settle();
    expect(sent, isEmpty);

    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    await settle();
    expect(sent.single['name'], 'App opened');
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    await settle();
    expect(sent, hasLength(1));

    answerUsageStats(stores.settings, allowed: false);
    revision.bump();
    await tester.pump();
    scene.wait(days: 1);
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    await settle();
    expect(sent, hasLength(1));

    // Allowed with the app open: today counts, without leaving it first.
    answerUsageStats(stores.settings, allowed: true);
    revision.bump();
    await tester.pump();
    await settle();
    expect(sent, hasLength(2));
  });

  testWidgets('a start is told once, in front, with the chats on screen', (
    tester,
  ) async {
    final sent = <String>[];
    void to(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    addTearDown(() => to(AppLifecycleState.resumed));
    Future<SignInStepsDone> start({required bool? yes}) async {
      sent.clear();
      if (yes == null) {
        scene.settings.remove(WeftSettings.usageAllowed);
      } else {
        answerUsageStats(scene.settings, allowed: yes);
      }
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            storesProvider.overrideWithValue(scene.stores),
            clockProvider.overrideWithValue(() => scene.now),
            systemVersionProvider.overrideWith((ref) async => 16),
            usageSenderProvider.overrideWithValue(
              ({required name, required page, required props}) async =>
                  sent.add('$name $page'),
            ),
          ],
          child: const CountsOpened(child: SizedBox()),
        ),
      );
      return ProviderScope.containerOf(
        tester.element(find.byType(SizedBox)),
      ).read(signInStepsDoneProvider.notifier);
    }

    // Started by a push, and opened later.
    var steps = await start(yes: true);
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.hidden);
    steps.report(done: true);
    await tester.pump();
    expect(sent, isNot(contains('pageview /')));
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    await tester.pump();
    expect(sent.where((s) => s == 'pageview /'), hasLength(1));
    // Coming back is no start.
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    steps
      ..report(done: false)
      ..report(done: true);
    await tester.pump();
    expect(sent.where((s) => s == 'pageview /'), hasLength(1));

    for (final yes in [null, false]) {
      steps = await start(yes: yes);
      steps.report(done: true);
      await tester.pump();
      expect(sent, isEmpty);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an answer given elsewhere stands when the question is closed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        supportedLocales: weftSupportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              askUsageStatsOnce(context, scene.settings, onChanged: () {}),
            ),
            child: const Text('ask'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ask'));
    await tester.pumpAndSettle();
    answerUsageStats(scene.settings, allowed: true);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byType(UsageStatsConsentDialog), findsNothing);
    expect(UsageConsent.of(scene.settings), UsageConsent.current);
  });

  testWidgets('the switch tells each kind of yes what is sent for it', (
    tester,
  ) async {
    scene.settings
      ..setBool(WeftSettings.usageStatsAsked, value: true)
      ..setBool(WeftSettings.usageStats, value: true);
    await pumpWeft(
      tester,
      const SettingsScreen(),
      size: const Size(500, 2400),
      stores: scene.stores,
    );
    await tester.enterText(
      find.byType(SettingsSearchField),
      en.settingsUsageStatsTitle,
    );
    await tester.pumpAndSettle();
    final toggle = find.widgetWithText(
      SwitchListTile,
      en.settingsUsageStatsTitle,
    );
    expect(find.text(en.settingsUsageStatsEarlierYes), findsOneWidget);
    expect(find.text(en.settingsUsageStatsEarlierNote), findsOneWidget);
    expect(find.text(en.usageStatsConsentBody), findsNothing);
    for (var i = 0; i < 2; i++) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(find.text(en.settingsUsageStatsEarlierYes), findsNothing);
    expect(find.text(en.usageStatsConsentBody), findsOneWidget);
    expect(UsageConsent.of(scene.settings), UsageConsent.current);
  });

  group('the real question', () {
    /// The chat list on a phone, asking as the app does.
    Future<ProviderContainer> phone(WidgetTester tester, Widget child) async {
      scene
        ..open()
        ..asks = askUsageStatsInChatList;
      return scene.pump(tester, child);
    }

    Finder question() => find.byType(UsageStatsConsentDialog);
    NavigatorState navigator(WidgetTester tester) =>
        tester.state<NavigatorState>(find.byType(Navigator).first);
    Future<void> rest(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
    }

    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 40));
    }

    testWidgets('comes after a chat was opened and closed', (tester) async {
      await phone(tester, const InboxShell());
      await tester.tap(find.text('a').first);
      await rest(tester);
      expect(question(), findsNothing);
      navigator(tester).pop();
      await rest(tester);
      expect(question(), findsOneWidget);
      await end(tester);
    });

    testWidgets(
      'never opens over a chat, not even one opened in the same moment',
      (tester) async {
        await phone(tester, Scaffold(body: InboxNotes(onSignIn: (_) {})));
        await tester.pump(const Duration(milliseconds: 2600));
        expect(question(), findsNothing);
        unawaited(
          navigator(
            tester,
          ).push(MaterialPageRoute<void>(builder: (_) => const Text('chat'))),
        );
        // The time is up before the chat has had its first frame.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(question(), findsNothing);
        navigator(tester).pop();
        await rest(tester);
        expect(question(), findsOneWidget);
        await end(tester);
      },
    );

    testWidgets('waits beside an open chat until that is closed', (
      tester,
    ) async {
      // Nothing else to take the turn while the chat is open.
      scene.settings.setBool(WeftSettings.tipsEnabled, value: false);
      final c = await phone(
        tester,
        Scaffold(body: InboxNotes(onSignIn: (_) {}, chatBeside: true)),
      );
      c.read(selectedChatProvider.notifier).select('a');
      await rest(tester);
      expect(question(), findsNothing);
      c.read(selectedChatProvider.notifier).select(null);
      await rest(tester);
      expect(question(), findsOneWidget);
      await end(tester);
    });
  });
}
