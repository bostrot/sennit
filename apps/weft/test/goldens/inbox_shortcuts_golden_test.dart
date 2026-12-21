import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/settings/main_screen_settings_screen.dart';

import '../support/golden_harness.dart';

/// The chat list's header with shortcut icons, and the screen that arranges
/// them — on a phone, where some wait in "More", and wide, where all fit.
void main() {
  setUpAll(loadGoldenFonts);

  WeftStores pinned(List<String> ids, {String? title}) {
    final stores = WeftStores.inMemory();
    stores.settings.setJson(WeftSettings.inboxShortcuts, {'ids': ids});
    if (title != null) {
      stores.settings
        ..setString(WeftSettings.inboxTitleMode, 'custom')
        ..setString(WeftSettings.inboxTitleText, title);
    }
    return stores;
  }

  for (final (name, mode) in [
    ('light', WeftThemeMode.light),
    ('dark', WeftThemeMode.dark),
  ]) {
    testWidgets('phone, default shortcuts, $name', (tester) async {
      await pumpWeft(
        tester,
        const InboxShell(),
        size: const Size(393, 852),
        mode: mode,
        stores: WeftStores.inMemory(),
      );
      await expectLater(
        find.byType(InboxShell),
        matchesGoldenFile('inbox_shortcuts_phone_$name.png'),
      );
    });

    testWidgets('wide, five shortcuts and a custom title, $name', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const InboxShell(),
        size: const Size(1400, 900),
        mode: mode,
        stores: pinned([
          'todo',
          'calendar',
          'search',
          'saved',
          'settings',
        ], title: 'Home'),
      );
      await expectLater(
        find.byType(InboxShell),
        matchesGoldenFile('inbox_shortcuts_wide_$name.png'),
      );
    });

    testWidgets('the setting, $name', (tester) async {
      await pumpWeft(
        tester,
        const MainScreenSettingsScreen(),
        size: const Size(430, 1200),
        mode: mode,
        stores: WeftStores.inMemory(),
      );
      await expectLater(
        find.byType(MainScreenSettingsScreen),
        matchesGoldenFile('main_screen_settings_$name.png'),
      );
    });
  }

  testWidgets('phone, right to left', (tester) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      size: const Size(393, 852),
      stores: WeftStores.inMemory(),
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
    );
    await expectLater(
      find.byType(InboxShell),
      matchesGoldenFile('inbox_shortcuts_phone_rtl.png'),
    );
  });
}
