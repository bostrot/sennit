import 'package:matrix/matrix.dart' as sdk;
import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'mapping.dart' show networkForRoom, networkFromUserId;

/// The to-do leaderboard on the wire.
///
/// A small state event in the direct chat with each Matrix contact, under the
/// user's own id as state key — which only the user can write, because the
/// spec refuses a state key that starts with `@` from anyone but that user.
///
/// Why state, and why there:
/// - Room account data would be private, but private to the user: a contact
///   could never read it. Global account data and profile fields are worse —
///   the one is private too, the other public to anyone who looks.
/// - A timeline event would be encrypted, but it would push a notification to
///   every other client the contact uses, move the chat up their inbox, and
///   pile up in the history with every point.
/// - State is current, not history: the newest score replaces the last one,
///   a device that was offline for a week gets just the latest in its next
///   sync, and nothing notifies anybody.
///
/// The trade-off is that state is not end-to-end encrypted, so the
/// homeservers of both people can read it. That is why it carries numbers
/// and nothing else — never a to-do, a title or a chat — and why it carries
/// even those only to a contact who shares theirs: until both sides have
/// switched sharing on, all either side says is `{"share": true}`.
///
/// Only one-to-one chats with a Matrix account, never a bridged chat: a
/// WhatsApp contact cannot read Matrix state, and the bridge would be the
/// only one to see it.
const String kTodoScoreStateType = 'app.sennit.todo_score';

/// The points one person shares.
@immutable
class TodoScore {
  const TodoScore({
    required this.week,
    required this.weekPoints,
    required this.totalPoints,
    required this.level,
    required this.streak,
  });

  /// The Monday the week's points were counted from, date only.
  final DateTime week;
  final int weekPoints;
  final int totalPoints;
  final int level;

  /// Days in a row with a to-do done.
  final int streak;

  /// This score's week points as of the week starting [monday]: none when it
  /// was counted for an earlier week.
  int weekPointsFor(DateTime monday) => _sameDay(week, monday) ? weekPoints : 0;

  Map<String, Object?> toContent() => {
    'week': _formatDay(week),
    'week_points': weekPoints,
    'total_points': totalPoints,
    'level': level,
    'streak': streak,
  };

