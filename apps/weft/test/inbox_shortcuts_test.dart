import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'package:weft/app/inbox_shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/inbox_shortcut_bar.dart';
import 'package:weft/features/settings/main_screen_settings_screen.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

/// The chat list's header as the user arranged it: which shortcut icons sit
/// beside the title, in which order, what the title says — and the "More"
/// menu that takes whatever the row has no room for.
void main() {
  setUpAll(loadGoldenFonts);

  Finder shortcut(InboxShortcut s) =>
      find.byKey(ValueKey('inbox-shortcut-${s.id}'));

  Future<void> openMore(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
  }

  group('the header', () {
    testWidgets('shows the default shortcuts beside the usual title', (
      tester,
    ) async {
      await pumpWeft(tester, const InboxShell(), stores: WeftStores.inMemory());

      expect(find.text('Good afternoon'), findsOneWidget);
      for (final s in kDefaultInboxShortcuts) {
        expect(shortcut(s), findsOneWidget, reason: s.id);
      }
      // Named for a screen reader and a hover, like every icon button.
      expect(find.byTooltip('To-do list'), findsOneWidget);
      expect(find.byTooltip('Calendar'), findsOneWidget);
      expect(find.byTooltip('Appearance'), findsOneWidget);

      // A pinned door is not listed twice; the rest of the menu is intact.
      await openMore(tester);
      expect(find.text('Select conversations'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('To-do list'), findsNothing);
    });

    testWidgets('a shortcut opens its screen', (tester) async {
      await pumpWeft(tester, const InboxShell(), stores: WeftStores.inMemory());

      await tester.tap(shortcut(InboxShortcut.todo));
      await tester.pumpAndSettle();
      expect(find.byType(TodoScreen), findsOneWidget);
    });

    testWidgets('a pinned to-do list counts what is open on its icon', (
      tester,
    ) async {
      await pumpWeft(tester, const InboxShell(), stores: WeftStores.inMemory());
      final container = ProviderScope.containerOf(
        tester.element(find.byType(InboxShell)),
      );

      final item = container.read(todoListProvider.notifier).add('Buy milk')!;
      await tester.pump();
      expect(find.byTooltip('To-do list, 1 pending'), findsOneWidget);
      container.read(todoListProvider.notifier).setDone(item.id, done: true);
      await tester.pump();
      expect(find.byTooltip('To-do list'), findsOneWidget);
    });

    testWidgets('follows the order the user chose', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings.setJson(WeftSettings.inboxShortcuts, {
        'ids': ['settings', 'search', 'todo'],
      });
      await pumpWeft(tester, const InboxShell(), stores: stores);

      final xs = [
        for (final s in [
          InboxShortcut.settings,
          InboxShortcut.search,
          InboxShortcut.todo,
        ])
          tester.getCenter(shortcut(s)).dx,
      ];
      expect(xs, orderedEquals([...xs]..sort()));
      expect(shortcut(InboxShortcut.appearance), findsNothing);

      // Unpinned now, so the palette is a menu entry like any other door.
      await openMore(tester);
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Settings'), findsNothing);
    });

    testWidgets('mirrors under a right-to-left language', (tester) async {
      await pumpWeft(
        tester,
        const InboxShell(),
        size: const Size(430, 900),
        stores: WeftStores.inMemory(),
        variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      );

      expect(tester.takeException(), isNull);
      final title = tester.getCenter(find.text('طاب يومك')).dx;
      final more = tester.getCenter(find.byTooltip('المزيد')).dx;
      expect(more, lessThan(title));
    });

    testWidgets('a narrow phone sends what does not fit into More', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      final all = InboxShortcut.values.where(
        (s) => s != InboxShortcut.companion,
      );
      stores.settings.setJson(WeftSettings.inboxShortcuts, {
        'ids': [for (final s in all) s.id],
      });
      await pumpWeft(
        tester,
        const InboxShell(),
        size: const Size(360, 780),
        stores: stores,
      );
      expect(tester.takeException(), isNull);

      final shown = all.where((s) => tester.any(shortcut(s))).toList();
      // Some, from the front of the user's order, and not all of them.
      expect(shown, isNotEmpty);
      expect(shown.length, lessThan(all.length));
      expect(shown, all.take(shown.length).toList());
      expect(find.text('Good afternoon'), findsOneWidget);

      await openMore(tester);
      for (final s in all.skip(shown.length)) {
        if (s == InboxShortcut.archived) {
          expect(find.text('Show archived'), findsOneWidget);
        } else {
          expect(
            find.descendant(
              of: find.byType(WeftMenuItem<String>),
              matching: find.text(_englishLabel[s]!),
            ),
            findsOneWidget,
            reason: s.id,
          );
        }
      }
    });

    testWidgets('a custom title replaces the usual one', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.inboxTitleMode, 'custom')
        ..setString(WeftSettings.inboxTitleText, 'Inbox zero');
      await pumpWeft(tester, const InboxShell(), stores: stores);

      expect(find.text('Inbox zero'), findsOneWidget);
      expect(find.textContaining('Good '), findsNothing);
    });

    testWidgets('"icons only" leaves the title out, and makes room', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.inboxTitleMode, 'hidden')
        ..setJson(WeftSettings.inboxShortcuts, {
          'ids': ['todo', 'calendar', 'search', 'settings', 'saved'],
        });
      await pumpWeft(
        tester,
        const InboxShell(),
        size: const Size(360, 780),
        stores: stores,
      );

      expect(find.textContaining('Good '), findsNothing);
      // At this width the whole title leaves room for one; without it, four.
      expect(shortcut(InboxShortcut.settings), findsOneWidget);
    });
  });

  group('the setting', () {
    Future<WeftStores> pumpSetting(WidgetTester tester) async {
      final stores = WeftStores.inMemory();
      await pumpWeft(
        tester,
        const MainScreenSettingsScreen(),
        size: const Size(430, 1600),
        stores: stores,
      );
      return stores;
    }

    List<InboxShortcut> pinned(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byType(MainScreenSettingsScreen)),
        ).read(inboxShortcutsProvider);

    testWidgets('pins, unpins and resets shortcuts', (tester) async {
      final stores = await pumpSetting(tester);
      expect(pinned(tester), kDefaultInboxShortcuts);

      await tester.tap(find.byTooltip('Add Search'));
      await tester.pumpAndSettle();
      expect(pinned(tester).last, InboxShortcut.search);

      await tester.tap(find.byTooltip('Remove Calendar'));
      await tester.pumpAndSettle();
      expect(pinned(tester), [
        InboxShortcut.appearance,
        InboxShortcut.todo,
        InboxShortcut.search,
      ]);
      // Stored where device sync picks it up.
      expect(stores.settings.getJson(WeftSettings.inboxShortcuts), {
        'ids': ['appearance', 'todo', 'search'],
      });
      expect(SyncPolicy.syncsSetting(WeftSettings.inboxShortcuts), isTrue);

      await tester.tap(
        find.byKey(const ValueKey('main-screen-shortcuts-reset')),
      );
      await tester.pumpAndSettle();
      expect(pinned(tester), kDefaultInboxShortcuts);
    });

    testWidgets('drags a shortcut into a new place', (tester) async {
      await pumpSetting(tester);

      final handle = find.descendant(
        of: find.byKey(const ValueKey('main-screen-pinned-todo')),
        matching: find.byIcon(Icons.drag_handle_rounded),
      );
      final rowHeight = tester
          .getSize(find.byKey(const ValueKey('main-screen-pinned-todo')))
          .height;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(Offset(0, rowHeight * 0.25));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(pinned(tester).indexOf(InboxShortcut.todo), greaterThan(1));
      expect(pinned(tester), containsAll(kDefaultInboxShortcuts));
    });

    testWidgets('a custom title is typed and stored', (tester) async {
      final stores = await pumpSetting(tester);

      await tester.tap(find.text('Your own'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('main-screen-title-field')),
        '  Home  ',
      );
      await tester.pump();
      expect(stores.settings.getString(WeftSettings.inboxTitleMode), 'custom');
      expect(stores.settings.getString(WeftSettings.inboxTitleText), 'Home');
      expect(SyncPolicy.syncsSetting(WeftSettings.inboxTitleText), isTrue);

      await tester.tap(find.text('None, icons only'));
      await tester.pumpAndSettle();
      expect(stores.settings.getString(WeftSettings.inboxTitleMode), 'hidden');
      expect(
        find.byKey(const ValueKey('main-screen-title-field')),
        findsNothing,
      );
    });
  });

  test('stored ids from a newer build and duplicates are skipped', () {
    final stores = WeftStores.inMemory();
    stores.settings.setJson(WeftSettings.inboxShortcuts, {
      'ids': ['todo', 'teleporter', 'todo', 'search', 7],
    });
    final container = ProviderContainer(
      overrides: [storesProvider.overrideWithValue(stores)],
    );
    addTearDown(container.dispose);
    expect(container.read(inboxShortcutsProvider), [
      InboxShortcut.todo,
      InboxShortcut.search,
    ]);
  });

  test('fewer shortcuts fit once the title needs its room', () {
    final withTitle = inboxShortcutsThatFit(
      width: 300,
      count: 10,
      titleWidth: 100,
    );
    final without = inboxShortcutsThatFit(width: 300, count: 10);
    expect(without, greaterThan(withTitle));
    expect(inboxShortcutsThatFit(width: 40, count: 3, titleWidth: 50), 0);
  });

  test('a title keeps its whole width, up to a share of the row', () {
    // "Conversations" on a phone: whole, so one icon fewer.
    expect(
      inboxShortcutsThatFit(width: 290, count: 3, titleWidth: 150),
      lessThan(inboxShortcutsThatFit(width: 290, count: 3, titleWidth: 112)),
    );
    // A very long title does not push every icon out.
    expect(
      inboxShortcutsThatFit(width: 600, count: 10, titleWidth: 2000),
      ((600 - kInboxShortcutExtent - 600 * kInboxTitleMaxShare) /
              kInboxShortcutExtent)
          .floor(),
    );
  });
}

const _englishLabel = {
  InboxShortcut.todo: 'To-do list',
  InboxShortcut.calendar: 'Calendar',
  InboxShortcut.search: 'Search',
  InboxShortcut.appearance: 'Appearance',
  InboxShortcut.settings: 'Settings',
  InboxShortcut.saved: 'Saved messages',
  InboxShortcut.scheduled: 'Scheduled messages',
  InboxShortcut.merge: 'Merged chats',
  InboxShortcut.bridges: 'Messengers',
};
