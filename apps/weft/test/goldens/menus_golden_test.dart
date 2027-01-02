import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';

/// The shared menu in each design: the sheet a phone gets for a long one, and
/// the popup for a short one. What it does is in weft_design's menu_test.dart.
void main() {
  setUpAll(loadGoldenFonts);

  List<WeftMenuGroup<int>> groups({required bool long}) => [
    [
      const WeftMenuEntry(
        value: 0,
        icon: Icons.done_all_rounded,
        label: 'Mark all as read',
      ),
      const WeftMenuEntry(
        value: 1,
        icon: Icons.archive_outlined,
        label: 'Show archived',
        count: 2,
      ),
    ],
    if (long)
      [
        const WeftMenuEntry(
          value: 2,
          icon: Icons.checklist_rounded,
          label: 'To-do list',
          selected: true,
        ),
        const WeftMenuEntry(
          value: 3,
          icon: Icons.calendar_today_outlined,
          label: 'Calendar',
        ),
        const WeftMenuEntry(
          value: 4,
          icon: Icons.hub_outlined,
          label: 'Messengers',
          count: 1,
          urgent: true,
        ),
        const WeftMenuEntry(
          value: 5,
          icon: Icons.translate_rounded,
          label: 'Not now',
          enabled: false,
        ),
      ],
    [
      const WeftMenuEntry(
        value: 6,
        icon: Icons.delete_outline_rounded,
        label: 'Delete',
        destructive: true,
      ),
    ],
  ];

  for (final design in WeftDesign.values) {
    for (final long in [true, false]) {
      final mode = long ? WeftThemeMode.light : WeftThemeMode.dark;
      final name = '${design.id}_${long ? 'sheet' : 'popup'}';
      testWidgets(name, (tester) async {
        await pumpWeft(
          tester,
          Scaffold(
            body: Align(
              alignment: AlignmentDirectional.topEnd,
              child: WeftMenuButton<int>(groups: (_) => groups(long: long)),
            ),
          ),
          size: const Size(390, 520),
          mode: mode,
          design: design,
        );
        await tester.tap(find.byType(WeftMenuButton<int>));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('menu_$name.png'),
        );
      });
    }
  }
}
