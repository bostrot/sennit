import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'todo_item.dart';

/// The extra point a to-do with a due day earns when it is done by then.
const int kTodoOnTimeBonus = 1;

/// The weekly goal, in points, until the user sets their own.
const int kTodoDefaultWeeklyGoal = 20;

/// The smallest and largest weekly goal the settings offer.
const int kTodoMinWeeklyGoal = 5;
const int kTodoMaxWeeklyGoal = 200;

/// One finished to-do, as the statistics remember it.
///
/// Kept apart from the list (see `TodoStore.logPrefix`), so clearing done
/// entries or deleting one tidies the list without taking its points away.
/// Holds what the statistics need and nothing else: no title.
@immutable
class TodoCompletion {
  const TodoCompletion({
    required this.id,
    required this.at,
    this.difficulty = kTodoDefaultDifficulty,
    this.due,
    this.chatId,
    this.chatTitle,
  });

  /// The completion of [item], or null while it is open.
  static TodoCompletion? of(TodoItem item) {
    if (!item.done) return null;
    return TodoCompletion(
      id: item.id,
      at: item.doneAt ?? item.createdAt,
      difficulty: item.effectiveDifficulty,
      due: item.due,
      chatId: item.chatId,
      chatTitle: item.chatTitle,
    );
  }

  /// The entry's id, which is also its row's.
  final String id;

  /// When it was ticked off.
  final DateTime at;

  final int difficulty;

  /// The day it was due, date only; null when it had none.
  final DateTime? due;

  /// The conversation it came from, when it came from one.
  final String? chatId;
  final String? chatTitle;

  /// The day it was done, local midnight.
  DateTime get day => dateOnly(at);

  /// Whether it had a day and was done on or before it.
  bool get onTime => due != null && !day.isAfter(dateOnly(due!));

  /// Whether it had a day and was done after it.
  bool get late => due != null && day.isAfter(dateOnly(due!));

  /// What it is worth: its difficulty, and [kTodoOnTimeBonus] when it was
  /// done by its day.
  int get points => difficulty + (onTime ? kTodoOnTimeBonus : 0);

