import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/inbox_shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

/// An arrangement without the rail: chips for the networks and the floating
/// bar. Stands in for a design's own until one ships.
class _TabsLayout extends InboxLayout {
  const _TabsLayout();

  @override
  bool get rail => false;

  @override
  HomeBar get bar =>
      const HomeBar(id: 'test', places: [kChatsTab, 'calendar', 'todo']);

  @override
  List<Widget> above(BuildContext context, InboxParts parts) => [
    parts.header,
    parts.status,
    parts.networks,
    parts.filters,
    parts.requests,
    parts.threads,
    parts.companion,
  ];
}

void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [inboxLayoutProvider.overrideWithValue(const _TabsLayout())],
        child: const InboxShell(),
      ),
      size: size,
      stores: stores,
      variant: variant,
    );
  }

  Finder tab(String label) => find.descendant(
    of: find.byType(WeftNavBar).last,
    matching: find.text(label),
  );

  testWidgets('the bar takes the place of the rail and the button', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(NetworkRail), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byType(InboxNetworkChips), findsOneWidget);
    expect(find.bySemanticsLabel('New chat'), findsOneWidget);
  });

  testWidgets('a tab opens beside the chats, and Back returns to them', (
    tester,
  ) async {
    await pump(tester);
    final list = find.byType(CustomScrollView).first;
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    final offset = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position
        .pixels;

    await tester.tap(tab('To-dos'));
    await tester.pumpAndSettle();
    expect(find.byType(TodoScreen), findsOneWidget);
    // A place of its own, not a page on top of one.
    expect(find.byType(BackButton), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TodoScreen), findsNothing);
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position
          .pixels,
      offset,
    );
  });

  testWidgets('a chip narrows the list to its network', (tester) async {
    await pump(tester);
    final before = find.text('Konrad Majewski');
    expect(before, findsOneWidget);
    await tester.tap(find.textContaining('Signal').first);
    await tester.pumpAndSettle();
    expect(before, findsNothing);
  });

  for (final size in [const Size(320, 640), const Size(1200, 800)]) {
    for (final variant in weftAccessibilityVariants) {
      testWidgets('fits ${size.width} wide, ${variant.name}', (tester) async {
        await pump(tester, size: size, variant: variant);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
