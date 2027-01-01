import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/a11y.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/todo/todo_card.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';
import 'support/now_fixtures.dart';
import 'support/todo_fixtures.dart';

/// The bar floats: what is under it runs on behind and beside it, and the end
/// of every page still comes free above it.
void main() {
  setUpAll(loadGoldenFonts);

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    WeftDesign design = WeftDesign.now,
    List<String>? bottom,
    String? open,
    Size size = const Size(390, 844),
    double inset = 0,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final today = DateTime.now();
    final stores = todoStores(
      items: [
        for (var i = 0; i < 20; i++)
          TodoItem(
            id: 'todo-$i',
            title: 'Errand $i',
            createdAt: todoNow.subtract(Duration(minutes: i)),
          ),
      ],
    );
    addTearDown(stores.dispose);
    if (bottom != null) {
      stores.settings.setJson(
        WeftSettings.inboxBar(inboxLayoutOf(design).bar!.id),
        {'bottom': bottom},
      );
    }
    // A new app each time, not the last one with other settings.
    await tester.pumpWidget(const SizedBox());
    tester.view.padding = FakeViewPadding(bottom: inset);
    tester.view.viewPadding = FakeViewPadding(bottom: inset);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
          homeTabProvider.overrideWith(HomeTabNotifier.new),
        ],
        child: const InboxShell(),
      ),
      size: size,
      mode: WeftThemeMode.light,
      design: design,
      variant: variant,
      stores: stores,
      repository: open == 'now' ? NowChatRepository() : null,
      nativeCalendar: FakeNativeCalendar(
        events: [
          // The calendar opens on the device's own day.
          for (var i = 1; i <= 20; i++)
            DeviceEvent(
              id: 'event-$i',
              calendarId: 'home',
              title: 'Meeting $i',
              start: DateTime(today.year, today.month, today.day + i, 10),
              end: DateTime(today.year, today.month, today.day + i, 11),
            ),
        ],
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    if (open != null) {
      container.read(homeTabProvider.notifier).select(open);
      await tester.pumpAndSettle();
      expect(container.read(homeTabProvider), open);
    }
    return container;
  }

  /// The pill itself, without the room around it.
  Rect pill(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(WeftNavBar),
          matching: find.byType(DecoratedBox),
        )
        .first,
  );

  /// The list of the place in view, or the one in [within].
  ScrollableState list(WidgetTester tester, [Type within = HomeTabs]) => tester
      .stateList<ScrollableState>(
        find.descendant(
          of: find.byType(within),
          matching: find.byType(Scrollable),
        ),
      )
      .firstWhere((s) => s.axisDirection == AxisDirection.down);

  Rect boundsOf(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// That [page]'s list reaches the window's edge, behind the bar, and that
  /// scrolled to its end nothing of it is left under the bar.
  Future<void> expectFloats(
    WidgetTester tester,
    String page, [
    Type within = HomeTabs,
  ]) async {
    final window = tester.view.physicalSize.height;
    expect(boundsOf(list(tester, within).context).bottom, window, reason: page);
    // Dragged, as a lazy list learns its length as it goes.
    for (
      var i = 0;
      i < 40 && list(tester, within).position.extentAfter > 0;
      i++
    ) {
      await tester.dragFrom(
        boundsOf(list(tester, within).context).center,
        const Offset(0, -350),
      );
      await tester.pumpAndSettle();
    }
    expect(list(tester, within).position.extentAfter, 0, reason: page);
    final bar = pill(tester);
    final inList = find.descendant(
      of: find.byWidget(list(tester, within).widget),
      matching: find.byWidgetPredicate(
        (w) => w is RichText || w is ButtonStyleButton || w is IconButton,
      ),
    );
    expect(inList, findsWidgets, reason: page);
    for (final element in inList.evaluate()) {
      expect(
        boundsOf(element).bottom,
        lessThanOrEqualTo(bar.top),
        reason: '$page: ${element.widget}',
      );
    }
  }

  const pages = ['now', 'chats', 'todo', 'settings', 'merge'];
  for (final page in pages) {
    testWidgets('$page ends above the bar', (tester) async {
      // The rows of the merged chats do not fit a narrow phone, or large text.
      final narrow = page == 'merge' ? 430.0 : 360.0;
      for (final (inset, size, variant) in [
        (0.0, const Size(390, 844), weftGoldenBaseline),
        // The gesture bar, and the three buttons.
        (24.0, const Size(390, 844), weftGoldenBaseline),
        (48.0, Size(narrow, 640), weftGoldenBaseline),
        (24.0, const Size(1100, 800), weftGoldenBaseline),
        (
          24.0,
          const Size(390, 844),
          WeftGoldenVariant(
            name: 'ar large',
            locale: const Locale('ar'),
            textScale: page == 'merge' ? 1 : 1.6,
          ),
        ),
      ]) {
        await pump(
          tester,
          bottom: {'now', 'chats', page}.toList(),
          open: page,
          size: size,
          inset: inset,
          variant: variant,
        );
        expect(pill(tester).bottom, lessThanOrEqualTo(size.height - inset));
        await expectFloats(tester, '$page $size $inset ${variant.name}');
      }
    });
  }

  for (final design in [WeftDesign.clean, WeftDesign.bold]) {
    testWidgets('${design.id} floats it too, with one place or five', (
      tester,
    ) async {
      for (final bottom in [
        ['chats'],
        ['chats', 'todo', 'settings', 'merge', 'calendar'],
      ]) {
        await pump(tester, design: design, bottom: bottom, inset: 24);
        await expectFloats(tester, '${design.id} chats');
      }
      await pump(tester, design: design, open: 'todo', inset: 24);
      await expectFloats(tester, '${design.id} todo');
    });
  }

  testWidgets('the calendar: a month whole above it, an agenda to its end', (
    tester,
  ) async {
    await pump(tester, open: 'calendar', inset: 24);
    final grid = boundsOf(list(tester).context);
    expect(grid.bottom, 844);
    final covered = 24 + WeftNavBar.extent;
    final sliver = tester.widget<SliverFixedExtentList>(
      find.byType(SliverFixedExtentList).last,
    );
    expect(
      sliver.itemExtent,
      moreOrLessEquals(
        ((grid.height - covered) / 6).clamp(96, double.infinity),
      ),
    );

    await tester.tap(find.byTooltip('Calendar view'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Agenda'));
    await tester.pumpAndSettle();
    await expectFloats(tester, 'agenda', AgendaList);

    await tester.tap(find.byTooltip('Calendar view'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Day'));
    await tester.pumpAndSettle();
    // Its last hour cannot be scrolled out from under a bar.
    expect(
      boundsOf(list(tester, DayTimeline).context).bottom,
      lessThanOrEqualTo(pill(tester).top),
    );
  });

  final cards = find.byType(TodoCard, skipOffstage: false);

  /// The last to-do there is so far, scrolled behind the bar.
  Future<Rect> behindBar(WidgetTester tester) async {
    final bar = pill(tester);
    final position = list(tester).position;
    position.jumpTo(
      position.pixels +
          boundsOf(tester.elementList(cards).last).center.dy -
          bar.center.dy,
    );
    await tester.pumpAndSettle();
    final card = tester
        .elementList(cards)
        .map(boundsOf)
        .firstWhere((card) => card.contains(bar.center));
    expect(card.center.dy, moreOrLessEquals(bar.center.dy, epsilon: 1));
    return card;
  }

  testWidgets('nothing opaque lies behind it', (tester) async {
    await pump(tester, open: 'todo', inset: 24);
    final card = await behindBar(tester);
    final bar = pill(tester);
    expect(card.left, lessThan(bar.left));

    final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
    late ui.Image image;
    late ByteData bytes;
    await tester.runAsync(() async {
      image = await layer.toImage(Offset.zero & const Size(390, 844));
      bytes = (await image.toByteData())!;
    });
    addTearDown(image.dispose);
    int at(Offset o) =>
        bytes.getUint32((o.dy.round() * 390 + o.dx.round()) * 4);

    // Beside the bar the card is what it is anywhere else on the page.
    final x = (card.left + bar.left) / 2;
    final elsewhere = boundsOf(
      tester.elementList(cards).firstWhere((e) => boundsOf(e).top > 200),
    );
    expect(at(Offset(x, bar.center.dy)), at(Offset(x, elsewhere.center.dy)));
    expect(
      at(Offset(x, bar.center.dy)),
      isNot(at(Offset(card.left / 2, bar.center.dy))),
    );
  });

  testWidgets('a tap beside it reaches the page, one on it does not', (
    tester,
  ) async {
    await pump(tester, open: 'todo', inset: 24);
    final card = await behindBar(tester);
    final bar = pill(tester);
    final target = tester
        .elementList(cards)
        .firstWhere((e) => boundsOf(e) == card)
        .renderObject;
    bool reachesCard(Offset at) =>
        tester.hitTestOnBinding(at).path.any((entry) => entry.target == target);
    expect(reachesCard(Offset(card.left + 4, bar.center.dy)), isTrue);
    // At the pill's own edge, where there is no button.
    expect(reachesCard(Offset(bar.left + 3, bar.center.dy)), isFalse);
    expect(reachesCard(bar.center), isFalse);
  });

  testWidgets('messages and a page\'s own button stand over it', (
    tester,
  ) async {
    for (final page in ['chats', 'todo']) {
      await pump(tester, open: page, inset: 24);
      showWeftMessage(
        tester.element(
          page == 'chats'
              ? find.byType(CustomScrollView).first
              : find.byType(TodoScreen),
        ),
        'Done',
      );
      await tester.pumpAndSettle();
      final message = tester.getRect(
        find
            .descendant(
              of: find.byType(SnackBar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(message.bottom, lessThanOrEqualTo(pill(tester).top), reason: page);
      expect(message.bottom, greaterThan(pill(tester).top - 24), reason: page);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    await pump(tester, bottom: ['chats', 'merge'], open: 'merge', inset: 24);
    expect(
      tester.getRect(find.byType(FloatingActionButton)).bottom,
      lessThanOrEqualTo(pill(tester).top),
    );
  });

  testWidgets('the keyboard gets its room', (tester) async {
    await pump(tester, open: 'todo', inset: 24);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.padding = FakeViewPadding.zero;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    expect(find.byType(WeftNavBar), findsNothing);
    expect(boundsOf(list(tester).context).bottom, 544);
  });
}
