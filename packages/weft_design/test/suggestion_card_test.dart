import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

void main() {
  Future<({List<String> taps})> pump(
    WidgetTester tester, {
    required WeftSuggestionForm form,
    bool small = false,
    bool highContrast = false,
    double scale = 1,
    Brightness brightness = Brightness.light,
    TextDirection direction = TextDirection.ltr,
    WeftDesign design = WeftDesign.bold,
  }) async {
    final taps = <String>[];
    final theme = WeftTheme.build(
      brightness: brightness,
      design: design,
      highContrast: highContrast,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          extensions: [
            ...theme.extensions.values,
            theme.extension<WeftDesignTokens>()!.copyWith(
              suggestion: WeftSuggestionStyle(form: form),
            ),
          ],
        ),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(320, 700),
            textScaler: TextScaler.linear(scale),
            highContrast: highContrast,
          ),
          child: Directionality(
            textDirection: direction,
            child: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 320,
                  child: WeftSuggestionCard(
                    icon: Icons.event_rounded,
                    strip: 'Thu, 15:00 · Add to calendar',
                    caption: 'Found in this chat',
                    when: 'Thu, 15:00',
                    title: 'Meet Anna at the station',
                    actionLabel: 'Add to calendar',
                    shortActionLabel: 'Add',
                    dismissLabel: 'Not now',
                    onAction: () => taps.add('add'),
                    onDismiss: () => taps.add('dismiss'),
                    small: small,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // The app's theme fades from the last scene's.
    await tester.pumpAndSettle();
    return (taps: taps);
  }

  testWidgets('the strip is one chip', (tester) async {
    final r = await pump(tester, form: WeftSuggestionForm.strip);
    expect(find.text('Meet Anna at the station'), findsNothing);
    await tester.tap(find.byType(ActionChip));
    expect(r.taps, ['add']);
  });

  testWidgets('both cards offer and can be put away', (tester) async {
    final semantics = tester.ensureSemantics();
    for (final (form, close) in [
      (WeftSuggestionForm.gradient, find.byTooltip('Not now')),
      (WeftSuggestionForm.large, find.text('Not now')),
    ]) {
      final r = await pump(tester, form: form);
      expect(find.textContaining('Meet Anna'), findsOneWidget);
      expect(find.text('Found in this chat'), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      await tester.tap(close);
      expect(r.taps, ['add', 'dismiss'], reason: '$form');
      expect(
        find.bySemanticsLabel('Add to calendar'),
        findsOneWidget,
        reason: '$form',
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    }
    semantics.dispose();
  });

  testWidgets('put away, a card is the strip', (tester) async {
    for (final form in WeftSuggestionForm.values) {
      await pump(tester, form: form, small: true);
      expect(find.byType(ActionChip), findsOneWidget, reason: '$form');
      expect(find.text('Found in this chat'), findsNothing, reason: '$form');
    }
  });

  testWidgets('fits and reads in large text, from the right, in contrast', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    for (final form in WeftSuggestionForm.values) {
      for (final brightness in Brightness.values) {
        for (final highContrast in [false, true]) {
          await pump(
            tester,
            form: form,
            scale: 2,
            brightness: brightness,
            highContrast: highContrast,
            direction: TextDirection.rtl,
          );
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      }
    }
    semantics.dispose();
  });

  testWidgets('every loud card is readable, whatever the accent', (
    tester,
  ) async {
    for (final seed in [
      WeftTheme.defaultSeed,
      const Color(0xFFE8590C),
      const Color(0xFF0CA678),
      const Color(0xFF808080),
      const Color(0xFFFFE600),
    ]) {
      for (final design in WeftDesign.values) {
        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            Theme(
              data: WeftTheme.build(
                seed: seed,
                design: design,
                brightness: brightness,
              ),
              child: Builder(
                builder: (context) {
                  for (var i = 0; i < 6; i++) {
                    final tone = loudTone(context, i);
                    for (final (ink, on) in [
                      (tone.ink, tone.card),
                      (tone.mutedInk, tone.card),
                      (tone.onStrong, tone.strong),
                    ]) {
                      expect(
                        WeftContrast.ratio(ink, on),
                        greaterThanOrEqualTo(4.5),
                        reason: '${design.id} $seed $i',
                      );
                    }
                  }
                  return const SizedBox();
                },
              ),
            ),
          );
        }
      }
    }
  });
}
