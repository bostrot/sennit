import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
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
/// Only chats of exactly two people with a Matrix account, never a bridged
/// chat: a WhatsApp contact cannot read Matrix state, and the bridge would be
/// the only one to see it. And only where the room lets the user set state;
/// a contact in any other chat does not see the user's points.
///
/// Two devices of the user write the same state. The newest change of the
/// points wins ([TodoScore.changed]), so they never write over each other in
/// turns.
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
    this.changed,
    this.day,
  });

  /// The Monday the week's points were counted from, date only.
  final DateTime week;
  final int weekPoints;
  final int totalPoints;
  final int level;

  /// Days in a row with a to-do done.
  final int streak;

  /// When the points themselves last changed — a to-do ticked or unticked, a
  /// difficulty edited, the statistics reset — and not when this was written.
  /// Decides between two devices of the user; see [isNewerThan].
  final DateTime? changed;

  /// The day the numbers were worked out for, date only: the streak ends and
  /// the week starts over without any point changing.
  final DateTime? day;

  /// Whether this score replaces [other], which the server took at
  /// [writtenAt]: the one whose points changed last, and with the same change
  /// the one worked out on the later day. Equal is not newer, so of two
  /// devices at most one ever writes over the other.
  ///
  /// A change can not be later than its writing, so a device whose clock runs
  /// ahead does not win for longer than that. A score from before
  /// [changed] existed counts as changed when it was written.
  bool isNewerThan(TodoScore other, {DateTime? writtenAt}) {
    final mine = changed?.millisecondsSinceEpoch ?? 0;
    final theirs = _changedOn(other.changed, writtenAt);
    if (mine != theirs) return mine > theirs;
    final today = day;
    final before = other.day;
    if (today == null) return false;
    return before == null || today.isAfter(before);
  }

  /// This score's week points as of the week starting [monday]: none when it
  /// was counted for an earlier week.
  int weekPointsFor(DateTime monday) => _sameDay(week, monday) ? weekPoints : 0;

  Map<String, Object?> toContent() => {
    'week': _formatDay(week),
    'week_points': weekPoints,
    'total_points': totalPoints,
    'level': level,
    'streak': streak,
    if (changed != null) 'changed': changed!.millisecondsSinceEpoch,
    if (day != null) 'day': _formatDay(day!),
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
      changed: _parseTime(content['changed']),
      day: switch (content['day']) {
        final String text => _parseDay(text),
        _ => null,
      },
    );
  }

  /// The same numbers, whenever they changed.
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

