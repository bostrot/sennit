/// The to-do list's cards: colour and dots by effort, who and when under the
/// title, the groups, and the week's points in each of their states.
library;

import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/todo/todo_card.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/todo/todo_groups.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

void main() {
  setUpAll(loadGoldenFonts);
  final en = lookupAppL10n(const Locale('en'));

  group('groupTodos', () {
    TodoItem due(String id, DateTime? day) =>
        TodoItem(id: id, title: id, createdAt: todoNow, due: day);

    test('by calendar day, late at night too', () {
      final night = DateTime(2026, 8, 15, 23, 59);
      TodoGroup of(int days) => todoGroupOf(todoDay(days), now: night);
      expect(of(-1), TodoGroup.overdue);
      expect(of(0), TodoGroup.soon);
      expect(of(kTodoSoonDays), TodoGroup.soon);
      expect(of(kTodoSoonDays + 1), TodoGroup.later);
      expect(todoGroupOf(null, now: night), TodoGroup.noDate);
    });

    test('keeps the order inside a group and drops empty groups', () {
      final groups = groupTodos([
        due('a', todoDay(9)),
        due('b', null),
        due('c', todoDay(1)),
        due('d', null),
      ], now: todoNow);
      expect(groups.keys, [TodoGroup.soon, TodoGroup.noDate]);
      expect(groups[TodoGroup.soon]!.map((i) => i.id), ['a', 'c']);
      expect(groups[TodoGroup.noDate]!.map((i) => i.id), ['b', 'd']);
    });
  });

  Future<WeftStores> pump(
    WidgetTester tester, {
    WeftStores? stores,
    Size size = const Size(393, 1600),
    WeftGoldenVariant variant = weftGoldenBaseline,
    WeftThemeMode mode = WeftThemeMode.light,
    WeftSurface surface = WeftSurface.touch,
    String? avatarUrl,
  }) async {
    final s = stores ?? todoStores();
    addTearDown(s.dispose);
    final demo = DemoChatRepository();
    addTearDown(demo.dispose);
    // A fresh scope each time: a kept one would keep the last list.
    await tester.pumpWidget(const SizedBox());
    await pumpWeft(
      tester,
      const TodoScreen(),
      size: size,
      mode: mode,
      surface: surface,
      stores: s,
      repository: TodoChatRepository(demo, avatarUrl: avatarUrl),
      variant: variant,
    );
    return s;
  }

  Finder card(String id) =>
      find.byWidgetPredicate((w) => w is TodoCard && w.item.id == id);
  Finder inCard(String id, Finder what) =>
      find.descendant(of: card(id), matching: what);
  Color fillOf(WidgetTester tester, String id) =>
      tester.widget<Material>(inCard(id, find.byType(Material)).first).color!;
  WeftTodoColors colorsOf(WidgetTester tester) =>
      tester.element(find.byType(TodoCard).first).todoColors;

  testWidgets('the card takes the colour of its effort', (tester) async {
    await pump(tester);
    final colors = colorsOf(tester);
    expect(fillOf(tester, 'cake'), colors.easy.card);
    expect(fillOf(tester, 'voucher'), colors.medium.card);
    expect(fillOf(tester, 'attic'), colors.hard.card);
    expect(fillOf(tester, 'move'), colors.hard.card);
    expect(fillOf(tester, 'bulbs'), colors.neutral.card);
    final box = tester.widget<Checkbox>(inCard('attic', find.byType(Checkbox)));
    expect(box.side!.color, colors.hard.strong);
  });

  testWidgets('the effort is dots, said in words', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    (int, int) dots(String id) {
      final filled = tester
          .widgetList<Container>(
            inCard(
              id,
              find.descendant(
                of: find.byType(TodoEffortDots),
                matching: find.byType(Container),
              ),
            ),
          )
          .map((c) => (c.decoration! as BoxDecoration).color != null);
      return (filled.where((f) => f).length, filled.length);
    }

    expect(dots('cake'), (1, 3));
    expect(dots('voucher'), (2, 3));
    expect(dots('attic'), (3, 3));
    expect(dots('move'), (5, 5));
    expect(inCard('bulbs', find.byType(TodoEffortDots)), findsNothing);
    expect(find.text(en.todoDifficultyShort(3)), findsNothing);
    expect(
      tester.getSemantics(inCard('attic', find.byType(InkWell)).first).label,
      allOf(contains('Clear out the attic'), contains('Difficulty 3')),
    );
    semantics.dispose();
  });

  testWidgets('a typed entry is one checkbox, a found one opens its chat', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    final typed = tester.getSemantics(
      inCard('attic', find.byType(InkWell)).first,
    );
    expect(typed.flagsCollection.isChecked, CheckedState.isFalse);
    expect(typed.label, contains(en.todoFromYou));

    final found = tester.getSemantics(
      inCard('cake', find.byType(InkWell)).first,
    );
    expect(found.flagsCollection.isChecked, CheckedState.none);
    expect(found.label, contains(en.todoFromChat('Nora Lind')));
    expect(found.label, contains(en.todoDueOn(en.todoDueToday)));
    // Its box says which to-do it ticks.
    expect(
      tester
          .widget<Checkbox>(inCard('cake', find.byType(Checkbox)))
          .semanticLabel,
      'Tell Nora which cake to order',
    );
    semantics.dispose();
  });

  testWidgets('shows the picture and name the chat has now', (tester) async {
    const url =
        'data:image/png;base64,'
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
        '60e6kgAAAABJRU5ErkJggg==';
    TodoItem from(String id, String chatId, {String? room}) => TodoItem(
      id: id,
      title: id,
      createdAt: todoNow,
      chatId: chatId,
      chatTitle: 'Old name',
      sources: [
        if (room != null)
          TodoSource(roomId: room, eventId: r'$one', at: todoNow),
      ],
    );
    await pump(
      tester,
      avatarUrl: url,
      stores: todoStores(
        items: [
          from('direct', '!nora:example.org'),
          // Merged or unmerged since: only the room still names the chat.
          from('merged', 'merged:nora', room: '!nora:example.org'),
          from('gone', '!left:example.org'),
        ],
      ),
    );
    WeftAvatar avatar(String id) =>
        tester.widget<WeftAvatar>(inCard(id, find.byType(WeftAvatar)));
    for (final id in ['direct', 'merged']) {
      expect(avatar(id).imageUrl, url);
      expect(avatar(id).label, 'Nora Lind');
    }
    expect(avatar('gone').imageUrl, isNull);
    expect(avatar('gone').label, 'Old name');
  });

  testWidgets('every row lines up, typed or found', (tester) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pump(
        tester,
        variant: WeftGoldenVariant(name: 'x', locale: locale),
      );
      double start(Finder finder) {
        final rect = tester.getRect(finder);
        return locale.languageCode == 'ar' ? rect.right : rect.left;
      }

      final items = todoScene();
      expect(
        items.map((i) => start(inCard(i.id, find.byType(Checkbox)))).toSet(),
        hasLength(1),
      );
      expect(
        items.map((i) => start(inCard(i.id, find.text(i.title)))).toSet(),
        hasLength(1),
      );
    }
  });

  testWidgets('groups in order, with counts, newest first inside', (
    tester,
  ) async {
    await pump(tester);
    final headings = tester
        .widgetList<TodoGroupHeading>(find.byType(TodoGroupHeading))
        .map((h) => (h.group, h.count));
    expect(headings, [
      (TodoGroup.overdue, 1),
      (TodoGroup.soon, 2),
      (TodoGroup.later, 1),
      (TodoGroup.noDate, 3),
    ]);
    expect(
      tester.widgetList<TodoCard>(find.byType(TodoCard)).map((c) => c.item.id),
      ['library', 'cake', 'voucher', 'move', 'attic', 'songs', 'bulbs'],
    );
  });

  testWidgets('today and overdue stand out from another day', (tester) async {
    await pump(tester);
    final colors = colorsOf(tester);
    Color fill(String id, String text) {
      final pill = tester.widget<Container>(
        find
            .ancestor(
              of: inCard(id, find.text(text)),
              matching: find.byType(Container),
            )
            .first,
      );
      return (pill.decoration! as BoxDecoration).color!;
    }

    expect(fill('cake', en.todoDueToday), colors.dueNow);
    expect(fill('library', 'Wed, Aug 12'), colors.dueNow);
    expect(fill('voucher', 'Sun, Aug 23'), colors.due);
    // Not by colour alone.
    expect(inCard('cake', find.byIcon(Icons.today_rounded)), findsOneWidget);
    expect(
      inCard('library', find.byIcon(Icons.priority_high_rounded)),
      findsOneWidget,
    );
  });

  testWidgets('a finished entry is neutral, struck through and not late', (
    tester,
  ) async {
    await pump(
      tester,
      stores: todoStores(
        items: [
          for (final item in todoScene())
            if (item.id == 'library') item.copyWith(done: true),
        ],
      ),
    );
    await tester.tap(find.text(en.todoDoneSection(1)));
    await tester.pumpAndSettle();
    expect(fillOf(tester, 'library'), colorsOf(tester).neutral.card);
    expect(find.byIcon(Icons.priority_high_rounded), findsNothing);
    final title = tester.widget<Text>(find.text('Return the library books'));
    expect(title.style!.decoration, TextDecoration.lineThrough);
  });

  group('the points card', () {
    testWidgets('says how many points are missing, and the streak', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text(en.todoPointsOfGoal(15, 20)), findsOneWidget);
      expect(find.text(en.todoPointsToGoal(5)), findsOneWidget);
      expect(find.text(en.todoStatsStreakDays(3)), findsOneWidget);
      expect(find.text('15'), findsOneWidget);
    });

    testWidgets('goal reached', (tester) async {
      await pump(tester, stores: todoStores(streak: 5));
      expect(find.text(en.todoPointsOfGoal(25, 20)), findsOneWidget);
      expect(find.text(en.todoStatsWeeklyGoalReached), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets('nothing done yet', (tester) async {
      await pump(tester, stores: todoStores(streak: 0));
      expect(find.text(en.todoPointsOfGoal(0, 20)), findsOneWidget);
      expect(find.text(en.todoPointsToGoal(20)), findsOneWidget);
      expect(find.text(en.todoNoStreak), findsOneWidget);
    });

    testWidgets('points off: no card, no effort, plain rows', (tester) async {
      final stores = todoStores();
      stores.settings.setBool(TodoGamificationSettings.enabled, value: false);
      await pump(tester, stores: stores);
      expect(find.byKey(const ValueKey('todo-points-summary')), findsNothing);
      expect(find.byType(TodoEffortDots), findsNothing);
      final neutral = colorsOf(tester).neutral.card;
      for (final item in todoScene()) {
        expect(fillOf(tester, item.id), neutral);
      }
      // The groups and the days have nothing to do with points.
      expect(find.byType(TodoGroupHeading), findsNWidgets(4));
      expect(find.text(en.todoDueToday), findsOneWidget);
    });
  });

  testWidgets('a swipe deletes, in either direction of reading', (
    tester,
  ) async {
    for (final (locale, dx) in const [
      (Locale('en'), -390.0),
      (Locale('ar'), 390.0),
    ]) {
      final stores = await pump(
        tester,
        variant: WeftGoldenVariant(name: 'x', locale: locale),
      );
      await tester.drag(card('attic'), Offset(dx, 0));
      await tester.pumpAndSettle();
      expect(
        TodoStore.read(stores.settings).map((i) => i.id),
        isNot(contains('attic')),
      );
    }
  });

  testWidgets('a wide window keeps the list a column', (tester) async {
    for (final surface in WeftSurface.values) {
      await pump(tester, size: const Size(1280, 1600), surface: surface);
      final rect = tester.getRect(card('attic'));
      expect(rect.width, lessThanOrEqualTo(720));
      expect(rect.center.dx, closeTo(640, 1));
    }
  });

  testWidgets('nothing overflows in any language, up to double text', (
    tester,
  ) async {
    for (final locale in weftSupportedLocales) {
      for (final scale in const [1.0, 1.3, 2.0]) {
        // No streak: the longest text the pill can hold.
        for (final streak in const [0, 3]) {
          await pump(
            tester,
            stores: todoStores(streak: streak),
            size: const Size(320, 3200),
            variant: WeftGoldenVariant(
              name: 'x',
              locale: locale,
              textScale: scale,
            ),
          );
          expect(tester.takeException(), isNull, reason: '$locale at $scale');
        }
      }
    }
  });

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('meets the accessibility guidelines, ${mode.name}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, mode: mode);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
    });
  }
}
