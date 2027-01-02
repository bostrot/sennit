import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import '../support/ai_settings_scenes.dart';
import '../support/companion_tools_fixtures.dart';
import '../support/golden_harness.dart';

/// Goldens for settings an AI changes: the cards of the three levels, the two
/// permissions, what a program asks for and did, and the list of changes.
void main() {
  setUpAll(loadGoldenFonts);

  for (final (mode, suffix) in const [
    (WeftThemeMode.dark, 'dark'),
    (WeftThemeMode.light, 'light'),
  ]) {
    for (final scene in AiSettingsScene.values) {
      testWidgets('${scene.name}, $suffix', (tester) async {
        await withClock(Clock.fixed(toolsNow), () async {
          await pumpAiSettingsScene(tester, scene, mode: mode);
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile('ai_settings_${scene.name}_$suffix.png'),
          );
          // The note's timer.
          await tester.pump(const Duration(seconds: 10));
        });
      });
    }
  }
}
