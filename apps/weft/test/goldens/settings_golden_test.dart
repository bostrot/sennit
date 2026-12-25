import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/look_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';
import '../support/settings_pages.dart';

/// The settings' start page and a page with a folded part, in every design:
/// simple, and with "Show advanced settings" on.
void main() {
  // Answered at once, or the ring around the icon in use comes some time after
  // the page.
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.bostrot.weft/app_icon'),
          (_) async => 'default',
        ),
  );

  /// The app icons are decoded outside the test's own clock; a busy machine
  /// would otherwise draw the page without them.
  Future<void> loadImages(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (final image in find.byType(Image).evaluate()) {
        await precacheImage((image.widget as Image).image, image);
      }
    });
    await tester.pumpAndSettle();
  }

  setUpAll(loadGoldenFonts);

  for (final design in WeftDesign.values) {
    final mode = design == WeftDesign.now
        ? WeftThemeMode.dark
        : WeftThemeMode.light;

    testWidgets('start page, ${design.name}', (tester) async {
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: const Size(412, 1000),
        mode: mode,
        design: design,
        stores: WeftStores.inMemory(),
      );
      await expectLater(
        find.byType(SettingsScreen),
        matchesGoldenFile('settings_start_${design.name}.png'),
      );
    });

    testWidgets('folded and changed, ${design.name}', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setBool(WeftSettings.hideDeletedMessages, value: true)
        ..setDouble(WeftSettings.density, -1);
      await pumpWeft(
        tester,
        const LookScreen(),
        size: const Size(412, 1500),
        mode: mode,
        design: design,
        stores: stores,
      );
      await loadImages(tester);
      await expectLater(
        find.byType(LookScreen),
        matchesGoldenFile('settings_folded_${design.name}.png'),
      );
    });

    testWidgets('unfolded, ${design.name}', (tester) async {
      final stores = WeftStores.inMemory();
      showAdvanced(stores);
      await pumpWeft(
        tester,
        const LookScreen(),
        size: const Size(412, 2500),
        mode: mode,
        design: design,
        stores: stores,
      );
      await loadImages(tester);
      await expectLater(
        find.byType(LookScreen),
        matchesGoldenFile('settings_unfolded_${design.name}.png'),
      );
    });
  }
}
