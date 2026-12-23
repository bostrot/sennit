import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../services/todo/todo_stats.dart';
import '../services/todo/todo_store.dart';
import 'providers.dart' show clockProvider;
import 'session_providers.dart';
import 'stores.dart';
import 'todo_providers.dart';

/// The points, statistics and leaderboard settings.
abstract final class TodoGamificationSettings {
  /// Points, difficulty, statistics, streaks, levels and the weekly goal.
  /// Unset, on: all of it stays on this device and the user's own.
  static const String enabled = 'todo.gamification';

  /// Whether the user's points go to contacts who share theirs. Unset, off:
  /// nothing leaves the device until the user says so.
  static const String share = 'todo.share_scores';

  /// The weekly goal, in points.
  static const String weeklyGoal = 'todo.weekly_goal';
}

/// The two switches and the goal, read together.
@immutable
class TodoGamificationPrefs {
  const TodoGamificationPrefs({
    this.enabled = false,
    this.shareChoice = false,
    this.weeklyGoal = kTodoDefaultWeeklyGoal,
  });

  factory TodoGamificationPrefs.of(SettingsStore settings) {
    final goal = settings.getInt(TodoGamificationSettings.weeklyGoal);
    return TodoGamificationPrefs(
      enabled: settings.getString(TodoGamificationSettings.enabled) == null
          ? true
          : settings.getBool(TodoGamificationSettings.enabled),
      shareChoice: settings.getBool(TodoGamificationSettings.share),
      weeklyGoal: goal == null
          ? kTodoDefaultWeeklyGoal
          : goal.clamp(kTodoMinWeeklyGoal, kTodoMaxWeeklyGoal),
    );
  }

  /// Points and statistics. Off, no points show anywhere.
  final bool enabled;

  /// What the user chose for sharing, whatever [enabled] is.
  final bool shareChoice;

  final int weeklyGoal;

  /// Whether the user's points are shared: only with points on.
  bool get share => enabled && shareChoice;

  @override
  bool operator ==(Object other) =>
      other is TodoGamificationPrefs &&
      other.enabled == enabled &&
      other.shareChoice == shareChoice &&
      other.weeklyGoal == weeklyGoal;

  @override
  int get hashCode => Object.hash(enabled, shareChoice, weeklyGoal);
}

final todoGamificationProvider = Provider<TodoGamificationPrefs>((ref) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  // Before the stores are up: nothing on, the direction a gate fails in.
  if (stores == null) return const TodoGamificationPrefs();
  return TodoGamificationPrefs.of(stores.settings);
});

