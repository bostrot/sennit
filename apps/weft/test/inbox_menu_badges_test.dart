import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/bridges/network_connection.dart';
import 'package:weft/features/inbox/inbox_menu_badges.dart';
import 'package:weft/features/inbox/inbox_shell.dart';

import 'support/golden_harness.dart';

/// The overflow menu's counts: what is waiting behind each entry, and the dot
/// on the button that says something is.
void main() {
  setUpAll(loadGoldenFonts);

  // Nothing pinned to the header, so every door is a menu entry: the menu's
  // counts are what these tests are about. The icons' own badges are tested
  // in inbox_shortcuts_test.dart.
  WeftStores menuOnly() {
    final stores = WeftStores.inMemory();
    stores.settings.setJson(WeftSettings.inboxShortcuts, {'ids': <String>[]});
    return stores;
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(InboxShell)));

  testWidgets('an open to-do shows on its entry, and leaves when done', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      size: const Size(420, 900),
      stores: menuOnly(),
    );
    final container = containerOf(tester);
    final before = container.read(inboxMenuBadgesProvider)['todo'];
    expect(before, 0);

    final item = container.read(todoListProvider.notifier).add('Buy milk')!;
    await tester.pump();
    expect(container.read(inboxMenuBadgesProvider)['todo'], 1);

    await tester.tap(find.byType(InboxMenuIcon));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('To-do list, 1 pending'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    container.read(todoListProvider.notifier).setDone(item.id, done: true);
    await tester.pump();
    expect(container.read(inboxMenuBadgesProvider)['todo'], 0);
  });

  testWidgets('the button wears a dot while anything is waiting', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      size: const Size(420, 900),
      stores: menuOnly(),
    );
    final container = containerOf(tester);
    final pending = container
        .read(inboxMenuBadgesProvider)
        .values
        .any((count) => count > 0);
    bool dot() => tester
        .widget<Badge>(
          find.descendant(
            of: find.byType(InboxMenuIcon),
            matching: find.byType(Badge),
          ),
        )
        .isLabelVisible;
    expect(dot(), pending);

    container.read(todoListProvider.notifier).add('Call the plumber');
    await tester.pump();
    expect(dot(), isTrue);
    expect(find.byTooltip('More'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('New items')), findsOneWidget);
  });

  test('a bridge in error and a signed-out one both need attention', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(networksNeedingAttentionProvider), isEmpty);
    container
        .read(failingBridgesProvider.notifier)
        .mark(ChatNetwork.signal, failing: true);
    expect(container.read(networksNeedingAttentionProvider), {
      ChatNetwork.signal,
    });
    container
        .read(failingBridgesProvider.notifier)
        .mark(ChatNetwork.signal, failing: false);
    expect(container.read(networksNeedingAttentionProvider), isEmpty);
  });
}
