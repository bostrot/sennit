import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// The header card's ink and the tinted cards, in every design: colours that
/// depend on a hue someone else chose, so the ratio is asked, not assumed.
void main() {
  const accents = [
    WeftTheme.defaultSeed,
    Color(0xFFFFEB3B),
    Color(0xFF9E9E9E),
    Color(0xFF0D0D0D),
    Color(0xFFE8590C),
  ];

  Future<void> everywhere(
    WidgetTester tester,
    void Function(BuildContext context, String where) check,
  ) async {
    for (final design in WeftDesign.values) {
      for (final accent in accents) {
        for (final (brightness, amoled, contrast) in [
          (Brightness.light, false, false),
          (Brightness.dark, false, false),
          (Brightness.dark, true, false),
          (Brightness.light, false, true),
          (Brightness.dark, false, true),
        ]) {
          await tester.pumpWidget(
            Theme(
              data: WeftTheme.build(
                seed: accent,
                brightness: brightness,
                amoled: amoled,
                highContrast: contrast,
                design: design,
              ),
              child: MediaQuery(
                data: MediaQueryData(highContrast: contrast),
                child: Builder(
                  builder: (context) {
                    check(
                      context,
                      '${design.id} $accent $brightness '
                      'amoled $amoled high contrast $contrast',
                    );
                    return const SizedBox();
                  },
                ),
              ),
            ),
          );
        }
      }
    }
  }

  testWidgets('the ink holds on the card and on what is set into it', (
    tester,
  ) async {
    await everywhere(tester, (context, where) {
      final hero = WeftHeroCard.inkOf(context);
      final fills = context.design.hero.form == WeftHeroForm.card
          ? context.todoColors.heroGradient
          : [context.colors.surface];
      for (final fill in fills) {
        for (final (ink, on) in [
          (hero.ink, fill),
          (hero.ink, WeftContrast.flatten(hero.field, fill)),
          (hero.onChosen, hero.chosen),
        ]) {
          expect(
            WeftContrast.ratio(ink, on),
            greaterThanOrEqualTo(WeftContrast.bodyText),
            reason: where,
          );
        }
      }
    });
  });

  testWidgets('every word holds on a card of any colour', (tester) async {
    await everywhere(tester, (context, where) {
      for (final hue in const [
        Color(0xFFFFFF00),
        Color(0xFF000000),
        Color(0xFFFFFFFF),
        Color(0xFF283593),
        Color(0xFFC2185B),
        Color(0xFF808080),
      ]) {
        final tone = cardTone(context, hue);
        for (final ink in [tone.ink, tone.mutedInk, tone.strong]) {
          expect(
            WeftContrast.ratio(ink, tone.card),
            greaterThanOrEqualTo(WeftContrast.bodyText),
            reason: '$hue $where',
          );
        }
      }
    });
  });
}