/// Writes one of the settings and tells the providers that read them.
void writeTodoGamification(WidgetRef ref, String key, Object value) {
  final settings = ref.read(storesProvider).settings;
  switch (value) {
    case bool():
      settings.setBool(key, value: value);
    case int():
      settings.setString(key, '$value');
  }
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// What the statistics screen shows, from every completion still counted.
final todoStatsProvider = Provider<TodoStats>((ref) {
  // A tick writes the log row and then publishes the list.
  ref.watch(todoListProvider);
  ref.watch(settingsRevisionProvider);
  final goal = ref.watch(todoGamificationProvider).weeklyGoal;
  final stores = storesOrNull(ref);
  final log = stores == null
      ? const <TodoCompletion>[]
      : TodoStore.readLog(stores.settings);
  return TodoStats.of(log, now: ref.watch(clockProvider)(), weeklyGoal: goal);
});

/// Forgets every completion.
void clearTodoStats(WidgetRef ref) {
  TodoStore.clearLog(ref.read(storesProvider).settings);
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// The score the user shares, from [stats].
TodoScore todoScoreOf(TodoStats stats) => TodoScore(
  week: weekStart(stats.now),
  weekPoints: stats.weekPoints,
  totalPoints: stats.totalPoints,
  level: stats.level.level,
  streak: stats.currentStreak,
);

/// The direct chats the score travels in, or null without a Matrix session.
final todoScoreChannelProvider = Provider<TodoScoreChannel?>((ref) {
  if (kNoMatrix) return null;
  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;
  return TodoScoreChannel(session.client);
});

/// One row of the leaderboard.
@immutable
class TodoLeaderboardEntry {
  const TodoLeaderboardEntry({
    required this.score,
    this.userId,
    this.roomId,
    this.isSelf = false,
  });

  final TodoScore score;

  /// The contact; null for the user.
  final String? userId;

  /// The direct chat with them, for their name and picture.
  final String? roomId;
  final bool isSelf;
}

/// The contacts who share their points, and the user, by this week's points.
///
/// Empty unless the user shares: a contact sends numbers only to someone who
/// shares too, and the board is only shown then. Read again after every
/// sync, which is when a contact's new score arrives.
final todoLeaderboardProvider = StreamProvider<List<TodoLeaderboardEntry>>((
  ref,
) async* {
  final prefs = ref.watch(todoGamificationProvider);
  final stats = ref.watch(todoStatsProvider);
  final own = todoScoreOf(stats);
  if (!prefs.share) {
    yield const [];
    return;
  }
  final channel = ref.watch(todoScoreChannelProvider);
  List<TodoLeaderboardEntry> board() => rankTodoLeaderboard(
    own: own,
    peers: channel?.peers() ?? const [],
    now: stats.now,
  );
  yield board();
  if (channel == null) return;
  final session = ref.watch(matrixSessionProvider);
  await for (final _ in session.client.onSync.stream) {
    yield board();
  }
});

/// The user and [peers], the most points this week first, then the most in
/// all, then the user before a contact with the same.
List<TodoLeaderboardEntry> rankTodoLeaderboard({
  required TodoScore own,
  required List<TodoScorePeer> peers,
  required DateTime now,
}) {
  final monday = weekStart(now);
  final rows = [
    TodoLeaderboardEntry(score: own, isSelf: true),
    for (final peer in peers)
      TodoLeaderboardEntry(
        score: peer.score,
        userId: peer.userId,
        roomId: peer.roomId,
      ),
  ];
  rows.sort((a, b) {
    final week = b.score
        .weekPointsFor(monday)
        .compareTo(a.score.weekPointsFor(monday));
    if (week != 0) return week;
    final total = b.score.totalPoints.compareTo(a.score.totalPoints);
    if (total != 0) return total;
    if (a.isSelf != b.isSelf) return a.isSelf ? -1 : 1;
    return (a.userId ?? '').compareTo(b.userId ?? '');
  });
  return rows;
}

/// Keeps the user's side of their direct chats up to date: the score while
/// sharing is on, `{"share": false}` once it is off.
///
/// Runs after a change to the points or the switches, and after a sync —
/// which is when a contact may have switched sharing on and is now owed the
/// numbers. Each round writes only the chats whose state says something
/// else, so a quiet round sends nothing.
class TodoScorePublisher {
  TodoScorePublisher(this._ref);

  final Ref _ref;
  Timer? _debounce;
  StreamSubscription<Object?>? _syncs;
  bool _running = false;
  bool _again = false;

  static const Duration _delay = Duration(seconds: 5);

  void start() {
    if (_syncs != null) return;
    final channel = _ref.read(todoScoreChannelProvider);
    if (channel == null) return;
    _syncs = _ref
        .read(matrixSessionProvider)
        .client
        .onSync
        .stream
        .listen((_) => schedule());
    _ref
      ..listen(todoStatsProvider, (_, _) => schedule())
      ..listen(todoGamificationProvider, (_, _) => schedule());
    schedule();
  }

  void schedule() {
    _debounce?.cancel();
    _debounce = Timer(_delay, () => unawaited(_publish()));
  }

  Future<void> _publish() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      final channel = _ref.read(todoScoreChannelProvider);
      if (channel == null) return;
      final prefs = _ref.read(todoGamificationProvider);
      final written = await channel.publish(
        share: prefs.share,
        score: prefs.share ? todoScoreOf(_ref.read(todoStatsProvider)) : null,
      );
      // How many chats, never which or what.
      if (written > 0) debugPrint('weft: to-do score written to $written');
    } on Object catch (error) {
      debugPrint('weft: to-do score not written: ${error.runtimeType}');
    } finally {
      _running = false;
      if (_again) {
        _again = false;
        schedule();
      }
    }
  }

  void dispose() {
    _debounce?.cancel();
    unawaited(_syncs?.cancel());
  }
}

final todoScorePublisherProvider = Provider<TodoScorePublisher?>((ref) {
  if (kNoMatrix) return null;
  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;
  final publisher = TodoScorePublisher(ref);
  ref.onDispose(publisher.dispose);
  return publisher;
});
