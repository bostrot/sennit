import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// The gradients made from the user's accent, all round the colour wheel.
void main() {
  WeftTodoColors colours(
    Color seed, {
    WeftDesign design = WeftDesign.now,
    Brightness brightness = Brightness.light,
  }) => WeftTheme.build(
    seed: seed,
    design: design,
    brightness: brightness,
  ).extension<WeftTodoColors>()!;

  double hue(Color color) => HSLColor.fromColor(color).hue;
  double apart(Color a, Color b) => ((hue(a) - hue(b) + 540) % 360 - 180).abs();

  final wheel = [
    for (var h = 0; h < 360; h += 10)
      HSLColor.fromAHSL(1, h.toDouble(), 0.75, 0.45).toColor(),
  ];

  test("Sennit's violet keeps its way to pink", () {
    for (final design in [
      WeftDesign.current,
      WeftDesign.clean,
      WeftDesign.now,
    ]) {
      final hero = colours(WeftTheme.defaultSeed, design: design).heroGradient;
      expect(apart(hero.first, hero.last), closeTo(76, 2));
      expect(hue(hero.last), inInclusiveRange(310, 340));
    }
  });

  test('every other accent stays in its own colour', () {
    for (final seed in wheel) {
      for (final brightness in Brightness.values) {
        final c = colours(seed, brightness: brightness);
        for (final gradient in [c.heroGradient, c.markGradient]) {
          for (final stop in gradient) {
            expect(apart(gradient.first, stop), lessThan(4), reason: '$seed');
          }
        }
      }
    }
  });

  test("a design's own accent is not taken for the violet", () {
    final hero = colours(
      WeftTheme.defaultSeed,
      design: WeftDesign.bold,
      brightness: Brightness.dark,
    ).heroGradient;
    expect(apart(hero.first, hero.last), lessThan(4));
  });

  test('white and the icon hold on every stop', () {
    for (final seed in [...wheel, WeftTheme.defaultSeed]) {
      for (final brightness in Brightness.values) {
        final scheme = WeftTheme.build(
          seed: seed,
          brightness: brightness,
        ).colorScheme;
        for (final signature in [false, true]) {
          final gradient = WeftAccentGradient(signature: signature);
          for (final stop in gradient.hero(
            scheme.primary,
            dark: brightness == Brightness.dark,
          )) {
            expect(
              WeftContrast.ratio(Colors.white, stop) + 1e-9,
              greaterThanOrEqualTo(WeftContrast.bodyText),
              reason: '$signature $seed $brightness',
            );
          }
        }
        for (final stop in const WeftAccentGradient().mark(scheme)) {
          expect(
            WeftContrast.ratio(scheme.onPrimary, stop) + 1e-9,
            greaterThanOrEqualTo(WeftContrast.uiComponent),
            reason: '$seed $brightness',
          );
        }
      }
    }
  });
}
