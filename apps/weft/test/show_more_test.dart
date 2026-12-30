/// "More": the one way a long explanation is folded.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/settings/settings_section.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

const _line = 'Every day at the same time';
const _more = 'It also holds for every other device of yours.';

/// The word at the end of a line, with its arrow.
Finder _button(String word) => find.text('$word\uFFFC');

/// The line itself, without the word behind it.
Finder _words(String text) => find.text('$text \uFFFC');

/// A switch with a folded text in its line, and how often it was flipped.
class _Scene extends StatefulWidget {
  const _Scene({this.onChanged, this.below = 0});

  final VoidCallback? onChanged;

  /// Rows after it, to scroll it away.
  final int below;

  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> {
  bool _on = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SettingsList(
      children: [
        const SettingsGroupTitle('Group'),
        MoreTile(
          leading: const Icon(Icons.nightlight_outlined),
          title: const Text('Quiet hours'),
          text: _line,
          more: _more,
          value: _on,
          onChanged: (v) {
            widget.onChanged?.call();
            setState(() => _on = v);
          },
        ),
        for (var i = 0; i < widget.below; i++) ...[
          SettingsGroupTitle('Group $i'),
          ListTile(title: Text('Row $i')),
        ],
      ],
    ),
  );
}

void main() {
  setUpAll(loadGoldenFonts);

  final en = lookupAppL10n(const Locale('en'));
  const phone = Size(360, 780);

  testWidgets('goes on after the line and folds again, and leaves the switch '
      'alone', (tester) async {
    var flipped = 0;
    await pumpWeft(tester, _Scene(onChanged: () => flipped++), size: phone);
    expect(_words(_line), findsOneWidget);
    expect(find.textContaining(_more), findsNothing);

    await tester.tap(_button(en.showMore));
    await tester.pumpAndSettle();
    // One paragraph, so one size; the full stop comes with it.
    expect(_words('$_line. $_more'), findsOneWidget);
    expect(_button(en.showMore), findsNothing);

    // The words are the button too, not only the one at their end.
    final words = tester.getRect(_words('$_line. $_more'));
    await tester.tapAt(words.topLeft + const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.textContaining(_more), findsNothing);
    expect(flipped, 0);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    // And the row and its switch still work.
    await tester.tap(find.text('Quiet hours'));
    await tester.pumpAndSettle();
    expect(flipped, 1);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(flipped, 2);
    expect(find.textContaining(_more), findsNothing);
  });

  testWidgets('the keyboard reaches both, one after the other', (tester) async {
    var flipped = 0;
    await pumpWeft(tester, _Scene(onChanged: () => flipped++), size: phone);
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.enter);
    expect(flipped, 1);
    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.enter);
    expect(find.textContaining(_more), findsOneWidget);
    // The focus stays on the button, so the same key folds it again.
    await press(LogicalKeyboardKey.space);
    expect(find.textContaining(_more), findsNothing);
    expect(flipped, 1);
  });

  testWidgets('a screen reader hears a switch, and a line folded or not', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWeft(tester, const _Scene(), size: phone);

    expect(
      tester.getSemantics(find.bySemanticsLabel('$_line ${en.showMore}')),
      isSemantics(
        isButton: true,
        hasTapAction: true,
        isFocusable: true,
        hasExpandedState: true,
        isExpanded: false,
      ),
    );
    final row = find.semantics.byLabel('Quiet hours');
    expect(
      row.evaluate().single,
      isSemantics(
        label: 'Quiet hours',
        // Whoever lands on the switch hears what it does.
        hint: _line,
        hasToggledState: true,
        isToggled: false,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    tester.semantics.tap(find.semantics.byLabel('$_line ${en.showMore}'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(
        find.bySemanticsLabel('$_line. $_more ${en.showLess}'),
      ),
      isSemantics(hasExpandedState: true, isExpanded: true),
    );
    tester.semantics.tap(row);
    await tester.pumpAndSettle();
    expect(row.evaluate().single, isSemantics(isToggled: true));
    handle.dispose();
  });

  testWidgets('a warning of its own takes the place of the line', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWeft(
      tester,
      Scaffold(
        body: MoreTile(
          title: const PrivacyGatedTitle(title: 'Row', warning: 'Costs you.'),
          text: _line,
          more: _more,
          value: false,
          onChanged: (_) {},
        ),
      ),
      size: phone,
    );
    expect(
      find.semantics.byLabel('Row').evaluate().single,
      isSemantics(hint: 'Costs you.', hasToggledState: true),
    );
    handle.dispose();
  });

  testWidgets('unfolds with animations switched off', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpWeft(
      tester,
      Scaffold(
        body: Column(children: [ShortText(_line, more: _more * 4)]),
      ),
      size: phone,
    );
    final folded = tester.getSize(find.byType(ShortText)).height;
    await tester.tap(_button(en.showMore));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ShortText)).height, greaterThan(folded));
    await tester.tap(_button(en.showLess));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ShortText)).height, folded);
  });

  testWidgets('a section does not take over what the one above unfolded', (
    tester,
  ) async {
    Widget page({required bool first}) => Scaffold(
      body: Column(
        children: [
          if (first)
            const SettingsSectionHeader(
              title: 'First',
              subtitle: _line,
              more: _more,
            ),
          const SettingsSectionHeader(
            title: 'Second',
            subtitle: 'Never previewed.',
            more: 'Folded away.',
          ),
        ],
      ),
    );
    await pumpWeft(tester, page(first: true), size: phone);
    await tester.tap(_button(en.showMore).first);
    await tester.pumpAndSettle();
    expect(find.textContaining(_more), findsOneWidget);
    await pumpWeft(tester, page(first: false), size: phone);
    expect(find.text('First'), findsNothing);
    expect(find.textContaining('Folded away.'), findsNothing);
  });

  testWidgets('stays unfolded while the list scrolls past it', (tester) async {
    await pumpWeft(tester, const _Scene(below: 60), size: phone);
    await tester.tap(_button(en.showMore));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.textContaining(_more).hitTestable(), findsNothing);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.textContaining(_more), findsOneWidget);
  });

  testWidgets('stands at the end of the line, from right to left too', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pumpWeft(
        tester,
        const Scaffold(body: ShortText('Short', more: _more)),
        size: phone,
        variant: WeftGoldenVariant(name: 'direction', locale: locale),
      );
      final l10n = lookupAppL10n(locale);
      final line = tester.getRect(_words('Short'));
      final button = tester.getRect(_button(l10n.showMore));
      expect(button.center.dy, closeTo(line.center.dy, 3));
      if (locale.languageCode == 'ar') {
        expect(button.left, closeTo(line.left, 1));
      } else {
        expect(button.right, closeTo(line.right, 1));
      }
    }
  });

  for (final surface in WeftSurface.values) {
    testWidgets('looks like a switch row without it, ${surface.name}', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        Scaffold(
          body: SettingsList(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.nightlight_outlined),
                title: const Text('Plain'),
                subtitle: const Text(_line),
                value: true,
                onChanged: (_) {},
              ),
              MoreTile(
                leading: const Icon(Icons.nightlight_outlined),
                title: const Text('Folded'),
                text: _line,
                more: _more,
                value: true,
                onChanged: (_) {},
              ),
            ],
          ),
        ),
        size: phone,
        surface: surface,
      );
      expect(
        tester.getRect(find.text('Folded')).left,
        closeTo(tester.getRect(find.text('Plain')).left, 1),
      );
      final switches = find.byType(Switch);
      expect(
        tester.getRect(switches.last).center.dx,
        closeTo(tester.getRect(switches.first).center.dx, 1),
      );
      TextStyle style(Finder text) =>
          tester.renderObject<RenderParagraph>(text).text.style!;
      final plain = style(
        find.descendant(of: find.text(_line), matching: find.byType(RichText)),
      );
      final folded = style(
        find
            .descendant(of: _words(_line), matching: find.byType(RichText))
            .first,
      );
      expect(folded.fontSize, plain.fontSize);
      expect(folded.color, plain.color);
    });
  }

  for (final design in WeftDesign.values) {
    for (final mode in const [WeftThemeMode.light, WeftThemeMode.dark]) {
      testWidgets('readable at 200 % text in ${design.name}, ${mode.name}', (
        tester,
      ) async {
        await pumpWeft(
          tester,
          Scaffold(
            body: SettingsList(
              padding: const EdgeInsets.all(WeftSpace.lg),
              children: [
                const PrivacyNotice(
                  message: 'Goes to your server.',
                  more: _more,
                ),
                const SettingsSectionHeader(
                  title: 'Networks',
                  subtitle: 'Never previewed.',
                  more: _more,
                ),
                MoreTile(
                  title: const Text('Row'),
                  text: _line,
                  more: _more,
                  value: true,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
          size: const Size(360, 2400),
          design: design,
          mode: mode,
          variant: const WeftGoldenVariant(name: 'large', textScale: 2),
        );
        expect(_words('Goes to your server.'), findsOneWidget);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        for (var i = 0; i < 3; i++) {
          await tester.tap(_button(en.showMore).first);
          await tester.pumpAndSettle();
        }
        expect(find.textContaining(_more), findsNWidgets(3));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      });
    }
  }
}
