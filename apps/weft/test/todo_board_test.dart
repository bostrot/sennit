/// The points and leaderboard page: places, badges and what is cheered for,
/// then the page itself with nobody, few and many, in every design.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/show_more.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/features/todo/board/board_cheer.dart';
import 'package:weft/features/todo/board/board_places.dart';
import 'package:weft/services/todo/todo_board.dart';
import 'package:weft/services/todo/todo_stats.dart';
import 'package:weft_design/weft_design.dart';

import 'support/board_fixtures.dart';
import 'support/golden_harness.dart';
import 'support/phone_density.dart';

void main() {
  setUpAll(loadGoldenFonts);
  final en = lookupAppL10n(const Locale('en'));

  group('places', () {
    test('the same points share one, and the next counts on', () {
      expect(todoPlaces([9, 9, 4, 4, 1]), [1, 1, 3, 3, 5]);
    });

    test('nobody without points has one', () {
      expect(todoPlaces([3, 0, 0]), [1, null, null]);
      expect(todoPlaces([]), isEmpty);
    });

    test('standing', () {
      (TodoStandingKind, int?, int, int?) of(List<int> points, int self) {
        final s = TodoStanding.of(points, self: self)!;
        return (s.kind, s.place, s.gap, s.other);
      }

      expect(TodoStanding.of([5], self: 0), isNull);
      expect(TodoStanding.of([], self: -1), isNull);
      expect(of([0, 0], 1), (TodoStandingKind.allZero, null, 0, null));
      expect(of([9, 5], 0), (TodoStandingKind.ahead, 1, 4, 1));
      expect(of([9, 9, 1], 0), (TodoStandingKind.levelInFront, 1, 0, 1));
      expect(of([9, 9, 1], 1), (TodoStandingKind.levelInFront, 1, 0, 0));
      // The nearest with more, not the one on the same points.
      expect(of([9, 6, 5, 5], 3), (TodoStandingKind.behind, 3, 1, 1));
      expect(of([9, 6, 0], 2), (TodoStandingKind.behind, null, 6, 1));
    });
  });

  final now = DateTime(2026, 12, 16, 12);
  TodoCompletion done(DateTime at, {int difficulty = 1, DateTime? due}) =>
      TodoCompletion(
        id: '$at$difficulty',
        at: at,
        difficulty: difficulty,
        due: due,
      );

  test('the best weeks, the newest of equal ones first', () {
    final stats = TodoStats.of([
      done(DateTime(2026, 12, 14, 9), difficulty: 3),
      done(DateTime(2026, 12, 13, 9), difficulty: 5),
      done(DateTime(2026, 12, 2, 9), difficulty: 3),
    ], now: now);
    expect(stats.bestWeeks.map((w) => (w.start, w.points)), [
      (DateTime(2026, 12, 7), 5),
      (DateTime(2026, 12, 14), 3),
      (DateTime(2026, 11, 30), 3),
    ]);
    expect(stats.weekDays, [true, false, false, false, false, false, false]);
  });

  test('a badge is what the log says, and no more than its target', () {
    int count(TodoStats stats, TodoBadgeKind kind) =>
        stats.badges.firstWhere((b) => b.kind == kind).count;
    final none = TodoStats.of(const [], now: now);
    expect(none.badges.map((b) => b.count), everyElement(0));
    expect(none.badges.where((b) => b.earned), isEmpty);

    final stats = TodoStats.of([
      for (var day = 0; day < 9; day++)
        done(
          DateTime(2026, 12, 16 - day, 9),
          difficulty: day == 0 ? 5 : 2,
          due: day < 3 ? DateTime(2026, 12, 16) : null,
        ),
    ], now: now);
    expect(count(stats, TodoBadgeKind.first), 1);
    expect(count(stats, TodoBadgeKind.streak), 7);
    expect(count(stats, TodoBadgeKind.hard), 1);
    expect(count(stats, TodoBadgeKind.onTime), 3);
    expect(count(stats, TodoBadgeKind.hundred), 9);
    // Six days of the week before, two points each.
    expect(count(stats, TodoBadgeKind.week), 12);
  });

  test('the chart knows the effort its points came from', () {
    final bucket = TodoStats.of([
      done(now),
      done(now, difficulty: 2, due: now),
      done(now, difficulty: 4),
    ], now: now).buckets(TodoStatsPeriod.day, count: 1).single;
    expect(
      (bucket.easyPoints, bucket.mediumPoints, bucket.hardPoints),
      (1, 3, 4),
    );
  });

  group('cheering', () {
    final monday = DateTime(2026, 12, 14);
    TodoSeen seen({
      DateTime? week,
      bool goal = false,
      int level = 3,
      int? place,
    }) =>
        TodoSeen(week: week ?? monday, goal: goal, level: level, place: place);

    test('for the goal once a week', () {
      expect(seen(goal: true).since(null), TodoCheerKind.goal);
      expect(seen(goal: true).since(seen(goal: true)), isNull);
      expect(
        seen(goal: true).since(seen(week: DateTime(2026, 12, 7), goal: true)),
        TodoCheerKind.goal,
      );
    });

    test('for a level and a place only against an earlier look', () {
      expect(seen(place: 1).since(null), isNull);
      expect(seen(level: 4).since(seen()), TodoCheerKind.level);
      expect(seen(place: 1).since(seen(place: 2)), TodoCheerKind.place);
      expect(seen(place: 1).since(seen()), isNull);
    });

    test('never for less', () {
      expect(seen(level: 2, place: 3).since(seen(place: 1)), isNull);
      // Everyone starts over on Monday.
      expect(
        seen(place: 1).since(seen(week: DateTime(2026, 12, 7), place: 3)),
        isNull,
      );
    });

    test('reads back, and takes nothing else for it', () {
      final one = seen(goal: true, place: 2);
      expect(TodoSeen.fromJson(one.toJson()), one);
      expect(TodoSeen.fromJson({'week': 'x', 'level': 1}), isNull);
      expect(TodoSeen.fromJson(null), isNull);
    });
  });

  final podium = find.byKey(const ValueKey('todo-podium'));
  final standing = find.byKey(const ValueKey('todo-board-standing'));
  Finder inStanding(String text) => find.descendant(
    of: standing,
    matching: find.textContaining(text),
    matchRoot: true,
  );

  for (final design in WeftDesign.values) {
    group(design.id, () {
      testWidgets('alone, not sharing: own weeks and a quiet offer', (
        tester,
      ) async {
        final stores = boardStores();
        await pumpBoard(tester, stores: stores, design: design);
        expect(find.byKey(const ValueKey('todo-best-weeks')), findsOneWidget);
        expect(standing, findsNothing);
        expect(find.byKey(const ValueKey('todo-place-bar')), findsNothing);
        final offer = find.text(en.todoSharingSettings);
        await tester.ensureVisible(offer);
        await tester.tap(offer);
        await tester.pumpAndSettle();
        // The switch there is what decides, and it is in view.
        final share = find.byKey(const ValueKey('todo-share'));
        expect(share.hitTestable(), findsOneWidget);
        expect(tester.widget<MoreTile>(share).value, isFalse);
        expect(
          stores.settings.getBool(TodoGamificationSettings.share),
          isFalse,
        );
      });

      testWidgets('alone, sharing: an invitation', (tester) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          design: design,
        );
        expect(find.text(en.todoLeaderboardEmpty), findsOneWidget);
        expect(find.text(en.todoInvite), findsOneWidget);
        expect(standing, findsNothing);
      });

      testWidgets('nothing done yet', (tester) async {
        await pumpBoard(tester, stores: WeftStores.inMemory(), design: design);
        expect(find.text(en.todoStatsEmpty), findsOneWidget);
        expect(find.text(en.todoPointsRule), findsOneWidget);
        expect(find.byKey(const ValueKey('todo-stats-chart')), findsNothing);
        expect(find.byType(BoardConfetti), findsNothing);
        expect(
          find.text(en.todoPlaceFree),
          podium.evaluate().isEmpty ? findsNothing : findsNWidgets(3),
        );
      });

      testWidgets('two people', (tester) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          people: BoardPeers.one,
          design: design,
        );
        expect(inStanding(en.todoStandingBehind(4, 'Nora Lind')), findsOne);
        expect(find.text(en.todoInvite), findsNothing);
      });

      testWidgets('ties share a place', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          people: BoardPeers.ties,
          design: design,
          size: const Size(390, 2600),
        );
        for (final (place, name) in [
          (1, 'Nora Lind'),
          (1, 'Theo Falk'),
          (3, 'Sofia Brandt'),
          (3, 'Emil Haug'),
          (5, en.todoLeaderboardYou),
        ]) {
          expect(
            find.bySemanticsLabel(
              RegExp('^${en.todoPlace(place)}[,\n\\s]+$name'),
            ),
            findsOneWidget,
            reason: name,
          );
        }
        semantics.dispose();
      });

      testWidgets('nobody has points this week', (tester) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true, thisWeek: false),
          people: BoardPeers.asleep,
          design: design,
        );
        expect(inStanding(en.todoStandingZero), findsOneWidget);
        expect(podium, findsNothing);
      });

      testWidgets('many: the own row among a few, the rest on a tap', (
        tester,
      ) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          people: BoardPeers.many,
          design: design,
          size: const Size(390, 3200),
        );
        expect(find.byKey(const ValueKey('todo-board-own')), findsOneWidget);
        final few = find.byType(BoardRow).evaluate().length;
        await tester.tap(find.byKey(const ValueKey('todo-board-all')));
        await tester.pumpAndSettle();
        expect(find.byType(BoardRow).evaluate().length, greaterThan(few));
        expect(find.byKey(const ValueKey('todo-board-own')), findsOneWidget);
        expect(find.byKey(const ValueKey('todo-board-all')), findsNothing);
      });

      testWidgets('long names and no pictures, up to double text', (
        tester,
      ) async {
        for (final locale in weftSupportedLocales) {
          for (final scale in const [1.0, 2.0]) {
            await pumpBoard(
              tester,
              stores: boardStores(share: true),
              people: BoardPeers.longNames,
              design: design,
              pictures: false,
              size: const Size(320, 700),
              variant: WeftGoldenVariant(
                name: 'x',
                locale: locale,
                textScale: scale,
              ),
            );
            expect(tester.takeException(), isNull, reason: '$locale $scale');
          }
        }
      });

      testWidgets('the own place stays in view', (tester) async {
        await pumpBoard(
          tester,
          stores: boardStores(share: true),
          people: BoardPeers.few,
          design: design,
        );
        final bar = find.byKey(const ValueKey('todo-place-bar'));
        await tester.ensureVisible(standing);
        await tester.pumpAndSettle();
        expect(bar.hitTestable(), findsNothing);
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1800),
        );
        await tester.pumpAndSettle();
        expect(bar.hitTestable(), findsOneWidget);
        await tester.tap(bar);
        await tester.pumpAndSettle();
        expect(bar.hitTestable(), findsNothing);
        expect(standing.hitTestable(), findsOneWidget);
      });

      for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
        testWidgets('meets the accessibility guidelines, ${mode.name}', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          for (final people in [BoardPeers.few, const <BoardPeer>[]]) {
            await pumpBoard(
              tester,
              stores: boardStores(share: people.isNotEmpty, goal: 10),
              people: people,
              design: design,
              mode: mode,
              size: const Size(390, 3200),
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await atPhoneDensity(tester);
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
          semantics.dispose();
        });
      }
    });
  }

  testWidgets('cheers once', (tester) async {
    final stores = boardStores(goal: 10);
    await pumpBoard(tester, stores: stores);
    expect(find.text(en.todoCheerGoal), findsOneWidget);
    expect(find.byType(BoardConfetti), findsOneWidget);
    await pumpBoard(tester, stores: stores);
    expect(find.text(en.todoCheerGoal), findsNothing);
    expect(find.byType(BoardConfetti), findsNothing);
  });

  testWidgets('cheers for a better place', (tester) async {
    final stores = boardStores(share: true, goal: 50);
    await pumpBoard(tester, stores: stores, people: BoardPeers.few);
    expect(find.byType(BoardCheer), findsNothing);
    await pumpBoard(
      tester,
      stores: stores,
      people: [
        boardPeer('nora', 'Nora Lind', 26),
        boardPeer('theo', 'Theo Falk', 3),
      ],
    );
    expect(find.text(en.todoCheerPlace(2)), findsOneWidget);
  });

  testWidgets('nothing moves with reduced motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    for (final design in WeftDesign.values) {
      await pumpBoard(
        tester,
        stores: boardStores(share: true, goal: 10),
        people: BoardPeers.few,
        design: design,
        reduceMotion: true,
        settle: false,
      );
      // The providers' first values, then nothing left to run.
      await tester.pump();
      expect(find.byType(BoardConfetti), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0, reason: design.id);
    }
  });

  testWidgets('the deck brings one thing after the other', (tester) async {
    await pumpBoard(tester, stores: boardStores(), design: WeftDesign.now);
    final next = find.byKey(const ValueKey('todo-board-next'));
    for (final text in [
      en.todoStreakInRow(3),
      en.todoStatsLevel(3),
      en.todoBadgeStreak,
    ]) {
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text(text), findsWidgets);
    }
  });
}
