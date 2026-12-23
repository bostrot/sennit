import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/design_picker.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/a11y_harness.dart';

void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  ProviderContainer open() {
    final container = ProviderContainer(
      overrides: [storesProvider.overrideWithValue(stores)],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('the appearance is kept', () {
    test('mode, accent and density outlive the app', () {
      final notifier = open().read(appearanceProvider.notifier);
      notifier
        ..setMode(WeftThemeMode.amoled)
        ..setSeed(const Color(0xFF0CA678))
        ..setDensity(-1);

      final again = open().read(appearanceProvider);
      expect(again.mode, WeftThemeMode.amoled);
      expect(again.seed, const Color(0xFF0CA678));
      expect(again.densityScale, -1);
      expect(again.design, WeftDesign.current);
    });

    test('a design is stored by its id', () {
      open().read(appearanceProvider.notifier).setDesign(WeftDesign.bold);
      expect(stores.settings.getString(WeftSettings.design), 'bold');
    });

    test('a value written by another device applies at once', () {
      final container = open();
      expect(container.read(appearanceProvider).mode, WeftThemeMode.system);
      stores.settings.setString(WeftSettings.themeMode, 'dark');
      container.read(settingsRevisionProvider.notifier).bump();
      expect(container.read(appearanceProvider).mode, WeftThemeMode.dark);
    });

    test('what cannot be read falls back', () {
      stores.settings
        ..setString(WeftSettings.themeMode, 'sepia')
        ..setString(WeftSettings.seedColor, 'red')
        ..setString(WeftSettings.density, 'NaN')
        ..setString(WeftSettings.design, 'from-a-newer-build');
      expect(open().read(appearanceProvider), const WeftAppearance());
    });

    test('an unfinished design reads as the default', () {
      for (final design in WeftDesign.values) {
        expect(
          WeftDesign.byId(design.id),
          design.spec.ready ? design : WeftDesign.current,
        );
      }
    });

    test('a setting about something else tells nobody', () {
      final container = open();
      var changes = 0;
      container.listen(appearanceProvider, (_, _) => changes++);
      stores.settings.setBool(WeftSettings.mediaAutoplay, value: false);
      container.read(settingsRevisionProvider.notifier).bump();
      container.read(appearanceProvider);
      expect(changes, 0);
    });
  });

  group('the picker', () {
    Future<ProviderContainer> pump(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
    }) => pumpScreen(
      tester,
      const Scaffold(
        body: SingleChildScrollView(
          padding: EdgeInsets.all(WeftSpace.xl),
          child: DesignPicker(designs: WeftDesign.values),
        ),
      ),
      size: size,
      stores: stores,
      textScale: textScale,
    );

    testWidgets('two by two on a phone, in one row where there is room', (
      tester,
    ) async {
      final previews = find.byType(WeftDesignPreview);
      await pump(tester);
      expect({
        for (var i = 0; i < 4; i++) tester.getTopLeft(previews.at(i)).dy,
      }, hasLength(2));
      await pump(tester, size: const Size(700, 900));
      expect({
        for (var i = 0; i < 4; i++) tester.getTopLeft(previews.at(i)).dy,
      }, hasLength(1));
    });

    testWidgets('a tap chooses the design and stores it', (tester) async {
      await pump(tester);
      await tester.tap(find.text('Bold'));
      await tester.pumpAndSettle();
      expect(stores.settings.getString(WeftSettings.design), 'bold');
    });

    testWidgets('each card is one button that says whether it is chosen', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pump(tester);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Classic, As before')),
        isSemantics(isButton: true, isSelected: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Clean, Plain and calm')),
        isSemantics(isButton: true, isSelected: false, hasTapAction: true),
      );
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
    });

    testWidgets('fits a small phone at three times the text size', (
      tester,
    ) async {
      await pump(tester, size: const Size(320, 640), textScale: 3);
      expect(tester.takeException(), isNull);
    });
  });
}
