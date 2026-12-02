@Tags(['preview'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_advanced_screen.dart';
import 'package:weft/features/settings/ai_features_screen.dart';
import 'package:weft/features/settings/ai_privacy_screen.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/endpoints_screen.dart';
import 'package:weft/features/settings/models_screen.dart';
import 'package:weft/services/ai/on_device/on_device_models.dart';

import '../support/fake_model_installer.dart';
import '../support/golden_harness.dart';

/// Renders the AI settings to disk, on a phone and a desktop, to look at.
void main() {
  setUpAll(loadGoldenFonts);

  const out = String.fromEnvironment('PREVIEW_OUT', defaultValue: '/tmp/ai');

  WeftStores stores() {
    final s = WeftStores.inMemory();
    s.settings
      ..setString(WeftSettings.aiSource, 'sennit_ai')
      ..setString(
        WeftSettings.onDeviceLlmModel,
        OnDeviceLlmSpec.ternaryBonsai2b.id,
      )
      ..setString(WeftSettings.llmBaseUrl, 'http://ollama.local:11434/v1')
      ..setString(WeftSettings.llmModel, 'llama3.2')
      ..setString(WeftSettings.embeddingLocalModel, 'minilm-l6-v2');
    return s;
  }

  Future<void> shot(
    WidgetTester tester,
    String name,
    Widget child, {
    required bool phone,
  }) async {
    await pumpWeft(
      tester,
      RepaintBoundary(child: child),
      size: phone ? const Size(412, 1100) : const Size(1280, 860),
      mode: WeftThemeMode.light,
      surface: phone ? WeftSurface.touch : WeftSurface.mac,
      stores: stores(),
      sennitAi: true,
      modelInstaller: FakeModelInstaller(
        installed: {OnDeviceLlmSpec.ternaryBonsai2b.id},
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byType(RepaintBoundary).first,
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/${phone ? 'phone' : 'desktop'}_$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  final screens = <String, Widget Function()>{
    '1_ai': AiSettingsScreen.new,
    '2_advanced': AiAdvancedScreen.new,
    '3_features': AiFeaturesScreen.new,
    '4_privacy': AiPrivacyScreen.new,
    '5_own_server': EndpointsScreen.new,
    '6_local_models': ModelsScreen.new,
  };
  for (final phone in [true, false]) {
    for (final entry in screens.entries) {
      testWidgets('${phone ? 'phone' : 'desktop'} ${entry.key}', (
        tester,
      ) async {
        await shot(tester, entry.key, entry.value(), phone: phone);
      });
    }
  }
}
