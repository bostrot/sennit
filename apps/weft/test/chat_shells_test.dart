import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

/// A chat between a bar and a composer that float: the messages go under
/// them, nothing in the bar is lost, and a change of design keeps what the
/// reader was doing.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> chat(WidgetTester tester, WeftDesign design) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      const ChatView(chatId: 'merged:anna'),
      size: const Size(390, 700),
      design: design,
      stores: stores,
      settle: false,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('messages scroll under the bar, the last one stays clear', (
    tester,
  ) async {
    await chat(tester, WeftDesign.clean);
    final last = find.text('Got it, thanks for switching.');
    expect(
      tester.getBottomLeft(last).dy,
      lessThan(tester.getTopLeft(find.byType(TextField).last).dy),
    );
    final list = tester.getRect(
      find.ancestor(of: last, matching: find.byType(Scrollable)).first,
    );
    expect(list.top, 0);
    expect(list.bottom, 700);
  });

  testWidgets('the bar\'s menu holds what the bar has no room for', (
    tester,
  ) async {
    await chat(tester, WeftDesign.clean);
    await tester.tap(find.byTooltip('More').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Search'), findsWidgets);
    expect(find.textContaining('Mute'), findsWidgets);
  });

  testWidgets('switching the design keeps the draft and the place', (
    tester,
  ) async {
    await chat(tester, WeftDesign.current);
    final field = find.byType(TextField).last;
    await tester.enterText(field, 'Half a sentence');
    final list = find
        .ancestor(
          of: find.text('Got it, thanks for switching.'),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(list).position;
    position.jumpTo(80);
    await tester.pump(const Duration(seconds: 1));

    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ChatView)),
    );
    for (final design in [WeftDesign.clean, WeftDesign.current]) {
      scope.read(appearanceProvider.notifier).setDesign(design);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(find.text('Half a sentence'), findsOneWidget, reason: design.id);
      expect(position.pixels, 80, reason: design.id);
    }
  });
}
