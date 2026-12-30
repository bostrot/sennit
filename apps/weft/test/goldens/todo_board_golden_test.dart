import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/todo/todo_stats_screen.dart';
import 'package:weft_design/weft_design.dart';

import '../support/board_fixtures.dart';
import '../support/golden_harness.dart';

/// The points and leaderboard page in every design, and the cases that look
/// different: nothing done yet, right to left and large text.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> shoot(WidgetTester tester, String name) => expectLater(
    find.byType(TodoStatsScreen),
    matchesGoldenFile('todo_board_$name.png'),
  );

  for (final design in WeftDesign.values) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      testWidgets('${design.id}, ${mode.name}', (tester) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          people: BoardPeers.few,
          design: design,
          mode: mode,
          size: const Size(390, 2500),
        );
        await shoot(tester, '${design.id}_${mode.name}');
      });
    }
  }

  testWidgets('nothing done yet', (tester) async {
    await pumpBoard(
      tester,
      stores: WeftStores.inMemory(),
      size: const Size(390, 1400),
    );
    await shoot(tester, 'empty');
  });

  testWidgets('right to left, a goal reached', (tester) async {
    await pumpBoard(
      tester,
      stores: boardStores(goal: 10),
      design: WeftDesign.bold,
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      size: const Size(390, 1200),
    );
    await shoot(tester, 'rtl');
  });

  testWidgets('large text', (tester) async {
    await pumpBoard(
      tester,
      stores: boardStores(share: true),
      people: BoardPeers.few,
      design: WeftDesign.clean,
      variant: const WeftGoldenVariant(name: 'large_text', textScale: 2),
      size: const Size(390, 2200),
    );
    await shoot(tester, 'large_text');
  });
}
