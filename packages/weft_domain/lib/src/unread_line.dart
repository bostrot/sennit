import 'message.dart';

/// Somewhere the user is known to have read [roomId] up to: an event, and when
/// it was sent if that is known.
typedef ReadPoint = ({String roomId, String eventId, DateTime? at});

/// Where the "new messages" line goes in one visit to a conversation.
///
/// Built from the read points as they were *before* the visit, because opening
/// a conversation is what moves them. The place is settled by the first
/// [follow]: a message that arrives later was seen arriving and never gets a
/// line. Until the history around it is loaded the line can still move up.
class UnreadLine {
  UnreadLine(Iterable<ReadPoint> readPoints) {
    for (final point in readPoints) {
      (_points[point.roomId] ??= []).add(point);
    }
  }

  final Map<String, List<ReadPoint>> _points = {};

  List<WeftMessage>? _followed;

  bool _started = false;

  /// The newest message that was unread when the visit began.
  String? _newestUnread;

  /// The oldest unread message, which the line goes above. Null when nothing
  /// was unread, or when no older message is loaded to draw a line under.
  String? get eventId => _eventId;
  String? _eventId;

  /// Places the line in [messages], newest first.
  ///
  /// An empty list is one that has not loaded yet and settles nothing.
  void follow(List<WeftMessage> messages) {
    if (messages.isEmpty || identical(messages, _followed)) return;
    _followed = messages;
    if (_started && _newestUnread == null) return;

    // A read point that is loaded is a place in the history, which a bridge's
    // clock cannot upset. One that is not (further back, or on a reaction) is
    // compared by time instead.
    final placed = <String>{};
    final readAt = <String, DateTime>{};
    final loaded = {for (final m in messages) m.eventId};
    for (final MapEntry(key: roomId, value: points) in _points.entries) {
      for (final (:eventId, :at, roomId: _) in points) {
        if (loaded.contains(eventId)) {
          placed.add(roomId);
        } else if (at != null && !(readAt[roomId]?.isAfter(at) ?? false)) {
          readAt[roomId] = at;
        }
      }
    }
    // A room with no usable point says nothing, rather than that all of it is
    // new.
    bool unread(WeftMessage message) {
      final at = readAt[message.roomId];
      return at == null
          ? placed.contains(message.roomId)
          : message.timestamp.isAfter(at);
    }

    final passed = <String>{};
    var inVisit = _started;
    String? newest;
    String? oldest;
    var oldestIndex = -1;
    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      if (_isReadPoint(message)) passed.add(message.roomId);
      if (inVisit) {
        if (message.eventId != _newestUnread) continue;
        inVisit = false;
      }
      if (passed.contains(message.roomId) ||
          !_counts(message) ||
          !unread(message)) {
        continue;
      }
      newest ??= message.eventId;
      oldest = message.eventId;
      oldestIndex = i;
    }
    // The message the visit began with is gone (deleted by a retention
    // policy): what was found before stands.
    if (inVisit) return;
    if (!_started) {
      _started = true;
      _newestUnread = newest;
    }
    _eventId = oldestIndex + 1 < messages.length ? oldest : null;
  }

  bool _isReadPoint(WeftMessage message) =>
      _points[message.roomId]?.any((p) => p.eventId == message.eventId) ??
      false;

  /// Whether [message] is something somebody else said.
  static bool _counts(WeftMessage message) =>
      !message.isOwn &&
      !message.redacted &&
      !message.isNetworkNotice &&
      !message.isMembershipChange;
}
