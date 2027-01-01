import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/now_ai_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/now/now_forgotten_screen.dart';
import 'package:weft/services/now/now_context.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/now_fixtures.dart';
import '../support/todo_fixtures.dart';

/// The Now design's start tab. The rest of it is Clean, which has its own
/// images; what the tab does is in now_screen_test.dart.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> shoot(
    WidgetTester tester,
    String name, {
    NowChatRepository? repository,
    Size size = const Size(390, 844),
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
    NowAssist assist = const NowAssist(),
    NowFound? found,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    await withShadows(() async {
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(
              inboxLayoutOf(WeftDesign.now),
            ),
            // Made in this scope, to see the layout above.
            homeTabProvider.overrideWith(HomeTabNotifier.new),
            // What a model said, without one.
            nowAssistProvider.overrideWithBuild((ref, _) => assist),
            nowFoundProvider.overrideWith((ref, _) async => found),
          ],
          child: const InboxShell(),
        ),
        size: size,
        mode: mode,
        design: WeftDesign.now,
        variant: variant,
        stores: stores,
        repository: repository ?? NowChatRepository(),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('design_now_$name.png'),
      );
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('a question, ${mode.name}', (tester) async {
      await shoot(tester, 'question_${mode.name}', mode: mode);
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('with AI, ${mode.name}', (tester) async {
      await shoot(
        tester,
        'ai_${mode.name}',
        mode: mode,
        assist: NowAssist(
          help: const NowHelp(NowHelpState.done, [
            'Sure, one moment',
            "I'll look it up later",
          ]),
          groups: [
            (
              chat: nowChat('choir', 'Choir', '', group: true, unread: 24),
              summary: 'Rehearsal moved to 18:30, bring the red folder',
            ),
          ],
        ),
        found: NowFound(
          chatId: '!sofia:example.org',
          chatTitle: 'Sofia Brandt',
          text: 'The clinic is at Mill Lane 12',
          at: nowClock.subtract(const Duration(days: 7)),
        ),
      );
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('nobody forgotten, ${mode.name}', (tester) async {
      final stores = todoStores(items: []);
      addTearDown(stores.dispose);
      fillNowForgotten(stores.settings);
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [clockProvider.overrideWithValue(() => nowClock)],
          child: const Scaffold(body: NowForgottenRow()),
        ),
        size: const Size(390, 844),
        mode: mode,
        design: WeftDesign.now,
        stores: stores,
        repository: NowChatRepository(nowForgottenScene()),
      );
      // Opened as the user does, so that it has its back button.
      await tester.tap(find.byType(NowForgottenRow));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('design_now_forgotten_${mode.name}.png'),
      );
    });
  }

  testWidgets('nobody waiting', (tester) async {
    await shoot(tester, 'calm', repository: NowChatRepository([]));
  });

  testWidgets('right to left, large text', (tester) async {
    await shoot(
      tester,
      'rtl_large_text',
      variant: const WeftGoldenVariant(
        name: 'rtl_large_text',
        locale: Locale('ar'),
        textScale: 1.6,
      ),
    );
  });
}
