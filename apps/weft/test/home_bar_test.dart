import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/inbox_shortcuts.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/now/now_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';

/// The floating bar as the user arranged it, the header over it, and the page
/// that arranges both.
void main() {
  setUpAll(loadGoldenFonts);

  const designs = [WeftDesign.clean, WeftDesign.bold, WeftDesign.now];
  HomeBar barOf(WeftDesign design) => inboxLayoutOf(design).bar!;

  Future<ProviderContainer> pump(
    WidgetTester tester,
    WeftDesign design, {
    WeftStores? stores,
    List<String>? bottom,
    List<String>? top,
    Widget screen = const InboxShell(),
    Size size = const Size(390, 844),
    WeftGoldenVariant variant = weftGoldenBaseline,
    bool companion = false,
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    final store = stores ?? WeftStores.inMemory();
    if (stores == null) addTearDown(store.dispose);
    if (bottom != null || top != null) {
      store.settings.setJson(WeftSettings.inboxBar(barOf(design).id), {
        'bottom': ?bottom,
        'top': ?top,
      });
    }
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
          homeTabProvider.overrideWith(HomeTabNotifier.new),
          companionOnProvider.overrideWithValue(companion),
        ],
        child: screen,
      ),
      size: size,
      design: design,
      variant: variant,
      stores: store,
      nativeCalendar: FakeNativeCalendar(),
    );
    return ProviderScope.containerOf(tester.element(find.byWidget(screen)));
  }

  WeftNavBar navBar(WidgetTester tester) =>
      tester.widget<WeftNavBar>(find.byType(WeftNavBar).last);
  List<String> labels(WidgetTester tester) => [
    for (final item in navBar(tester).items) item.label,
  ];
  Finder inBar(Finder what) =>
      find.descendant(of: find.byType(WeftNavBar).last, matching: what);
  Finder headerIcon(InboxShortcut s) =>
      find.byKey(ValueKey('inbox-shortcut-${s.id}'));

  // The header's own: the field that slides in over a scrolled list is there
  // all along.
  final searchAtTop = find.descendant(
    of: find.byKey(const ValueKey('inbox-header')),
    matching: find.byIcon(Icons.search_rounded),
  );

  Future<List<String>> more(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final entries = tester
        .widget<WeftMenuButton<String>>(find.byType(WeftMenuButton<String>))
        .groups(tester.element(find.byType(InboxShell)))
        .expand((group) => group)
        .map((entry) => entry.value)
        .toList();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    return entries;
  }

  group('the bar', () {
    for (final (design, expected) in [
      (WeftDesign.clean, ['Chats', 'Calendar', 'To-dos']),
      (WeftDesign.bold, ['Chats', 'Calendar', 'To-dos', 'AI']),
      (WeftDesign.now, ['Now', 'Chats', 'Calendar', 'To-dos']),
    ]) {
      testWidgets('${design.id} starts as it always was', (tester) async {
        await pump(tester, design, companion: true);
        expect(labels(tester), expected);
        expect(navBar(tester).actionLabel, 'New chat');
      });

      testWidgets('${design.id} shows what was chosen, in its order', (
        tester,
      ) async {
        await pump(
          tester,
          design,
          bottom: ['saved', 'chats', 'settings', 'todo'],
        );
        expect(labels(tester), ['Saved', 'Chats', 'Settings', 'To-dos']);
        await tester.tap(
          design.spec.tokens.nav.labels
              ? inBar(find.text('Settings'))
              : inBar(find.byIcon(Icons.settings_outlined)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        // A place, so with the bar and without a way back.
        expect(find.byType(BackButton), findsNothing);
        expect(find.byType(WeftNavBar), findsOneWidget);
      });
    }

    testWidgets('Classic has none, whatever is stored', (tester) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await pumpWeft(tester, const InboxShell(), stores: stores);
      expect(find.byType(WeftNavBar), findsNothing);
      for (final s in kDefaultInboxShortcuts) {
        expect(headerIcon(s), findsOneWidget);
      }
    });

    testWidgets('mirrors under a right-to-left language', (tester) async {
      await pump(
        tester,
        WeftDesign.clean,
        variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      );
      expect(
        tester.getCenter(inBar(find.text('المحادثات'))).dx,
        greaterThan(tester.getCenter(inBar(find.text('المهام'))).dx),
      );
      // The count is past the end of the word, which is on the left.
      expect(
        tester.getCenter(inBar(find.byType(WeftUnreadBadge)).first).dx,
        lessThan(tester.getRect(inBar(find.text('المحادثات'))).left + 2),
      );
    });

    testWidgets('Now is where the app starts while it is before the chats', (
      tester,
    ) async {
      await pump(tester, WeftDesign.now);
      expect(find.byType(NowScreen), findsOneWidget);
      await pump(tester, WeftDesign.now, bottom: ['chats', 'now']);
      expect(find.byType(NowScreen), findsNothing);
      await pump(tester, WeftDesign.now, bottom: ['chats', 'calendar']);
      expect(find.byType(NowScreen), findsNothing);
      expect(labels(tester), ['Chats', 'Calendar']);
    });

    testWidgets('a tap on the place in view goes to the top of its list', (
      tester,
    ) async {
      await pump(tester, WeftDesign.clean, size: const Size(390, 600));
      double offset() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CustomScrollView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .pixels;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(offset(), greaterThan(0));
      // Another place leaves it alone.
      await tester.tap(inBar(find.text('To-dos')));
      await tester.pumpAndSettle();
      await tester.tap(inBar(find.text('Chats')));
      await tester.pumpAndSettle();
      expect(offset(), greaterThan(0));
      await tester.tap(inBar(find.text('Chats')));
      await tester.pumpAndSettle();
      expect(offset(), 0);
    });

    testWidgets('counts what is unread and what is to do', (tester) async {
      final semantics = tester.ensureSemantics();
      final scope = await pump(tester, WeftDesign.clean);
      int badge(String label) =>
          navBar(tester).items.firstWhere((item) => item.label == label).badge;
      expect(badge('Chats'), greaterThan(0));
      expect(find.bySemanticsLabel(RegExp(r'^Chats.*unread')), findsOneWidget);
      expect(badge('To-dos'), 0);
      final item = scope.read(todoListProvider.notifier).add('Buy milk')!;
      await tester.pumpAndSettle();
      expect(badge('To-dos'), 1);
      expect(find.bySemanticsLabel('To-dos, 1 pending'), findsOneWidget);
      scope.read(todoListProvider.notifier).setDone(item.id, done: true);
      await tester.pumpAndSettle();
      expect(badge('To-dos'), 0);
      semantics.dispose();
    });

    testWidgets('the archive is the chat list seen another way', (
      tester,
    ) async {
      final scope = await pump(
        tester,
        WeftDesign.clean,
        bottom: ['chats', 'archived', 'todo'],
      );
      String selected() =>
          navBar(tester).items.singleWhere((item) => item.selected).label;
      await tester.tap(inBar(find.text('Archived')));
      await tester.pumpAndSettle();
      expect(scope.read(showArchivedProvider), isTrue);
      expect(selected(), 'Archived');
      await tester.tap(inBar(find.text('To-dos')));
      await tester.pumpAndSettle();
      expect(find.byType(TodoScreen), findsOneWidget);
      await tester.tap(inBar(find.text('Chats')));
      await tester.pumpAndSettle();
      expect(scope.read(showArchivedProvider), isFalse);
      expect(selected(), 'Chats');
    });

    testWidgets('a page is still itself after the order changed', (
      tester,
    ) async {
      final scope = await pump(tester, WeftDesign.clean);
      await tester.tap(inBar(find.text('To-dos')));
      await tester.pumpAndSettle();
      final before = tester.state(find.byType(TodoScreen));
      scope.read(storesProvider).settings.setJson(
        WeftSettings.inboxBar('clean'),
        {
          'bottom': ['todo', 'calendar', 'chats'],
        },
      );
      scope.read(settingsRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(labels(tester), ['To-dos', 'Calendar', 'Chats']);
      expect(tester.state(find.byType(TodoScreen)), same(before));
    });

    testWidgets('a feature turned off takes its place along, and brings it '
        'back', (tester) async {
      final on = NotifierProvider<_Switch, bool>(_Switch.new);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(
              inboxLayoutOf(WeftDesign.bold),
            ),
            homeTabProvider.overrideWith(HomeTabNotifier.new),
            companionOnProvider.overrideWith((ref) => ref.watch(on)),
          ],
          child: const InboxShell(),
        ),
        size: const Size(390, 844),
        design: WeftDesign.bold,
        stores: stores,
        settle: false,
      );
      await tester.pump(const Duration(seconds: 1));
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(InboxShell)),
      );
      expect(labels(tester), hasLength(4));
      scope.read(homeTabProvider.notifier).select('companion');
      await tester.pump(const Duration(seconds: 1));
      scope.read(on.notifier).set(value: false);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(labels(tester), ['Chats', 'Calendar', 'To-dos']);
      expect(navBar(tester).items.first.selected, isTrue);
      scope.read(on.notifier).set(value: true);
      await tester.pump(const Duration(seconds: 1));
      expect(labels(tester), hasLength(4));
      // And leaves the user in their chats.
      expect(navBar(tester).items.first.selected, isTrue);
    });
  });

  group('the room', () {
    /// The names as drawn, each of which has to be whole.
    void expectWhole(WidgetTester tester, String reason) {
      expect(tester.takeException(), isNull, reason: reason);
      final bar = tester.getRect(find.byType(WeftNavBar).last);
      for (final element in inBar(find.byType(RichText)).evaluate()) {
        final text = element.renderObject! as RenderBox;
        final widget = element.widget as RichText;
        final painter = TextPainter(
          text: widget.text,
          textDirection: Directionality.of(element),
          textScaler: widget.textScaler,
          locale: widget.locale,
        )..layout();
        expect(
          text.size.width,
          greaterThanOrEqualTo(painter.width - 0.5),
          reason: '$reason: ${widget.text.toPlainText()}',
        );
        painter.dispose();
        final at = text.localToGlobal(Offset.zero) & text.size;
        expect(at.left, greaterThanOrEqualTo(bar.left), reason: reason);
        expect(at.right, lessThanOrEqualTo(bar.right), reason: reason);
      }
      final controls = inBar(find.byType(WeftFocusable)).evaluate();
      for (final element in controls) {
        final size = (element.renderObject! as RenderBox).size;
        expect(size.width, greaterThanOrEqualTo(48), reason: reason);
        expect(size.height, greaterThanOrEqualTo(48), reason: reason);
      }
    }

    // The longest names there are, and as many as a bar holds.
    const most = ['chats', 'settings', 'merge', 'archived', 'bridges'];
    for (final design in designs) {
      testWidgets('${design.id}: nothing is cut off, however tight', (
        tester,
      ) async {
        for (final code in ['en', 'de', 'zh', 'hi', 'es', 'ar', 'fr', 'pt']) {
          for (final (width, scale) in [
            (320.0, 1.0),
            (360.0, 1.0),
            (360.0, 2.0),
            (412.0, 1.3),
          ]) {
            for (final bottom in [null, most]) {
              await pump(
                tester,
                design,
                bottom: bottom,
                companion: true,
                size: Size(width, 780),
                variant: WeftGoldenVariant(
                  name: '$code $scale',
                  locale: Locale(code),
                  textScale: scale,
                ),
              );
              expectWhole(tester, '$code $width×$scale $bottom');
            }
          }
        }
      });
    }

    testWidgets('names give way to icons together, and all at once', (
      tester,
    ) async {
      await pump(tester, WeftDesign.clean, size: const Size(360, 780));
      expect(inBar(find.text('Calendar')), findsOneWidget);
      expect(inBar(find.byIcon(Icons.checklist_rounded)), findsNothing);
      await pump(
        tester,
        WeftDesign.clean,
        bottom: most,
        size: const Size(360, 780),
      );
      expect(inBar(find.byIcon(Icons.settings_outlined)), findsOneWidget);
      expect(inBar(find.text('Settings')), findsNothing);
      // The same on every place, whichever is chosen.
      expect(inBar(find.text('Chats')), findsNothing);
    });

    testWidgets('a bar never holds more than its limit, or loses the chats', (
      tester,
    ) async {
      await pump(
        tester,
        WeftDesign.clean,
        bottom: ['todo', 'calendar', 'search', 'saved', 'merge', 'chats', 'x'],
      );
      expect(navBar(tester).items, hasLength(HomeBar.limit));
      expect(labels(tester), contains('Chats'));
      await pump(tester, WeftDesign.clean, bottom: []);
      expect(labels(tester), ['Chats']);
    });
  });

  group('the header over it', () {
    for (final design in designs) {
      testWidgets(
        '${design.id}: only search and More, with the rest in there',
        (tester) async {
          await pump(tester, design, companion: true);
          if (design == WeftDesign.now) {
            await tester.tap(inBar(find.text('Chats')));
            await tester.pumpAndSettle();
          }
          expect(searchAtTop, findsOneWidget);
          for (final s in InboxShortcut.values) {
            if (s != InboxShortcut.search) {
              expect(headerIcon(s), findsNothing, reason: s.id);
            }
          }
          // In exactly one of the bar, the header and the menu.
          final entries = await more(tester);
          final placed = barOf(design).places;
          for (final s in InboxShortcut.values) {
            expect(
              entries.contains(s.id),
              s != InboxShortcut.search && !placed.contains(s.id),
              reason: s.id,
            );
          }
        },
      );
    }

    testWidgets('icons chosen before there was a bar are kept', (tester) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.settings.setJson(WeftSettings.inboxShortcuts, {
        'ids': ['settings', 'calendar'],
      });
      await pump(tester, WeftDesign.clean, stores: stores);
      expect(headerIcon(InboxShortcut.settings), findsOneWidget);
      // At the bottom already.
      expect(headerIcon(InboxShortcut.calendar), findsNothing);
      expect(searchAtTop, findsOneWidget);
      // Reset once by hand is the same as never touched.
      stores.settings.setJson(WeftSettings.inboxShortcuts, {
        'ids': [for (final s in kDefaultInboxShortcuts) s.id],
      });
      await pump(tester, WeftDesign.clean, stores: stores);
      expect(headerIcon(InboxShortcut.appearance), findsNothing);
    });

    testWidgets('one in both bars goes to the place, not to a page over it', (
      tester,
    ) async {
      final scope = await pump(
        tester,
        WeftDesign.clean,
        top: ['calendar', 'search'],
      );
      await tester.tap(headerIcon(InboxShortcut.calendar));
      await tester.pumpAndSettle();
      expect(scope.read(homeTabProvider), 'calendar');
      expect(find.byType(CalendarScreen), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
    });

    testWidgets('search moved to the bottom is not at the top as well', (
      tester,
    ) async {
      for (final design in designs) {
        await pump(tester, design, bottom: ['chats', 'search']);
        expect(searchAtTop, findsNothing);
        expect(labels(tester), ['Chats', 'Search']);
        expect(await more(tester), isNot(contains('search')));
      }
    });
  });

  group('the setting', () {
    Future<(ProviderContainer, HomeBar)> open(
      WidgetTester tester, {
      WeftDesign design = WeftDesign.clean,
      WeftStores? stores,
      List<String>? bottom,
      List<String>? top,
    }) async => (
      await pump(
        tester,
        design,
        stores: stores,
        bottom: bottom,
        top: top,
        screen: const MainScreenSettingsScreen(),
        size: const Size(430, 2000),
      ),
      barOf(design),
    );

    testWidgets('adds, takes out and resets, and the picture follows', (
      tester,
    ) async {
      final (scope, bar) = await open(tester);
      List<String> chosen() => scope.read(homeBarProvider(bar)).bottom;
      expect(find.text('3 of 5 places'), findsOneWidget);
      await tester.tap(find.byTooltip('Add Saved messages'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove Calendar'));
      await tester.pumpAndSettle();
      expect(chosen(), ['chats', 'todo', 'saved']);
      expect(labels(tester), ['Chats', 'To-dos', 'Saved']);
      // The chats have no way out.
      expect(find.byTooltip('Remove Chats'), findsNothing);
      expect(find.text('Always in the bar'), findsOneWidget);

      await tester.tap(find.byTooltip('Add Search'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add Settings'));
      await tester.pumpAndSettle();
      expect(chosen(), hasLength(5));
      expect(find.textContaining('The bar is full'), findsOneWidget);
      await tester.tap(find.byTooltip('Add Calendar'));
      await tester.pumpAndSettle();
      expect(chosen(), hasLength(5));

      await tester.tap(
        find.byKey(const ValueKey('main-screen-shortcuts-reset')),
      );
      await tester.pumpAndSettle();
      expect(chosen(), bar.places);
      expect(labels(tester), ['Chats', 'Calendar', 'To-dos']);
    });

    testWidgets('sorts without a drag, and with one', (tester) async {
      final (scope, bar) = await open(tester);
      List<String> chosen() => scope.read(homeBarProvider(bar)).bottom;
      await tester.tap(find.byTooltip('Move To-do list'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move up'));
      await tester.pumpAndSettle();
      expect(chosen(), ['chats', 'todo', 'calendar']);

      final row = tester.getSize(
        find.byKey(const ValueKey('main-screen-pinned-chats')),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Move Chats')),
      );
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(Offset(0, row.height * 0.3));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(chosen(), ['todo', 'calendar', 'chats']);
    });

    testWidgets('what comes into the bar leaves the header, unless it is '
        'then added there too', (tester) async {
      final (scope, bar) = await open(tester, top: ['merge', 'search']);
      List<InboxShortcut> top() => scope.read(homeBarProvider(bar)).top;
      await tester.tap(find.byTooltip('Add Merged chats'));
      await tester.pumpAndSettle();
      expect(top(), [InboxShortcut.search]);
      await tester.tap(find.text('Top bar'));
      await tester.pumpAndSettle();
      expect(find.text('In the bottom bar'), findsWidgets);
      await tester.tap(find.byTooltip('Add Merged chats'));
      await tester.pumpAndSettle();
      expect(top(), [InboxShortcut.search, InboxShortcut.merge]);
      // Another change below leaves that choice alone.
      await tester.tap(find.text('Bottom bar'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove Calendar'));
      await tester.pumpAndSettle();
      expect(top(), [InboxShortcut.search, InboxShortcut.merge]);
    });

    testWidgets('each design has its own, and the old choice stays', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final old = {
        'ids': ['settings', 'todo'],
      };
      stores.settings.setJson(WeftSettings.inboxShortcuts, old);
      final (scope, clean) = await open(tester, stores: stores);
      await tester.tap(find.byTooltip('Remove Calendar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Top bar'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove Settings'));
      await tester.pumpAndSettle();
      expect(scope.read(homeBarProvider(clean)).bottom, ['chats', 'todo']);
      final bold = barOf(WeftDesign.bold);
      expect(scope.read(homeBarProvider(bold)).bottom, bold.places);
      // What an older build and Classic read.
      expect(stores.settings.getJson(WeftSettings.inboxShortcuts), old);
    });

    testWidgets('a bar arranged before keeps its places when the default '
        'gains one', (tester) async {
      await pump(tester, WeftDesign.now, bottom: ['now', 'chats', 'calendar']);
      expect(labels(tester), ['Now', 'Chats', 'Calendar']);
    });

    testWidgets('Now is offered only where it is a place', (tester) async {
      await open(tester, design: WeftDesign.now, bottom: ['chats']);
      expect(find.byTooltip('Add Now'), findsOneWidget);
      await open(tester, bottom: ['chats']);
      expect(find.byTooltip('Add Now'), findsNothing);
    });

    testWidgets('one that is off is marked and still counts', (tester) async {
      await open(tester, design: WeftDesign.bold);
      expect(find.text('4 of 5 places'), findsOneWidget);
      expect(find.text('Shows once the AI companion is on'), findsOneWidget);
      expect(labels(tester), isNot(contains('AI')));
    });

    testWidgets('holding the bar opens it, for a finger and for a reader', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      for (final design in designs) {
        await pump(tester, design);
        await tester.longPress(inBar(find.byIcon(navBar(tester).actionIcon)));
        await tester.pumpAndSettle();
        expect(find.byType(MainScreenSettingsScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.longPress(inBar(find.byType(WeftFocusable)).at(1));
        await tester.pumpAndSettle();
        expect(find.byType(MainScreenSettingsScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      final node = tester.getSemantics(inBar(find.byType(WeftFocusable)).at(1));
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.longPress),
        isTrue,
      );
      semantics.dispose();
    });

    for (final design in designs) {
      testWidgets('${design.id}: the page fits and is named', (tester) async {
        final semantics = tester.ensureSemantics();
        for (final (name, size, variant) in [
          ('phone', const Size(360, 780), weftGoldenBaseline),
          (
            'small, large German',
            const Size(320, 568),
            const WeftGoldenVariant(
              name: 'de',
              locale: Locale('de'),
              textScale: 2,
            ),
          ),
          ('tablet', const Size(1100, 800), weftGoldenBaseline),
        ]) {
          await pump(
            tester,
            design,
            screen: MainScreenSettingsScreen(key: ValueKey(name)),
            size: size,
            variant: variant,
          );
          expect(tester.takeException(), isNull, reason: name);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        }
        semantics.dispose();
      });
    }
  });

  group('between devices', () {
    test('it syncs, one row for each design', () {
      final keys = {
        for (final d in designs) WeftSettings.inboxBar(barOf(d).id),
      };
      expect(keys, hasLength(3));
      for (final key in keys) {
        expect(SyncPolicy.syncsSetting(key), isTrue, reason: key);
      }
    });

    test('a value this build does not understand is the default', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final container = ProviderContainer(
        overrides: [storesProvider.overrideWithValue(stores)],
      );
      addTearDown(container.dispose);
      final bar = barOf(WeftDesign.clean);
      void store(Map<String, Object?> value) {
        stores.settings.setJson(WeftSettings.inboxBar(bar.id), value);
        container.read(settingsRevisionProvider.notifier).bump();
      }

      store({'bottom': 'todo', 'top': 7});
      expect(container.read(homeBarProvider(bar)).bottom, bar.places);
      expect(container.read(homeBarProvider(bar)).top, HomeBar.header);
      store({
        'bottom': ['teleporter', 'todo', 7, 'todo', 'now', 'chats'],
      });
      expect(container.read(homeBarProvider(bar)).bottom, ['todo', 'chats']);
    });
  });
}

class _Switch extends Notifier<bool> {
  @override
  bool build() => true;

  void set({required bool value}) => state = value;
}
