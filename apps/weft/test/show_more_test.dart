/// "Show more": the one way a long explanation is folded.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_mode_picker.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/settings/settings_section.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

const _more = 'It also holds for every other device of yours.';

/// A switch with a folded text under it, and how often either was touched.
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
        SwitchListTile(
          secondary: const Icon(Icons.nightlight_outlined),
          title: const Text('Quiet hours'),
          subtitle: const Text('Every day at the same time.'),
          value: _on,
          onChanged: (v) {
            widget.onChanged?.call();
            setState(() => _on = v);
          },
        ),
        ShowMore(
          _more,
          about: 'Quiet hours',
          start: ShowMore.besideIcon(context),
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

  testWidgets('unfolds in place and folds again, and leaves the switch alone', (
    tester,
  ) async {
    var flipped = 0;
    await pumpWeft(tester, _Scene(onChanged: () => flipped++), size: phone);
    expect(find.text(_more), findsNothing);

    await tester.tap(find.text(en.showMore));
    await tester.pumpAndSettle();
    expect(find.text(_more), findsOneWidget);
    expect(find.text(en.showMore), findsNothing);
    // Between the row and what folds it again.
    expect(
      tester.getRect(find.text(_more)).top,
      greaterThan(
        tester.getRect(find.text('Every day at the same time.')).bottom,
      ),
    );
    expect(
      tester.getRect(find.text(en.showLess)).top,
      greaterThanOrEqualTo(tester.getRect(find.text(_more)).bottom),
    );

    await tester.tap(find.text(en.showLess));
    await tester.pumpAndSettle();
    expect(find.text(_more), findsNothing);
    expect(flipped, 0);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    // And the row itself still works.
    await tester.tap(find.text('Quiet hours'));
    await tester.pumpAndSettle();
    expect(flipped, 1);
    expect(find.text(_more), findsNothing);
  });

  testWidgets('the keyboard reaches it and does not flip the switch', (
    tester,
  ) async {
    var flipped = 0;
    await pumpWeft(tester, _Scene(onChanged: () => flipped++), size: phone);
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.enter);
    expect(find.text(_more), findsOneWidget);
    // The focus stays on the button, so the same key folds it again.
    await press(LogicalKeyboardKey.space);
    expect(find.text(_more), findsNothing);
    expect(flipped, 0);
  });

  testWidgets('a screen reader hears what it is about, and folded or not', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWeft(tester, const _Scene(), size: phone);

    final button = find.bySemanticsLabel(en.showMoreAbout('Quiet hours'));
    expect(
      tester.getSemantics(button),
      isSemantics(
        isButton: true,
        hasTapAction: true,
        isFocusable: true,
        hasExpandedState: true,
        isExpanded: false,
      ),
    );
    // A node of its own beside the switch, not a part of it.
    expect(
      tester.getSemantics(find.byType(SwitchListTile)).label,
      isNot(contains(en.showMore)),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    tester.semantics.tap(
      find.semantics.byLabel(en.showMoreAbout('Quiet hours')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(en.showLessAbout('Quiet hours')),
      ),
      isSemantics(hasExpandedState: true, isExpanded: true),
    );
    expect(find.bySemanticsLabel(_more), findsOneWidget);
    handle.dispose();
  });

  testWidgets('stays unfolded while the list scrolls past it', (tester) async {
    await pumpWeft(tester, const _Scene(below: 60), size: phone);
    await tester.tap(find.text(en.showMore));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text(_more).hitTestable(), findsNothing);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.text(_more), findsOneWidget);
  });

  testWidgets('lines up with the words of the row, from right to left too', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pumpWeft(
        tester,
        const _Scene(),
        size: phone,
        variant: WeftGoldenVariant(name: 'direction', locale: locale),
      );
      final l10n = lookupAppL10n(locale);
      final title = tester.getRect(find.text('Quiet hours'));
      final button = tester.getRect(find.text(l10n.showMore));
      if (locale.languageCode == 'ar') {
        expect(button.right, moreOrLessEquals(title.right, epsilon: 1));
      } else {
        expect(button.left, moreOrLessEquals(title.left, epsilon: 1));
      }
    }
  });

  for (final surface in WeftSurface.values) {
    testWidgets('starts where the words behind an icon do, ${surface.name}', (
      tester,
    ) async {
      await pumpWeft(tester, const _Scene(), size: phone, surface: surface);
      expect(
        tester.getRect(find.text(en.showMore)).left,
        moreOrLessEquals(
          tester.getRect(find.text('Quiet hours')).left,
          epsilon: 1,
        ),
      );
    });
  }

  for (final surface in WeftSurface.values) {
    testWidgets('starts where the words behind a radio do, ${surface.name}', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const Scaffold(body: CompanionModePicker()),
        size: phone,
        surface: surface,
      );
      expect(
        tester.getRect(find.text(en.showMore)).left,
        moreOrLessEquals(
          tester.getRect(find.text(en.companionModeAsk)).left,
          epsilon: 1,
        ),
      );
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
              children: const [
                PrivacyNotice(message: 'Goes to your server.', more: _more),
                SettingsSectionHeader(
                  title: 'Networks',
                  subtitle: 'Never previewed.',
                  more: _more,
                ),
                ListTile(title: Text('Row')),
                ShowMore(_more, about: 'Row', start: ShowMore.inRow),
              ],
            ),
          ),
          size: const Size(360, 1800),
          design: design,
          mode: mode,
          variant: const WeftGoldenVariant(name: 'large', textScale: 2),
        );
        expect(find.text('Goes to your server.'), findsOneWidget);
        for (var i = 0; i < 3; i++) {
          await tester.tap(find.text(en.showMore).first);
          await tester.pumpAndSettle();
        }
        expect(find.text(_more), findsNWidgets(3));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      });
    }
  }
}