/// What to write into a direct chat, or null when nothing is to be written.
///
/// [mine] is what the user's side says now, [mineAt] when the server took it,
/// and [shareChanged] when the user last chose whether to share. A chat the
/// user never shared in gets nothing when sharing is off: there is nothing to
/// take back, and writing `{"share": false}` would only tell the contact the
/// feature exists.
@visibleForTesting
Map<String, Object?>? todoScoreUpdate({
  required bool share,
  TodoScore? score,
  required Map<String, Object?>? mine,
  required Map<String, Object?>? theirs,
  DateTime? mineAt,
  DateTime? shareChanged,
}) {
  if (!share) {
    if (mine?['share'] != true) return null;
    return {
      ...todoScoreContent(share: false, peerShares: false),
      if (shareChanged != null) 'changed': shareChanged.millisecondsSinceEpoch,
    };
  }
  // Another device switched sharing off after this one switched it on.
  if (mine?['share'] == false) {
    final off = _parseTime(mine?['changed']);
    if (off != null &&
        (shareChanged?.millisecondsSinceEpoch ?? 0) < _changedOn(off, mineAt)) {
      return null;
    }
  }
  final next = todoScoreContent(
    share: true,
    score: score,
    peerShares: TodoScoreState.fromContent(theirs)?.share ?? false,
  );
  if (mine != null && _sameContent(mine, next)) return null;
  final there = TodoScoreState.fromContent(mine)?.score;
  if (there != null && score != null && _hasNumbers(next)) {
    if (there == score) return null;
    if (!score.isNewerThan(there, writtenAt: mineAt)) return null;
  }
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

/// What a [TodoScoreChannel.publish] round did.
@immutable
class TodoScoreRound {
  const TodoScoreRound({
    this.written = 0,
    this.complete = false,
    this.failed = false,
    this.retryAfter,
    this.nextDue,
    this.notTakenBack = const {},
  });

  /// How many chats were written.
  final int written;

  /// Whether every chat was looked at and none is left to try again.
  final bool complete;

  /// Whether a write failed in a way that may work later: offline, a server
  /// error, too many requests.
  final bool failed;

  /// How long the server asked to wait, when it did.
  final Duration? retryAfter;

  /// When the next score held back by [TodoScoreChannel.scoreInterval] may
  /// be written.
  final Duration? nextDue;

  /// The chats that still hold a score the user may not take back: the right
  /// to set state is gone.
  final Set<String> notTakenBack;
}

/// Reads and writes the score state in the user's direct Matrix chats.
class TodoScoreChannel {
  TodoScoreChannel(this._client, {@visibleForTesting DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final sdk.Client _client;
  final DateTime Function() _now;

  /// How often one chat gets new numbers at most. Taking them back never
  /// waits.
  static const Duration scoreInterval = Duration(minutes: 10);

  /// The rooms that clearly refused a write, with the power levels they had
  /// then: not asked again until those change, or the app starts again.
  final Map<String, String> _refused = {};

  /// When this device last wrote numbers into a room.
  final Map<String, DateTime> _numbersAt = {};

  /// What was written and has not come back in a sync yet, with the event it
  /// replaces.
  final Map<String, ({String? replaces, Map<String, Object?> content})> _sent =
      {};

  /// Rooms a share may have reached although the request failed.
  final Set<String> _unsure = {};

  /// Whether the chats beyond today's direct ones were looked through.
  bool _swept = false;

  /// The Matrix contact [room] is a direct chat with, if it is one.
  String? _peerOf(sdk.Room room) {
    final peer = room.directChatMatrixID;
    if (peer == null || peer == _client.userID) return null;
    return networkFromUserId(peer) == ChatNetwork.matrix ? peer : null;
  }

  /// Whether exactly two people are in [room] or invited, or null when the
  /// server has not said.
  bool? _isPair(sdk.Room room) {
    final joined = room.summary.mJoinedMemberCount;
    if (joined == null) return null;
    return joined + (room.summary.mInvitedMemberCount ?? 0) == 2;
  }

  /// The joined chats that may hold a score of the user's: the direct ones,
  /// and with [all] every Matrix chat, for one that was direct once.
  Iterable<sdk.Room> _candidates({required bool all}) => _client.rooms.where(
    (room) =>
        room.membership == sdk.Membership.join &&
        !room.isSpace &&
        (_peerOf(room) != null ||
            (all && networkForRoom(room) == ChatNetwork.matrix)),
  );

  /// Reads the rest of [room]'s state from the database.
  ///
  /// After a start only what the inbox needs is in memory. Without this the
  /// SDK finds no power levels and says the user may set state anywhere, and
  /// a score that is there looks as if it were not.
  Future<void> _load(sdk.Room room) async {
    if (!room.partial) return;
    await room.postLoad();
    // Many rooms in a row must not hold up a frame.
    await Future<void>.delayed(Duration.zero);
  }

  /// The contacts who share their score with the user, as their side of the
  /// direct chat says. Only meaningful while the user shares too: a contact
  /// sends numbers only to someone who does.
  Future<List<TodoScorePeer>> peers() async {
    final out = <TodoScorePeer>[];
    final seen = <String>{};
    for (final room in _candidates(all: false).toList()) {
      final peer = _peerOf(room);
      if (peer == null || _isPair(room) == false) continue;
      if (networkForRoom(room) != ChatNetwork.matrix) continue;
      try {
        await _load(room);
      } on Object {
        // Read again with the next sync.
        continue;
      }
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

  /// Brings the user's side of every chat up to date.
  ///
  /// With [share] on, writes the score into the direct chats of two people
  /// that do not say it yet, and takes it back from a chat that has grown.
  /// Off, takes back every score still out there, whichever version wrote it
  /// and whether or not the chat was opened since.
  ///
  /// A chat where the user may not set state is left alone.
  Future<TodoScoreRound> publish({
    required bool share,
    TodoScore? score,
    DateTime? shareChanged,
  }) async {
    await _client.roomsLoading;
    await _client.accountDataLoading;
    final own = _client.userID;
    // Before the first sync there are no rooms to look through.
    if (own == null || _client.prevBatch == null) return const TodoScoreRound();

    var written = 0;
    var failed = false;
    Duration? retryAfter;
    Duration? nextDue;
    final notTakenBack = <String>{};

    for (final room in _candidates(all: !share || !_swept).toList()) {
      try {
        await _load(room);
      } on Object {
        failed = true;
        continue;
      }
      final (:content, :at) = _mine(room, own);
      final shares = content?['share'] == true;
      final peer = _peerOf(room);
      final pair = _isPair(room);

      final Map<String, Object?>? update;
      if (!share) {
        update = todoScoreUpdate(
          share: false,
          mine: _unsure.contains(room.id) ? const {'share': true} : content,
          theirs: null,
          shareChanged: shareChanged,
        );
      } else if (peer != null &&
          pair != false &&
          networkForRoom(room) == ChatNetwork.matrix) {
        update = pair == null
            ? null
            : todoScoreUpdate(
                share: true,
                score: score,
                mine: content,
                theirs: room.getState(kTodoScoreStateType, peer)?.content,
                mineAt: at,
                shareChanged: shareChanged,
              );
      } else {
        // Not a chat of two any more. Empty rather than `{"share": false}`,
        // which says the user switched sharing off.
        update = shares ? const {} : null;
      }
      if (update == null) continue;

      final takesBack = update['share'] != true;
      if (_hasNumbers(update)) {
        final last =
            _numbersAt[room.id] ??
            (content != null && _hasNumbers(content) ? at : null);
        final wait = last == null ? Duration.zero : _waitAfter(last);
        if (wait > Duration.zero) {
          if (nextDue == null || wait < nextDue) nextDue = wait;
          continue;
        }
      }

      final rights = jsonEncode(
        room.getState(sdk.EventTypes.RoomPowerLevels)?.content,
      );
      if (!room.canChangeStateEvent(kTodoScoreStateType) ||
          _refused[room.id] == rights) {
        if (takesBack) notTakenBack.add(room.id);
        continue;
      }
      final replaces = _eventId(room, own);
      try {
        await _client.setRoomStateWithKey(
          room.id,
          kTodoScoreStateType,
          own,
          update,
        );
        written++;
        _refused.remove(room.id);
        _unsure.remove(room.id);
        _sent[room.id] = (replaces: replaces, content: update);
        if (_hasNumbers(update)) _numbersAt[room.id] = _now();
      } on sdk.MatrixException catch (error) {
        if (_mayWorkLater(error)) {
          failed = true;
          if (error.errcode == 'M_UNKNOWN') continue;
          // Every other chat would get the same answer.
          final ms = error.retryAfterMs;
          if (ms != null) retryAfter = Duration(milliseconds: ms);
          break;
        }
        _refused[room.id] = rights;
        _unsure.remove(room.id);
        if (takesBack) notTakenBack.add(room.id);
      } on Object catch (error) {
        failed = true;
        // It may have arrived without the answer coming back.
        if (!takesBack) _unsure.add(room.id);
        // Offline: so are the other chats.
        if (error is http.ClientException || error is TimeoutException) break;
      }
    }
    if (share && !failed) _swept = true;
    return TodoScoreRound(
      written: written,
      complete: !failed && nextDue == null,
      failed: failed,
      retryAfter: retryAfter,
      nextDue: nextDue,
      notTakenBack: notTakenBack,
    );
  }

  /// What the user's side of [room] says, counting a write that has not come
  /// back in a sync yet.
  ({Map<String, Object?>? content, DateTime? at}) _mine(
    sdk.Room room,
    String own,
  ) {
    final sent = _sent[room.id];
    if (sent != null) {
      if (sent.replaces == _eventId(room, own)) {
        return (content: sent.content, at: _numbersAt[room.id]);
      }
      _sent.remove(room.id);
    }
    final state = room.getState(kTodoScoreStateType, own);
    return (
      content: state?.content,
      at: state is sdk.MatrixEvent ? state.originServerTs : null,
    );
  }

  String? _eventId(sdk.Room room, String own) {
    final state = room.getState(kTodoScoreStateType, own);
    return state is sdk.MatrixEvent ? state.eventId : null;
  }

  Duration _waitAfter(DateTime last) {
    final since = _now().difference(last);
    // The server's clock may be ahead of this device's.
    return since.isNegative ? scoreInterval : scoreInterval - since;
  }
}

/// Whether a refusal is about the moment rather than the room.
bool _mayWorkLater(sdk.MatrixException error) => const {
  'M_LIMIT_EXCEEDED',
  'M_UNKNOWN_TOKEN',
  'M_MISSING_TOKEN',
  'M_UNKNOWN',
}.contains(error.errcode);

bool _hasNumbers(Map<String, Object?> content) =>
    content.containsKey('week_points');

/// When something said to have [changed] did, in milliseconds: not after the
/// server took it, and then when nothing says.
int _changedOn(DateTime? changed, DateTime? writtenAt) {
  final at = writtenAt?.millisecondsSinceEpoch;
  final said = changed?.millisecondsSinceEpoch;
  if (said == null) return at ?? 0;
  return at != null && at < said ? at : said;
}

DateTime? _parseTime(Object? value) =>
    value is int && value >= 0 && value <= 8640000000000000
    ? DateTime.fromMillisecondsSinceEpoch(value)
    : null;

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
