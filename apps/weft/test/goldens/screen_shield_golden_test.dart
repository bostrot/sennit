import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';

/// The switch that blocks screenshots, under App lock.
void main() {
  setUpAll(loadGoldenFonts);

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('the screenshot switch under App lock ${mode.name}', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await pumpWeft(
        tester,
        const SettingsPageScreen(page: SettingsPage.privacy),
        size: const Size(390, 844),
        mode: mode,
        design: WeftDesign.clean,
        stores: stores,
      );
      await tester.scrollUntilVisible(
        find.text('App lock'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('App lock')),
        alignment: 0.3,
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp).first,
        matchesGoldenFile('screen_shield_settings_${mode.name}.png'),
      );
    });
  }
}
