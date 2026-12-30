import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

/// What a design changes about the messages of a merged conversation, and
/// what it must not: a screen reader hears the same in all of them.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pump(WidgetTester tester, WeftDesign design) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpWeft(
      tester,
      const ChatView(chatId: 'merged:anna'),
      size: const Size(390, 1600),
      design: design,
      stores: stores,
      settle: false,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  final caption = find.descendant(
    of: find.byType(WeftMessageFrame),
    matching: find.text('WhatsApp'),
  );

  testWidgets('the network is named once, where the design says', (
    tester,
  ) async {
    for (final design in WeftDesign.values) {
      await pump(tester, design);
      final mark = design.spec.tokens.message.networkMark;
      expect(
        caption,
        mark == WeftNetworkMark.bubble ? findsWidgets : findsNothing,
        reason: design.id,
      );
      expect(
        find.byType(NetworkChangeLine),
        mark == WeftNetworkMark.change ? findsWidgets : findsNothing,
        reason: design.id,
      );
    }
  });

  testWidgets('a line stands only where the network changes', (tester) async {
    await pump(tester, WeftDesign.clean);
    final lines = [
      for (final line in tester.widgetList<NetworkChangeLine>(
        find.byType(NetworkChangeLine),
      ))
        line.network,
    ];
    for (var i = 1; i < lines.length; i++) {
      expect(lines[i], isNot(lines[i - 1]));
    }
  });

  testWidgets('a bubble says its sender and network in every design', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    for (final design in WeftDesign.values) {
      await pump(tester, design);
      expect(
        find.bySemanticsLabel(RegExp('Anna Maven.*WhatsApp')),
        findsWidgets,
        reason: design.id,
      );
    }
    semantics.dispose();
  });
}
