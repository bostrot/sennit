/// Points, streaks, levels and the chart, from the completion log; how the
/// list keeps that log; difficulty, by the assistant, the AI and by hand; and
/// the switches that decide whether any of it shows or is shared.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/show_more.dart';
import 'package:weft/app/ai_features.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/todo/todo_card.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/features/todo/todo_stats_screen.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_difficulty.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_stats.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

TodoCompletion done(
  String id,
  DateTime at, {
  int difficulty = 2,
  DateTime? due,
  String? chatId,
  String? chatTitle,
}) => TodoCompletion(
  id: id,
  at: at,
  difficulty: difficulty,
  due: due,
  chatId: chatId,
  chatTitle: chatTitle,
);

void main() {
  // A Wednesday.
  final now = DateTime(2026, 12, 16, 18);

  group('points', () {
    test('are the difficulty, plus one when done by the due day', () {
      expect(done('a', now, difficulty: 3).points, 3);
      expect(
        done('b', now, difficulty: 3, due: DateTime(2026, 12, 16)).points,
        4,
      );
      expect(
        done('c', now, difficulty: 3, due: DateTime(2026, 12, 15)).points,
        3,
      );
    });

    test('on time and late count only to-dos with a day', () {
      final stats = TodoStats.of([
        done('a', now, due: DateTime(2026, 12, 20)),
        done('b', now, due: DateTime(2026, 12, 1)),
        done('c', now, due: DateTime(2026, 12, 2)),
        done('d', now),
      ], now: now);
      expect(stats.onTime, 1);
      expect(stats.late, 2);
      expect(stats.totalDone, 4);
    });

    test('total, this week and the weekly goal', () {
      final stats = TodoStats.of(
        [
          // Last Sunday: not this week.
          done('a', DateTime(2026, 12, 13, 9), difficulty: 5),
          // Monday and today.
          done('b', DateTime(2026, 12, 14, 9), difficulty: 4),
          done('c', now, difficulty: 1),
        ],
        now: now,
        weeklyGoal: 10,
      );
      expect(stats.totalPoints, 10);
      expect(stats.weekPoints, 5);
      expect(stats.weekDone, 2);
      expect(stats.weekProgress, 0.5);
      expect(stats.weeklyGoalReached, isFalse);
    });

    test('levels take a little longer each time', () {
      expect(TodoLevel.of(0).level, 1);
      expect(TodoLevel.of(9).level, 1);
      expect(TodoLevel.of(10).level, 2);
      expect(TodoLevel.of(39).level, 2);
      expect(TodoLevel.of(40).level, 3);
      expect(TodoLevel.of(90).level, 4);
      final level = TodoLevel.of(25);
      expect(level.from, 10);
      expect(level.to, 40);
      expect(level.progress(25), 0.5);
    });
  });

  group('streaks', () {
    final today = DateTime(2026, 12, 16);
    DateTime day(int d) => DateTime(2026, 12, d, 12);

    test('nothing done is no streak', () {
      expect(todoStreaks(const [], today: today), (current: 0, best: 0));
    });

    test('count back from today', () {
      expect(todoStreaks([day(14), day(15), day(16)], today: today), (
        current: 3,
        best: 3,
      ));
    });

    test('are not lost before today is over', () {
      expect(todoStreaks([day(14), day(15)], today: today), (
        current: 2,
        best: 2,
      ));
    });

    test('end with a day missed, and the best one is remembered', () {
      expect(
        todoStreaks([day(1), day(2), day(3), day(4), day(14)], today: today),
        (current: 0, best: 4),
      );
    });

    test('count a day once, however much was done', () {
      expect(
        todoStreaks([
          day(16),
          day(16),
          DateTime(2026, 12, 16, 23),
        ], today: today),
        (current: 1, best: 1),
      );
    });

    test('run across a month and a clock change', () {
      expect(
        todoStreaks([
          DateTime(2026, 10, 24, 9),
          DateTime(2026, 10, 25, 9),
          DateTime(2026, 10, 26, 9),
          DateTime(2026, 10, 31, 9),
          DateTime(2026, 11, 1, 9),
        ], today: DateTime(2026, 11, 1)),
        (current: 2, best: 3),
      );
    });
  });

  group('chart', () {
    test('keeps empty days, the current one last', () {
      final stats = TodoStats.of([
        done('a', now, difficulty: 3),
        done('b', DateTime(2026, 12, 14, 8), difficulty: 1),
        // Too old for the chart.
        done('c', DateTime(2026, 11, 1), difficulty: 5),
      ], now: now);
      final days = stats.buckets(TodoStatsPeriod.day, count: 3);
      expect(days, [
        TodoStatsBucket(
          start: DateTime(2026, 12, 14),
          count: 1,
          points: 1,
          easyPoints: 1,
        ),
        TodoStatsBucket(start: DateTime(2026, 12, 15), count: 0, points: 0),
        TodoStatsBucket(start: DateTime(2026, 12, 16), count: 1, points: 3),
      ]);
    });

    test('groups by week from Monday and by month', () {
      final stats = TodoStats.of([
        done('a', now),
        done('b', DateTime(2026, 12, 13)),
        done('c', DateTime(2026, 11, 3)),
      ], now: now);
      final weeks = stats.buckets(TodoStatsPeriod.week, count: 2);
      expect(weeks.map((b) => b.start), [
        DateTime(2026, 12, 7),
        DateTime(2026, 12, 14),
      ]);
      expect(weeks.map((b) => b.count), [1, 1]);
      final months = stats.buckets(TodoStatsPeriod.month, count: 2);
      expect(months.map((b) => b.start), [
        DateTime(2026, 11),
        DateTime(2026, 12),
      ]);
      expect(months.map((b) => b.count), [1, 2]);
    });

    test('tallies by chat, the most points first', () {
      final stats = TodoStats.of([
        done('a', now, chatId: '!anna', chatTitle: 'Anna', difficulty: 1),
        done('b', now, chatId: '!ben', chatTitle: 'Ben', difficulty: 4),
        done('c', now, chatId: '!anna', chatTitle: 'Anna', difficulty: 1),
        done('d', now, difficulty: 2),
      ], now: now);
      final tallies = stats.byChat();
      expect(tallies.map((t) => t.chatTitle), ['Ben', 'Anna', null]);
      expect(tallies.map((t) => t.count), [1, 2, 1]);
    });
  });

  group('difficulty', () {
    test('is kept on the entry, 1 to 5 only', () {
      final item = TodoItem(
        id: 'x',
        title: 'Move house',
        createdAt: DateTime(2026),
        difficulty: 5,
      );
      final back = TodoItem.fromJson(item.toJson())!;
      expect(back.difficulty, 5);
      expect(
        TodoItem.fromJson({...item.toJson(), 'difficulty': 9})!.difficulty,
        isNull,
      );
      expect(
        TodoItem.fromJson(
          {...item.toJson()}..remove('difficulty'),
        )!.effectiveDifficulty,
        kTodoDefaultDifficulty,
      );
    });

    test('comes with what the assistant adds', () {
      final changes = parseTodoChanges(
        '{"add": [{"title": "Send the photos", "difficulty": 1}, '
        '{"title": "Paint the hall", "difficulty": "4"}, '
        '{"title": "Call Mia", "difficulty": 12}]}',
      );
      expect(changes.add.map((p) => p.difficulty), [1, 4, null]);
    });

    test('is read from the rating answer', () {
      expect(parseTodoDifficulty('{"difficulty": 3}'), 3);
      expect(parseTodoDifficulty('<think>hm</think>{"difficulty": 5}'), 5);
      expect(parseTodoDifficulty('2'), 2);
      expect(parseTodoDifficulty('{"difficulty": 0}'), isNull);
      expect(parseTodoDifficulty('hard'), isNull);
    });
  });

  group('the list keeps the log', () {
    ProviderContainer containerFor(
      WeftStores stores, {
      List<Override> overrides = const [],
    }) {
      final container = ProviderContainer(
        overrides: [storesProvider.overrideWithValue(stores), ...overrides],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('a tick counts, an untick takes it back', () {
      final stores = WeftStores.inMemory();
      final container = containerFor(stores);
      final list = container.read(todoListProvider.notifier);
      final item = list.add('Buy milk', difficulty: 3)!;
      expect(container.read(todoStatsProvider).totalPoints, 0);

      list.setDone(item.id, done: true);
      expect(container.read(todoStatsProvider).totalPoints, 3);
      expect(container.read(todoStatsProvider).currentStreak, 1);

      list.setDone(item.id, done: false);
      expect(container.read(todoStatsProvider).totalPoints, 0);
    });

    test('clearing done entries keeps their points', () {
      final stores = WeftStores.inMemory();
      final container = containerFor(stores);
      final list = container.read(todoListProvider.notifier);
      final item = list.add('Buy milk')!;
      list.setDone(item.id, done: true);
      expect(list.clearDone(), 1);
      expect(container.read(todoListProvider), isEmpty);
      expect(container.read(todoStatsProvider).totalDone, 1);
      // No title in the log.
      final row = stores.settings.getString(
        '${TodoStore.logPrefix}${item.id}',
      )!;
      expect(row, isNot(contains('milk')));
    });

    test('changing a finished entry\'s difficulty changes its points', () {
      final stores = WeftStores.inMemory();
      final container = containerFor(stores);
      final list = container.read(todoListProvider.notifier);
      final item = list.add('Paint the hall')!;
      list.setDone(item.id, done: true);
      expect(container.read(todoStatsProvider).totalPoints, 2);
      list.setDifficulty(item.id, 5);
      expect(container.read(todoStatsProvider).totalPoints, 5);
      list.edit(item.id, title: 'Paint the hall', difficulty: 4);
      expect(container.read(todoStatsProvider).totalPoints, 4);
    });

    test('entries done before the log existed are counted once', () {
      final stores = WeftStores.inMemory();
      TodoStore.put(
        stores.settings,
        TodoItem(
          id: 'old',
          title: 'Old one',
          createdAt: DateTime(2026, 12, 1),
          done: true,
          doneAt: DateTime(2026, 12, 2),
        ),
      );
      expect(TodoStore.readLog(stores.settings), isEmpty);
      expect(TodoStore.migrate(stores.settings), isTrue);
      expect(TodoStore.readLog(stores.settings).single.id, 'old');
      expect(TodoStore.migrate(stores.settings), isFalse);
    });

    test('a reset forgets everything and does not count it again', () {
      final stores = WeftStores.inMemory();
      final container = containerFor(stores);
      final list = container.read(todoListProvider.notifier);
      final item = list.add('Buy milk')!;
      list.setDone(item.id, done: true);
      TodoStore.clearLog(
        stores.settings,
        now: DateTime.now().add(const Duration(seconds: 1)),
      );
      TodoStore.migrate(stores.settings);
      expect(TodoStore.readLog(stores.settings), isEmpty);
    });

    test('the assistant\'s difficulty lands on its entry', () {
      final stores = WeftStores.inMemory();
      final container = containerFor(stores);
      const chat = Chat(id: '!anna', title: 'Anna', sources: []);
      container
          .read(todoListProvider.notifier)
          .applyChanges(
            chat,
            const TodoChanges(
              add: [TodoProposal(title: 'Send the photos', difficulty: 1)],
            ),
          );
      expect(container.read(todoListProvider).single.difficulty, 1);
    });

    group('the AI rates a typed entry', () {
      List<Override> rating(int? answer, List<String> asked) => [
        todoDifficultyEstimatorProvider.overrideWithValue((title) async {
          asked.add(title);
          return answer;
        }),
        aiFeatureOnProvider(
          AiFeatureSwitch.todoDifficulty,
        ).overrideWithValue(true),
      ];

      test('when points and the rating are on', () async {
        final asked = <String>[];
        final container = containerFor(
          WeftStores.inMemory(),
          overrides: rating(4, asked),
        );
        final item = container.read(todoListProvider.notifier).add('Paint')!;
        await pumpEventQueue();
        expect(asked, ['Paint']);
        expect(container.read(todoListProvider).single.id, item.id);
        expect(container.read(todoListProvider).single.difficulty, 4);
      });

      test('not over a difficulty set by hand meanwhile', () async {
        final asked = <String>[];
        final container = containerFor(
          WeftStores.inMemory(),
          overrides: rating(4, asked),
        );
        final list = container.read(todoListProvider.notifier);
        final item = list.add('Paint')!;
        list.setDifficulty(item.id, 1);
        await pumpEventQueue();
        expect(container.read(todoListProvider).single.difficulty, 1);
      });

      test('not with points off', () async {
        final asked = <String>[];
        final stores = WeftStores.inMemory();
        stores.settings.setBool(TodoGamificationSettings.enabled, value: false);
        final container = containerFor(stores, overrides: rating(4, asked));
        container.read(todoListProvider.notifier).add('Paint');
        await pumpEventQueue();
        expect(asked, isEmpty);
        expect(container.read(todoListProvider).single.difficulty, isNull);
      });
    });
  });

  group('the switches', () {
    test('points are on and sharing off until chosen', () {
      final prefs = TodoGamificationPrefs.of(WeftStores.inMemory().settings);
      expect(prefs.enabled, isTrue);
      expect(prefs.share, isFalse);
      expect(prefs.weeklyGoal, kTodoDefaultWeeklyGoal);
    });

    test('sharing needs points on', () {
      final settings = WeftStores.inMemory().settings
        ..setBool(TodoGamificationSettings.share, value: true);
      expect(TodoGamificationPrefs.of(settings).share, isTrue);
      settings.setBool(TodoGamificationSettings.enabled, value: false);
      final prefs = TodoGamificationPrefs.of(settings);
      expect(prefs.shareChoice, isTrue);
      expect(prefs.share, isFalse);
    });

    test('the weekly goal stays in range', () {
      final settings = WeftStores.inMemory().settings
        ..setString(TodoGamificationSettings.weeklyGoal, '100000');
      expect(TodoGamificationPrefs.of(settings).weeklyGoal, kTodoMaxWeeklyGoal);
    });

    test('they sync with the list to the user\'s other devices', () {
      expect(TodoGamificationSettings.enabled, startsWith('todo.'));
      expect(TodoGamificationSettings.share, startsWith('todo.'));
      expect(TodoStore.logPrefix, startsWith('todo.'));
    });

    test('the leaderboard is empty while not sharing', () async {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(WeftStores.inMemory()),
          todoScoreChannelProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      // Listened to, as the statistics screen does: Riverpod pauses a stream
      // nobody listens to.
      container.listen(todoLeaderboardProvider, (_, _) {});
      expect(await container.read(todoLeaderboardProvider.future), isEmpty);
    });

    test('the leaderboard ranks by this week, then by all points', () {
      final monday = DateTime(2026, 12, 14);
      TodoScore score(int week, int total, {DateTime? at}) => TodoScore(
        week: at ?? monday,
        weekPoints: week,
        totalPoints: total,
        level: 1,
        streak: 0,
      );
      final rows = rankTodoLeaderboard(
        own: score(10, 50),
        peers: [
          TodoScorePeer(userId: '@a:x', roomId: '!a', score: score(12, 20)),
          // Counted last week: none of it is this week's.
          TodoScorePeer(
            userId: '@b:x',
            roomId: '!b',
            score: score(30, 300, at: DateTime(2026, 12, 7)),
          ),
          TodoScorePeer(userId: '@c:x', roomId: '!c', score: score(10, 50)),
        ],
        now: now,
      );
      expect(rows.map((r) => r.isSelf ? 'me' : r.userId), [
        '@a:x',
        'me',
        '@c:x',
        '@b:x',
      ]);
    });
  });

  group('screens', () {
    final en = lookupAppL10n(const Locale('en'));

    Future<WeftStores> pump(
      WidgetTester tester,
      Widget home, {
      WeftStores? stores,
    }) async {
      final s = stores ?? WeftStores.inMemory();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(s),
            todoScoreChannelProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: home,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return s;
    }

    testWidgets('points off hides every number', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings.setBool(TodoGamificationSettings.enabled, value: false);
      TodoStore.put(
        stores.settings,
        TodoItem(id: 'a', title: 'Buy milk', createdAt: DateTime(2026)),
      );
      await pump(tester, const TodoScreen(), stores: stores);
      expect(find.byKey(const ValueKey('todo-stats')), findsNothing);
      expect(find.byKey(const ValueKey('todo-points-summary')), findsNothing);
      expect(find.byType(TodoEffortDots), findsNothing);
    });

    testWidgets('points on show the difficulty and open the statistics', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      TodoStore.put(
        stores.settings,
        TodoItem(
          id: 'a',
          title: 'Paint the hall',
          createdAt: DateTime(2026),
          difficulty: 4,
        ),
      );
      await pump(tester, const TodoScreen(), stores: stores);
      expect(
        tester.widget<TodoEffortDots>(find.byType(TodoEffortDots)).effort,
        4,
      );

      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('todo-stats')));
      await tester.pumpAndSettle();
      expect(find.byType(TodoStatsScreen), findsOneWidget);
      expect(find.text(en.todoStatsLevel(1)), findsOneWidget);
      expect(find.byKey(const ValueKey('todo-stats-chart')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('todo-leaderboard-off')),
        200,
      );
      expect(find.text(en.todoLeaderboardOff), findsOneWidget);
    });

    testWidgets('the difficulty can be changed by hand', (tester) async {
      final stores = WeftStores.inMemory();
      TodoStore.put(
        stores.settings,
        TodoItem(id: 'a', title: 'Paint the hall', createdAt: DateTime(2026)),
      );
      await pump(tester, const TodoScreen(), stores: stores);
      await tester.tap(find.byTooltip(en.todoEditTitle));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5'));
      await tester.pumpAndSettle();
      expect(find.text(en.todoDifficulty5), findsOneWidget);
      await tester.tap(find.text(en.commonSave));
      await tester.pumpAndSettle();
      expect(TodoStore.read(stores.settings).single.difficulty, 5);
    });

    testWidgets('sharing can only be switched on with points on', (
      tester,
    ) async {
      final stores = await pump(tester, const TodoScreen());
      await tester.tap(find.byTooltip(en.todoSettingsTooltip));
      await tester.pumpAndSettle();

      final share = find.byKey(const ValueKey('todo-share'));
      MoreTile tile() => tester.widget<MoreTile>(share);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('todo-gamification')),
            )
            .value,
        isTrue,
      );
      expect(tile().value, isFalse);
      expect(tile().onChanged, isNotNull);

      await tester.ensureVisible(share);
      await tester.tap(
        find.descendant(of: share, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(stores.settings.getBool(TodoGamificationSettings.share), isTrue);

      await tester.ensureVisible(
        find.byKey(const ValueKey('todo-gamification')),
      );
      await tester.tap(find.byKey(const ValueKey('todo-gamification')));
      await tester.pumpAndSettle();
      expect(tile().value, isFalse);
      expect(tile().onChanged, isNull);
      expect(find.text(en.todoShareNeedsGamification), findsOneWidget);
    });
  });

  test('the log row reads back', () {
    final entry = done(
      'x',
      DateTime(2026, 12, 16, 9),
      difficulty: 4,
      due: DateTime(2026, 12, 17),
      chatId: '!anna',
      chatTitle: 'Anna',
    );
    final back = TodoCompletion.fromJson(
      'x',
      jsonDecode(jsonEncode(entry.toJson())),
    );
    expect(back, entry);
    expect(TodoCompletion.fromJson('x', {'at': 'nope'}), isNull);
  });

  test('a store with only the list still has statistics', () {
    final settings = WeftStores.inMemory().settings;
    expect(TodoStore.readLog(settings), isEmpty);
  });
}
