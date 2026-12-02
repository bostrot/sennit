/// The local models screen's chat models in every locale, at both ends of the
/// text scale, on a phone — the same check as `l10n_overflow_test.dart` for a
/// section that file cannot reach: it sits at the bottom of a long, lazily
/// built list.
///
/// Pumped with the least memory there is, so both memory warnings — the
/// longest text the panel can show — are on screen, and with both models
/// installed and one in use, so every switch and field is too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/on_device_model_panel.dart';
import 'package:weft/services/ai/on_device/on_device_models.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_model_installer.dart';
import 'support/golden_harness.dart';

void main() {
  setUpAll(loadGoldenFonts);

  const phone = Size(360, 800);

  for (final locale in weftSupportedLocales) {
    final tag = locale.toLanguageTag();
    for (final scale in const [1.0, 2.0]) {
      testWidgets('$tag at ${scale}x', (tester) async {
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previous);
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        stores.settings.setString(
          WeftSettings.onDeviceLlmModel,
          OnDeviceLlmSpec.bonsai8b.id,
        );

        await pumpWeft(
          tester,
          Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                OnDeviceModelPanel(ramBytes: 3 * 1024 * 1024 * 1024 - 1),
              ],
            ),
          ),
          size: phone,
          variant: WeftGoldenVariant(
            name: tag,
            locale: locale,
            textScale: scale,
          ),
          stores: stores,
          modelInstaller: FakeModelInstaller(
            installed: {for (final spec in OnDeviceLlmSpec.all) spec.id},
          ),
        );
        await tester.pump();

        expect(
          errors,
          isEmpty,
          reason:
              '$tag at ${scale}x reported ${errors.length} error(s). The '
              'first:\n'
              '${errors.isEmpty ? '' : errors.first.exceptionAsString()}',
        );
      });

      testWidgets('$tag on-device row at ${scale}x', (tester) async {
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previous);
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);

        await pumpWeft(
          tester,
          const AiSettingsScreen(),
          size: phone,
          variant: WeftGoldenVariant(
            name: tag,
            locale: locale,
            textScale: scale,
          ),
          stores: stores,
          modelInstaller: FakeModelInstaller(),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ai-source-on_device')),
          400,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();

        expect(
          errors,
          isEmpty,
          reason:
              '$tag at ${scale}x reported ${errors.length} error(s). The '
              'first:\n'
              '${errors.isEmpty ? '' : errors.first.exceptionAsString()}',
        );
      });

      // With Sennit AI on, the switch between the user's server and it.
      testWidgets('$tag provider switch at ${scale}x', (tester) async {
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previous);
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);

        await pumpWeft(
          tester,
          const AiSettingsScreen(),
          sennitAi: true,
          size: phone,
          variant: WeftGoldenVariant(
            name: tag,
            locale: locale,
            textScale: scale,
          ),
          stores: stores,
          modelInstaller: FakeModelInstaller(),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ai-source-sennit_ai')),
          400,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();

        expect(
          errors,
          isEmpty,
          reason:
              '$tag at ${scale}x reported ${errors.length} error(s). The '
              'first:\n'
              '${errors.isEmpty ? '' : errors.first.exceptionAsString()}',
        );
      });
    }
  }
}