  static TodoScore? fromContent(Map<String, Object?> content) {
    final week = content['week'];
    final day = week is String ? _parseDay(week) : null;
    int? count(String key) {
      final value = content[key];
      return value is int && value >= 0 ? value : null;
    }

    final weekPoints = count('week_points');
    final totalPoints = count('total_points');
    final level = count('level');
    final streak = count('streak');
    if (day == null ||
        weekPoints == null ||
        totalPoints == null ||
        level == null ||
        streak == null) {
      return null;
    }
    return TodoScore(
      week: day,
      weekPoints: weekPoints,
      totalPoints: totalPoints,
      level: level,
      streak: streak,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TodoScore &&
      _sameDay(other.week, week) &&
      other.weekPoints == weekPoints &&
      other.totalPoints == totalPoints &&
      other.level == level &&
      other.streak == streak;

  @override
  int get hashCode =>
      Object.hash(_formatDay(week), weekPoints, totalPoints, level, streak);
}

/// What one side of a direct chat says: whether it shares, and — once both
/// do — its score.
@immutable
class TodoScoreState {
  const TodoScoreState({required this.share, this.score});

  final bool share;
  final TodoScore? score;

  static TodoScoreState? fromContent(Map<String, Object?>? content) {
    if (content == null || content['share'] is! bool) return null;
    final share = content['share'] as bool;
    return TodoScoreState(
      share: share,
      score: share ? TodoScore.fromContent(content) : null,
    );
  }
}

/// The content the user's side of a direct chat should hold.
///
/// [share] off is `{"share": false}`, which takes back whatever was shared.
/// On, the score goes only where [peerShares]; elsewhere only that the user
/// shares, so the contact's app can offer the same.
Map<String, Object?> todoScoreContent({
  required bool share,
  TodoScore? score,
  required bool peerShares,
}) => {
  'share': share,
  if (share && peerShares && score != null) ...score.toContent(),
};

/// What to write into a direct chat, or null when it already says that.
///
/// [mine] is what the user's side says now. A chat the user never shared in
/// gets nothing when sharing is off: there is nothing to take back, and
/// writing `{"share": false}` would only tell the contact the feature exists.
@visibleForTesting
Map<String, Object?>? todoScoreUpdate({
  required bool share,
  TodoScore? score,
  required Map<String, Object?>? mine,
  required Map<String, Object?>? theirs,
}) {
  if (!share && (mine == null || mine['share'] != true)) return null;
  final peerShares = TodoScoreState.fromContent(theirs)?.share ?? false;
  final next = todoScoreContent(
    share: share,
    score: score,
    peerShares: peerShares,
  );
  if (mine != null && _sameContent(mine, next)) return null;
  return next;
}

/// A contact on the leaderboard: who, in which room, with what.
@immutable
class TodoScorePeer {
  const TodoScorePeer({
    required this.userId,
    required this.roomId,
    required this.score,
  });

  final String userId;
  final String roomId;
  final TodoScore score;
}

/// Reads and writes the score state in the user's direct Matrix chats.
class TodoScoreChannel {
  TodoScoreChannel(this._client);

  final sdk.Client _client;

  /// The one-to-one chats with a Matrix account the user is in.
  Iterable<({sdk.Room room, String peer})> _directChats() sync* {
    for (final room in _client.rooms) {
      if (room.membership != sdk.Membership.join || room.isSpace) continue;
      final peer = room.directChatMatrixID;
      if (peer == null || peer == _client.userID) continue;
      if (networkFromUserId(peer) != ChatNetwork.matrix) continue;
      if (networkForRoom(room) != ChatNetwork.matrix) continue;
      yield (room: room, peer: peer);
    }
  }

  /// The contacts who share their score with the user, as their side of the
  /// direct chat says. Only meaningful while the user shares too: a contact
  /// sends numbers only to someone who does.
  List<TodoScorePeer> peers() {
    final out = <TodoScorePeer>[];
    final seen = <String>{};
    for (final (:room, :peer) in _directChats()) {
      final state = TodoScoreState.fromContent(
        room.getState(kTodoScoreStateType, peer)?.content,
      );
      final score = state?.score;
      if (state == null || !state.share || score == null) continue;
      // Two direct chats with the same person: one row.
      if (!seen.add(peer)) continue;
      out.add(TodoScorePeer(userId: peer, roomId: room.id, score: score));
    }
    return out;
  }

  /// Writes the user's side into every direct chat that does not say it
  /// yet. Returns how many chats were written; one the server refuses — a
  /// chat where the user may not set state — is skipped.
  Future<int> publish({required bool share, TodoScore? score}) async {
    final own = _client.userID;
    if (own == null) return 0;
    var written = 0;
    for (final (:room, :peer) in _directChats().toList()) {
      final update = todoScoreUpdate(
        share: share,
        score: score,
        mine: room.getState(kTodoScoreStateType, own)?.content,
        theirs: room.getState(kTodoScoreStateType, peer)?.content,
      );
      if (update == null) continue;
      if (!room.canChangeStateEvent(kTodoScoreStateType)) continue;
      try {
        await _client.setRoomStateWithKey(
          room.id,
          kTodoScoreStateType,
          own,
          update,
        );
        written++;
      } on Object {
        // A server or room that will not take it; the next round tries again.
      }
    }
    return written;
  }
}

bool _sameContent(Map<String, Object?> a, Map<String, Object?> b) {
  if (a.length != b.length) return false;
  for (final MapEntry(:key, :value) in a.entries) {
    if (!b.containsKey(key) || b[key] != value) return false;
  }
  return true;
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _formatDay(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

DateTime? _parseDay(String text) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text);
  if (match == null) return null;
  return DateTime(
    int.parse(match[1]!),
    int.parse(match[2]!),
    int.parse(match[3]!),
  );
}
