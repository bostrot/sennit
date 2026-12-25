import 'package:flutter/foundation.dart';

import 'todo_stats.dart';

/// The place of every row of a board whose points are [points], the most
/// first: the same points share a place, and the next one counts on (1, 1, 3).
///
/// Null for no points: a place is something earned, not where someone is left
/// standing.
List<int?> todoPlaces(List<int> points) {
  final places = <int?>[];
  for (final (index, value) in points.indexed) {
    places.add(
      value <= 0
          ? null
          : index > 0 && points[index - 1] == value
          ? places.last
          : index + 1,
    );
  }
  return places;
}

/// How the user stands between the others.
enum TodoStandingKind {
  /// Nobody has a point this week.
  allZero,

  /// In front, alone.
  ahead,

  /// On the same points as someone else, and nobody has more.
  levelInFront,

  /// Somebody has more.
  behind,
}

/// Where the user is on the board, and how far it is to the next one.
@immutable
class TodoStanding {
  const TodoStanding._(this.kind, {this.place, this.gap = 0, this.other});

  /// The standing of the row at [self] on a board whose points are [points],
  /// the most first. Null while there is nobody else.
  static TodoStanding? of(List<int> points, {required int self}) {
    if (points.length < 2) return null;
    if (points.first <= 0) {
      return const TodoStanding._(TodoStandingKind.allZero);
    }
    final mine = points[self];
    final place = todoPlaces(points)[self];
    // The nearest of those with more.
    final next = points.lastIndexWhere((p) => p > mine);
    if (next >= 0) {
      return TodoStanding._(
        TodoStandingKind.behind,
        place: place,
        gap: points[next] - mine,
        other: next,
      );
    }
    final second = self == 0 ? 1 : 0;
    final gap = mine - points[second];
    return TodoStanding._(
      gap == 0 ? TodoStandingKind.levelInFront : TodoStandingKind.ahead,
      place: place,
      gap: gap,
      other: second,
    );
  }

  final TodoStandingKind kind;

  /// Null without points this week.
  final int? place;

  /// Points to [other]: to go when behind, ahead of them in front.
  final int gap;

  /// The row next to the user's in points. Null when nobody has any.
  final int? other;
}

/// One of the user's weeks.
@immutable
class TodoWeek {
  const TodoWeek({required this.start, required this.points});

  /// Its Monday.
  final DateTime start;
  final int points;
}

/// What a badge is given for. Each is worked out from the completion log, so
/// it needs nothing stored and goes when the statistics are reset.
enum TodoBadgeKind {
  /// The first to-do.
  first(1),

  /// Days in a row.
  streak(7),

  /// Points in one week.
  week(50),

  /// A to-do of the greatest difficulty.
  hard(1),

  /// To-dos done by their day.
  onTime(10),

  /// To-dos in all.
  hundred(100);

  const TodoBadgeKind(this.target);

  /// How many it takes.
  final int target;
}

@immutable
class TodoBadge {
  const TodoBadge(this.kind, this.count);

  final TodoBadgeKind kind;

  /// How far the user is, at most the target.
  final int count;

  bool get earned => count >= kind.target;
}

extension TodoBoardStats on TodoStats {
  /// Every week with points, the most points first and of equal ones the
  /// newest.
  List<TodoWeek> get bestWeeks {
    final points = <DateTime, int>{};
    for (final entry in log) {
      final start = weekStart(entry.at);
      points[start] = (points[start] ?? 0) + entry.points;
    }
    return [
      for (final MapEntry(:key, :value) in points.entries)
        TodoWeek(start: key, points: value),
    ]..sort((a, b) {
      final byPoints = b.points.compareTo(a.points);
      return byPoints != 0 ? byPoints : b.start.compareTo(a.start);
    });
  }

  /// Whether something was done on each day of this week, from Monday on.
  List<bool> get weekDays {
    final monday = weekStart(now);
    final days = {for (final entry in log) entry.day};
    return [
      for (var i = 0; i < 7; i++)
        days.contains(DateTime(monday.year, monday.month, monday.day + i)),
    ];
  }

  List<TodoBadge> get badges => [
    for (final kind in TodoBadgeKind.values)
      TodoBadge(
        kind,
        switch (kind) {
          TodoBadgeKind.first || TodoBadgeKind.hundred => totalDone,
          TodoBadgeKind.streak => bestStreak,
          TodoBadgeKind.week => bestWeeks.firstOrNull?.points ?? 0,
          TodoBadgeKind.hard => log.where((e) => e.difficulty >= 5).length,
          TodoBadgeKind.onTime => onTime,
        }.clamp(0, kind.target),
      ),
  ];
}

/// Something to be glad about since the page was last open.
enum TodoCheerKind { goal, level, place }

/// What the page showed when it was last open, kept on this device, so that
/// it cheers for each thing once.
@immutable
class TodoSeen {
  const TodoSeen({
    required this.week,
    required this.goal,
    required this.level,
    this.place,
  });

  /// The Monday of the week it was open in.
  final DateTime week;

  /// Whether that week's goal was reached.
  final bool goal;
  final int level;

  /// The user's place among the others, or null without one.
  final int? place;

  /// Null for anything else than what [toJson] writes.
  static TodoSeen? fromJson(Map<String, Object?>? json) {
    final week = json?['week'];
    final level = json?['level'];
    final place = json?['place'];
    final start = week is String ? DateTime.tryParse(week) : null;
    if (start == null || level is! int) return null;
    return TodoSeen(
      week: start,
      goal: json?['goal'] == true,
      level: level,
      place: place is int ? place : null,
    );
  }

  Map<String, Object?> toJson() => {
    'week': dateOnly(week).toIso8601String(),
    'goal': goal,
    'level': level,
    if (place != null) 'place': place,
  };

  /// What is new since [before], the greatest first in line, or null.
  ///
  /// A goal counts on the first look too: it is this week's. A level or a
  /// place only counts against one seen before, and a place only within the
  /// week, which starts everyone over.
  TodoCheerKind? since(TodoSeen? before) {
    final sameWeek = before != null && before.week == week;
    if (goal && !(sameWeek && before.goal)) return TodoCheerKind.goal;
    if (before == null) return null;
    if (level > before.level) return TodoCheerKind.level;
    final from = before.place;
    final to = place;
    if (sameWeek && from != null && to != null && to < from) {
      return TodoCheerKind.place;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is TodoSeen &&
      other.week == week &&
      other.goal == goal &&
      other.level == level &&
      other.place == place;

  @override
  int get hashCode => Object.hash(week, goal, level, place);
}