  Map<String, Object?> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'difficulty': difficulty,
    if (due != null) 'due': formatTodoDate(due!),
    if (chatId != null) 'chat': chatId,
    if (chatTitle != null) 'chat_title': chatTitle,
  };

  /// Null for anything that is not a completion — never throws.
  static TodoCompletion? fromJson(String id, Object? json) {
    if (json is! Map || id.isEmpty) return null;
    final at = json['at'] is String
        ? DateTime.tryParse(json['at'] as String)?.toLocal()
        : null;
    if (at == null) return null;
    return TodoCompletion(
      id: id,
      at: at,
      difficulty:
          todoDifficultyFrom(json['difficulty']) ?? kTodoDefaultDifficulty,
      due: json['due'] is String ? parseTodoDate(json['due'] as String) : null,
      chatId: json['chat'] is String ? json['chat'] as String : null,
      chatTitle: json['chat_title'] is String
          ? json['chat_title'] as String
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TodoCompletion &&
      other.id == id &&
      other.at == at &&
      other.difficulty == difficulty &&
      other.due == due &&
      other.chatId == chatId &&
      other.chatTitle == chatTitle;

  @override
  int get hashCode => Object.hash(id, at, difficulty, due, chatId, chatTitle);
}

/// [time]'s day, local midnight.
DateTime dateOnly(DateTime time) => DateTime(time.year, time.month, time.day);

/// The Monday of [time]'s week, local midnight.
DateTime weekStart(DateTime time) =>
    DateTime(time.year, time.month, time.day - (time.weekday - 1));

/// The first of [time]'s month.
DateTime monthStart(DateTime time) => DateTime(time.year, time.month);

/// How the chart groups completions.
enum TodoStatsPeriod { day, week, month }

/// One bar of the chart: what was done from [start] to the next one.
@immutable
class TodoStatsBucket {
  const TodoStatsBucket({
    required this.start,
    required this.count,
    required this.points,
    this.easyPoints = 0,
    this.mediumPoints = 0,
  });

  final DateTime start;
  final int count;
  final int points;

  /// Of [points], those from to-dos of difficulty 1, those of 2 and the rest.
  final int easyPoints;
  final int mediumPoints;
  int get hardPoints => points - easyPoints - mediumPoints;

  @override
  bool operator ==(Object other) =>
      other is TodoStatsBucket &&
      other.start == start &&
      other.count == count &&
      other.points == points &&
      other.easyPoints == easyPoints &&
      other.mediumPoints == mediumPoints;

  @override
  int get hashCode =>
      Object.hash(start, count, points, easyPoints, mediumPoints);

  @override
  String toString() => 'TodoStatsBucket($start, $count, $points)';
}

/// What was done for one conversation — or, with a null [chatId], what the
/// user added themselves.
@immutable
class TodoChatTally {
  const TodoChatTally({
    required this.chatId,
    required this.chatTitle,
    required this.count,
    required this.points,
  });

  final String? chatId;
  final String? chatTitle;
  final int count;
  final int points;
}

/// A level and how far it is to the next.
@immutable
class TodoLevel {
  const TodoLevel({required this.level, required this.from, required this.to});

  /// The level for [points]: 1 to start with, then one more at 10, 40, 90,
  /// 160… points — each level takes a little longer than the last.
  factory TodoLevel.of(int points) {
    final level = 1 + math.sqrt(math.max(0, points) / 10).floor();
    return TodoLevel(
      level: level,
      from: pointsForLevel(level),
      to: pointsForLevel(level + 1),
    );
  }

  /// The points at which [level] starts.
  static int pointsForLevel(int level) => 10 * (level - 1) * (level - 1);

  final int level;

  /// The points this level started at.
  final int from;

  /// The points the next level starts at.
  final int to;

  /// How far [points] are through this level, 0 to 1.
  double progress(int points) =>
      ((points - from) / (to - from)).clamp(0, 1).toDouble();
}

/// The numbers the statistics screen and the leaderboard show, worked out
/// from the completion log.
@immutable
class TodoStats {
  const TodoStats._({
    required this.log,
    required this.now,
    required this.weeklyGoal,
    required this.totalPoints,
    required this.weekPoints,
    required this.weekDone,
    required this.currentStreak,
    required this.bestStreak,
    required this.onTime,
    required this.late,
  });

  /// The statistics of [log] as of [now].
  factory TodoStats.of(
    Iterable<TodoCompletion> log, {
    required DateTime now,
    int weeklyGoal = kTodoDefaultWeeklyGoal,
  }) {
    final entries = log.toList()..sort((a, b) => a.at.compareTo(b.at));
    final thisWeek = weekStart(now);
    var total = 0;
    var week = 0;
    var weekDone = 0;
    var onTime = 0;
    var late = 0;
    for (final entry in entries) {
      total += entry.points;
      if (!entry.day.isBefore(thisWeek)) {
        week += entry.points;
        weekDone++;
      }
      if (entry.onTime) onTime++;
      if (entry.late) late++;
    }
    final (:current, :best) = todoStreaks(
      entries.map((e) => e.day),
      today: dateOnly(now),
    );
    return TodoStats._(
      log: List.unmodifiable(entries),
      now: now,
      weeklyGoal: weeklyGoal,
      totalPoints: total,
      weekPoints: week,
      weekDone: weekDone,
      currentStreak: current,
      bestStreak: best,
      onTime: onTime,
      late: late,
    );
  }

  /// Every completion, oldest first.
  final List<TodoCompletion> log;
  final DateTime now;
  final int weeklyGoal;

  final int totalPoints;

  /// Points since Monday.
  final int weekPoints;

  /// To-dos done since Monday.
  final int weekDone;

  /// Days in a row, up to today or yesterday, with at least one to-do done.
  final int currentStreak;

  /// The longest such run ever.
  final int bestStreak;

  /// Done by their due day.
  final int onTime;

  /// Done after it.
  final int late;

  int get totalDone => log.length;

  bool get isEmpty => log.isEmpty;

  TodoLevel get level => TodoLevel.of(totalPoints);

  /// How far this week is towards [weeklyGoal], 0 to 1.
  double get weekProgress =>
      weeklyGoal <= 0 ? 0 : (weekPoints / weeklyGoal).clamp(0, 1).toDouble();

  bool get weeklyGoalReached => weeklyGoal > 0 && weekPoints >= weeklyGoal;

  /// The last [count] days, weeks or months, oldest first, the current one
  /// last — every one of them, empty ones too, so the chart keeps its gaps.
  List<TodoStatsBucket> buckets(TodoStatsPeriod period, {int count = 7}) {
    DateTime startOf(DateTime time) => switch (period) {
      TodoStatsPeriod.day => dateOnly(time),
      TodoStatsPeriod.week => weekStart(time),
      TodoStatsPeriod.month => monthStart(time),
    };
    DateTime back(DateTime start, int steps) => switch (period) {
      TodoStatsPeriod.day => DateTime(
        start.year,
        start.month,
        start.day - steps,
      ),
      TodoStatsPeriod.week => DateTime(
        start.year,
        start.month,
        start.day - 7 * steps,
      ),
      TodoStatsPeriod.month => DateTime(start.year, start.month - steps),
    };
    final current = startOf(now);
    final starts = [for (var i = count - 1; i >= 0; i--) back(current, i)];
    final counts = {for (final s in starts) s: 0};
    final points = {for (final s in starts) s: 0};
    final easy = {for (final s in starts) s: 0};
    final medium = {for (final s in starts) s: 0};
    for (final entry in log) {
      final start = startOf(entry.at);
      if (!counts.containsKey(start)) continue;
      counts[start] = counts[start]! + 1;
      points[start] = points[start]! + entry.points;
      if (entry.difficulty <= 1) easy[start] = easy[start]! + entry.points;
      if (entry.difficulty == 2) medium[start] = medium[start]! + entry.points;
    }
    return [
      for (final s in starts)
        TodoStatsBucket(
          start: s,
          count: counts[s]!,
          points: points[s]!,
          easyPoints: easy[s]!,
          mediumPoints: medium[s]!,
        ),
    ];
  }

  /// What was done per conversation, the most points first; the to-dos the
  /// user added themselves under a null chat.
  List<TodoChatTally> byChat() {
    final counts = <String?, int>{};
    final points = <String?, int>{};
    final titles = <String?, String?>{};
    for (final entry in log) {
      final key = entry.chatId;
      counts[key] = (counts[key] ?? 0) + 1;
      points[key] = (points[key] ?? 0) + entry.points;
      // The newest title wins: a chat renamed since keeps one row.
      titles[key] = entry.chatTitle ?? titles[key];
    }
    final tallies = [
      for (final key in counts.keys)
        TodoChatTally(
          chatId: key,
          chatTitle: titles[key],
          count: counts[key]!,
          points: points[key]!,
        ),
    ];
    tallies.sort((a, b) {
      final byPoints = b.points.compareTo(a.points);
      return byPoints != 0 ? byPoints : b.count.compareTo(a.count);
    });
    return tallies;
  }
}

/// The current and the best run of consecutive [days], as of [today].
///
/// The current run counts back from today, or from yesterday when nothing is
/// done yet today — a streak is not lost before the day is over.
({int current, int best}) todoStreaks(
  Iterable<DateTime> days, {
  required DateTime today,
}) {
  final set = {for (final d in days) dateOnly(d)};
  if (set.isEmpty) return (current: 0, best: 0);
  DateTime previous(DateTime day) => DateTime(day.year, day.month, day.day - 1);

  var best = 0;
  for (final day in set) {
    // Only count runs from their first day.
    if (set.contains(previous(day))) continue;
    var length = 0;
    var cursor = day;
    while (set.contains(cursor)) {
      length++;
      cursor = DateTime(cursor.year, cursor.month, cursor.day + 1);
    }
    best = math.max(best, length);
  }

  final start = dateOnly(today);
  var cursor = set.contains(start) ? start : previous(start);
  var current = 0;
  while (set.contains(cursor)) {
    current++;
    cursor = previous(cursor);
  }
  return (current: current, best: best);
}
