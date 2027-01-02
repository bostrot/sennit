import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/settings/main_screen_settings_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';
import '../support/todo_fixtures.dart';

/// The page that arranges a design's two bars, with the picture of them on
/// top. The bars as they start are in the designs' own images.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> shoot(
    WidgetTester tester,
    String name,
    WeftDesign design,
    List<String> bottom, {
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    stores.settings.setJson(
      WeftSettings.inboxBar(inboxLayoutOf(design).bar!.id),
      {'bottom': bottom},
    );
    await withShadows(() async {
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
            homeTabProvider.overrideWith(HomeTabNotifier.new),
            companionOnProvider.overrideWithValue(true),
          ],
          child: const MainScreenSettingsScreen(),
        ),
        size: const Size(390, 844),
        mode: mode,
        design: design,
        variant: variant,
        stores: stores,
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('home_bar_$name.png'),
      );
    });
  }

  testWidgets('names while they fit', (tester) async {
    await shoot(tester, 'clean_light', WeftDesign.clean, [
      'chats',
      'todo',
      'saved',
      'settings',
    ]);
  });

  testWidgets('icons when they do not', (tester) async {
    await shoot(tester, 'bold_dark', WeftDesign.bold, [
      'chats',
      'todo',
      'calendar',
      'search',
      'companion',
    ], mode: WeftThemeMode.dark);
  });

  testWidgets('right to left', (tester) async {
    await shoot(
      tester,
      'now_rtl',
      WeftDesign.now,
      ['now', 'chats', 'calendar', 'todo'],
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
    );
  });
}
