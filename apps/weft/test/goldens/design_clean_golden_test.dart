import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/todo_fixtures.dart';

/// The Clean design: the greeting, favourites and the list on its sheet, and
/// a chat between its floating bar and composer. What else it does is in
/// design_clean_test.dart, without images.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> shoot(
    WidgetTester tester,
    String name,
    Widget screen, {
    Size size = const Size(390, 844),
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    await withShadows(() async {
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(
              inboxLayoutOf(WeftDesign.clean),
            ),
          ],
          child: screen,
        ),
        size: size,
        mode: mode,
        design: WeftDesign.clean,
        variant: variant,
        stores: stores,
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('design_clean_$name.png'),
      );
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('inbox, ${mode.name}', (tester) async {
      await shoot(tester, 'inbox_${mode.name}', const InboxShell(), mode: mode);
    });
    testWidgets('chat, ${mode.name}', (tester) async {
      await shoot(
        tester,
        'chat_${mode.name}',
        const ChatView(chatId: 'merged:anna'),
        mode: mode,
      );
    });
  }

  testWidgets('inbox, high contrast', (tester) async {
    await shoot(
      tester,
      'inbox_high_contrast',
      const InboxShell(),
      variant: weftAccessibilityVariants.firstWhere(
        (v) => v.name.contains('contrast'),
      ),
    );
  });

  testWidgets('inbox, tablet', (tester) async {
    await shoot(
      tester,
      'inbox_tablet',
      const InboxShell(),
      size: const Size(1100, 800),
    );
  });
}
