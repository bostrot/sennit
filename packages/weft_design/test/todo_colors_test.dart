import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// The to-do list's colours, over every theme and accents all round the
/// wheel: each ink readable on what it is drawn on, and the three efforts
/// still three colours.
void main() {
  final accents = <String, Color>{
    'default': WeftTheme.defaultSeed,
    'grey': const Color(0xFF808080),
    'pale yellow': const Color(0xFFFFF59D),
    for (var hue = 0; hue < 360; hue += 30)
      'hue $hue': HSLColor.fromAHSL(1, hue.toDouble(), 0.7, 0.5).toColor(),
  };
  final modes = <String, ThemeData Function(Color)>{
    for (final contrast in [false, true]) ...{
      'light${contrast ? ', high contrast' : ''}': (seed) => WeftTheme.build(
        seed: seed,
        brightness: Brightness.light,
        highContrast: contrast,
      ),
      'dark${contrast ? ', high contrast' : ''}': (seed) =>
          WeftTheme.build(seed: seed, highContrast: contrast),
      'amoled${contrast ? ', high contrast' : ''}': (seed) =>
          WeftTheme.build(seed: seed, amoled: true, highContrast: contrast),
    },
  };

  for (final MapEntry(key: mode, value: build) in modes.entries) {
    test('$mode: every ink clears WCAG AA with every accent', () {
      for (final MapEntry(key: accent, value: seed) in accents.entries) {
        final theme = build(seed);
        final page = theme.colorScheme.surface;
        final c = theme.extension<WeftTodoColors>()!;
        void check(String what, Color ink, Color on, double ratio) => expect(
          WeftContrast.ratio(ink, on) + 1e-9,
          greaterThanOrEqualTo(ratio),
          reason: '$what with the $accent accent',
        );
        const text = WeftContrast.bodyText;
        const ui = WeftContrast.uiComponent;
        for (final (name, tone) in [
          ('neutral', c.neutral),
          ('easy', c.easy),
          ('medium', c.medium),
          ('hard', c.hard),
        ]) {
          check('$name title', tone.ink, tone.card, text);
          check('$name details', tone.mutedInk, tone.card, text);
          check('$name checkbox and dots', tone.strong, tone.card, ui);
          check('$name tick', tone.onStrong, tone.strong, ui);
        }
        for (var i = 0; i < c.heroGradient.length; i++) {
          check('points text', c.onHero, c.heroGradient[i], text);
          check('points ring', c.heroRing, c.heroGradient[i], ui);
          if (i == 0) continue;
          for (final t in [0.25, 0.5, 0.75]) {
            final between = Color.lerp(
              c.heroGradient[i - 1],
              c.heroGradient[i],
              t,
            )!;
            check('points text', c.onHero, between, text);
            check('points ring', c.heroRing, between, ui);
          }
        }
        check('streak', c.onHeroPill, c.heroPill, text);
        check('due day', c.onDue, c.due, text);
        check('due day border', c.dueBorder, c.due, ui);
        check('due today', c.onDueNow, c.dueNow, text);
        check('urgent heading', c.urgentHeading, page, text);
        check('heading', c.heading, page, text);
      }
    });
  }

  test('the efforts keep apart and lean towards the accent', () {
    double hue(Color color) => HSLColor.fromColor(color).hue;
    for (final seed in accents.values) {
      final c = WeftTheme.build(
        seed: seed,
        brightness: Brightness.light,
      ).extension<WeftTodoColors>()!;
      expect(hue(c.easy.card), inInclusiveRange(140, 160));
      expect(hue(c.medium.card), inInclusiveRange(30, 50));
      expect((hue(c.hard.card) + 180) % 360 - 180, inInclusiveRange(0, 20));
    }
  });

  test('efforts above three share the strongest tone, none is neutral', () {
    final c = WeftTheme.build().extension<WeftTodoColors>()!;
    expect(c.toneFor(null), c.neutral);
    expect(c.toneFor(1), c.easy);
    expect(c.toneFor(2), c.medium);
    for (final effort in [3, 4, 5]) {
      expect(c.toneFor(effort), c.hard);
    }
  });

  test('high contrast drops the tints for the page and a strong edge', () {
    final theme = WeftTheme.build(highContrast: true);
    final c = theme.extension<WeftTodoColors>()!;
    for (final tone in [c.neutral, c.easy, c.medium, c.hard]) {
      expect(tone.card, theme.colorScheme.surface);
      expect(tone.outline, tone.strong);
    }
    expect(c.heroGradient.toSet(), hasLength(1));
  });
}
