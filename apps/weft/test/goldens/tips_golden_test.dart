import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/tips/discover_page.dart';
import 'package:weft/features/tips/tip_card.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/tips/tip.dart';
import 'package:weft_design/weft_design.dart';

import '../support/attention_scene.dart';
import '../support/golden_harness.dart';

/// Goldens for the tips: every picture on its card, with the marked ones and
/// the star, and the Discover page on a phone, a tablet and a computer.
void main() {
  setUpAll(loadGoldenFonts);

  late AttentionScene scene;
  setUp(() {
    scene = AttentionScene()
      ..settled()
      ..open()
      ..edition = SennitEdition.store
      ..mergeable = true
      ..otherDevice = true;
  });

  Future<void> shoot(WidgetTester tester, String name) async {
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('tips_$name.png'),
    );
  }

  Widget cards() => Scaffold(
    body: SingleChildScrollView(
      child: Column(
        children: [
          for (final tip in Tip.values) TipCard(tip),
          const StarCard(),
        ],
      ),
    ),
  );

  for (final (design, mode) in [
    (WeftDesign.clean, WeftThemeMode.light),
    (WeftDesign.bold, WeftThemeMode.dark),
  ]) {
    testWidgets('every card, ${design.id}, ${mode.name}', (tester) async {
      await scene.pump(
        tester,
        cards(),
        size: const Size(400, 2700),
        design: design,
        mode: mode,
      );
      await shoot(tester, 'cards_${design.id}_${mode.name}');
    });
  }

  for (final (name, size, surface, mode) in [
    ('phone', const Size(400, 860), WeftSurface.touch, WeftThemeMode.light),
    ('tablet', const Size(820, 1180), WeftSurface.touch, WeftThemeMode.light),
    ('mac', const Size(1200, 900), WeftSurface.mac, WeftThemeMode.dark),
  ]) {
    testWidgets('Discover on a $name', (tester) async {
      await scene.pump(
        tester,
        const DiscoverPage(),
        size: size,
        surface: surface,
        mode: mode,
      );
      await shoot(tester, 'discover_$name');
    });
  }
}
