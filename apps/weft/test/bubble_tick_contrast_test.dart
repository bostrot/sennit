import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/settings.dart';
import 'package:weft_design/weft_design.dart';

/// The ticks on one's own bubbles, in every design, light and dark, and with
/// accents a user may pick: readable, and as light or dark as the clock they
/// stand beside.
void main() {
  const accents = [
    WeftTheme.defaultSeed,
    Color(0xFF00A884),
    Color(0xFF2E7D32),
    Color(0xFFE17055),
    Color(0xFF0984E3),
    Color(0xFFFDCB6E),
    Color(0xFF808080),
  ];

  for (final design in WeftDesign.values) {
    for (final mode in WeftThemeMode.values) {
      test('${design.name}, ${mode.name}', () {
        for (final (seed, brightness, highContrast) in [
          for (final seed in accents)
            for (final brightness in Brightness.values)
              for (final high in [false, true]) (seed, brightness, high),
        ]) {
          final theme = WeftAppearance(
            mode: mode,
            seed: seed,
            design: design,
          ).themeFor(brightness, highContrast: highContrast);
          final palette = theme.extension<WeftPalette>()!;
          final bubble = palette.ownBubble;
          final ink = palette.ownBubbleText;
          final where = '$seed ${brightness.name} high contrast $highContrast';
          final marks = {
            'read': palette.readReceiptOn(bubble, ink: ink),
            'failed': WeftContrast.beside(ink, theme.colorScheme.error, bubble),
            'sent': palette.mutedOnBubble(true, alpha: 0.7),
            'clock': palette.mutedOnBubble(true),
          };
          final light = ink.computeLuminance() > bubble.computeLuminance();
          for (final MapEntry(key: name, value: color) in marks.entries) {
            expect(
              WeftContrast.ratio(color, bubble),
              greaterThanOrEqualTo(WeftContrast.uiComponent),
              reason: '$name, $where',
            );
            expect(
              WeftContrast.flatten(color, bubble).computeLuminance() >
                  bubble.computeLuminance(),
              light,
              reason: '$name is not on the side of the text, $where',
            );
          }
        }
      });
    }
  }
}
