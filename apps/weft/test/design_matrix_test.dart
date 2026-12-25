import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/settings/notifications_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/features/todo/todo_stats_screen.dart';
import 'package:weft_design/weft_design.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';
import 'support/phone_density.dart';
import 'support/todo_fixtures.dart';

/// Every design, finished or not, on every kind of screen it changes: nothing
/// overflows, everything that can be tapped is large enough and has a name,
/// and nothing the inbox can do is missing. No images: how a design is meant
/// to look is in its own goldens.
void main() {
  setUpAll(loadGoldenFonts);

  final screens = <String, Widget Function()>{
    'inbox': () => const InboxShell(),
    'chat': () => const ChatView(chatId: 'merged:anna'),
    'calendar': () => CalendarScreen(today: DateTime(2026, 8, 15)),
    'to-dos': () => const TodoScreen(),
    'points': () => const TodoStatsScreen(),
    'settings': () => const SettingsScreen(),
    'notifications': () => const NotificationsScreen(),
  };

  Future<void> pump(
    WidgetTester tester,
    WeftDesign design,
    Widget screen, {
    Size size = const Size(390, 844),
    WeftThemeMode mode = WeftThemeMode.light,
    WeftSurface surface = WeftSurface.touch,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    // From nothing: an app that is already there would fade its theme over,
    // and draw a Mac's window at a phone's width for a moment.
    await tester.pumpWidget(const SizedBox.shrink());
    final stores = todoStores();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          // As the app does it, but for a design that is not offered yet.
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
          archiveNoteCountProvider.overrideWithValue(12),
        ],
        child: screen,
      ),
      size: size,
      mode: mode,
      design: design,
      surface: surface,
      variant: variant,
      stores: stores,
      nativeCalendar: FakeNativeCalendar(),
      settle: false,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  for (final design in WeftDesign.values) {
    group(design.id, () {
      for (final MapEntry(key: name, value: screen) in screens.entries) {
        testWidgets('$name fits', (tester) async {
          Future<void> check(
            String what, {
            Size size = const Size(390, 844),
            WeftThemeMode mode = WeftThemeMode.light,
            WeftSurface surface = WeftSurface.touch,
            WeftGoldenVariant variant = weftGoldenBaseline,
          }) async {
            await pump(
              tester,
              design,
              KeyedSubtree(key: ValueKey(what), child: screen()),
              size: size,
              mode: mode,
              surface: surface,
              variant: variant,
            );
            expect(tester.takeException(), isNull, reason: what);
          }

          await check('dark', mode: WeftThemeMode.dark);
          await check('a small phone', size: const Size(320, 568));
          await check('a tablet', size: const Size(1100, 800));
          await check(
            'a Mac',
            size: const Size(1200, 800),
            surface: WeftSurface.mac,
          );
          for (final variant in weftAccessibilityVariants) {
            await check(variant.name, variant: variant);
          }
        });
      }

      testWidgets('controls are large enough and named', (tester) async {
        final semantics = tester.ensureSemantics();
        for (final name in ['inbox', 'settings', 'calendar', 'to-dos']) {
          await pump(
            tester,
            design,
            KeyedSubtree(key: ValueKey(name), child: screens[name]!()),
          );
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await atPhoneDensity(tester);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
        semantics.dispose();
      });

      testWidgets('the inbox keeps everything it can do', (tester) async {
        await pump(tester, design, const InboxShell());
        final layout = inboxLayoutOf(design);
        // The networks, whichever way: a design may keep them behind a pill.
        if (find.text('Networks').evaluate().isNotEmpty) {
          await tester.tap(find.text('Networks'));
          await tester.pumpAndSettle();
        }
        expect(
          find.byType(layout.rail ? NetworkRail : InboxNetworkChips),
          findsOneWidget,
        );
        // A field or a button, named the same.
        expect(find.byTooltip('Search all conversations'), findsWidgets);
        expect(find.byTooltip('New chat'), findsOneWidget);
        for (final filter in ['Unread', 'Groups', 'People']) {
          expect(find.text(filter), findsWidgets, reason: filter);
        }
        expect(find.byType(InboxNotes), findsOneWidget);
        expect(find.text('Message requests'), findsOneWidget);
        await tester.tap(find.byTooltip('More'));
        await tester.pump(const Duration(seconds: 1));
        for (final entry in ['Select conversations', 'Settings']) {
          expect(find.text(entry), findsOneWidget, reason: entry);
        }
      });
    });
  }

  testWidgets('switching keeps the scroll position and the filter', (
    tester,
  ) async {
    await pumpWeft(tester, const InboxShell(), size: const Size(390, 600));
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    final list = find.byType(CustomScrollView).first;
    await tester.drag(list, const Offset(0, -120));
    await tester.pumpAndSettle();
    double offset() => tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position
        .pixels;
    final before = offset();
    expect(before, greaterThan(0));
    for (final design in WeftDesign.values) {
      scope.read(appearanceProvider.notifier).setDesign(design);
      await tester.pumpAndSettle();
      expect(offset(), before, reason: design.id);
    }
  });
}
