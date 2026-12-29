import 'message.dart';
import 'network.dart';

/// A message by its id, and when it was sent if that is known.
typedef EventPoint = ({String eventId, DateTime? at});

/// What is known, before a visit, about how far one room was read.
///
/// The three are asked in this order, and the first that says something
/// counts: what the user said by hand, what they were seen to read, and how
/// many messages the room says are waiting.
class RoomRead {
  const RoomRead(
    this.roomId, {
    this.unreadFrom,
    this.readTo = const [],
    this.waiting = 0,
  });

  final String roomId;

  /// The message the user marked the room unread from.
  final EventPoint? unreadFrom;

  /// Everywhere the room is known to be read up to; the furthest counts.
  final List<EventPoint> readTo;

  /// How many messages are waiting, for a room nothing else is known about:
  /// one never opened here, or a text message thread. Its newest ones.
  final int waiting;

  @override
  bool operator ==(Object other) =>
      other is RoomRead &&
      other.roomId == roomId &&
      other.unreadFrom == unreadFrom &&
      other.waiting == waiting &&
      other.readTo.length == readTo.length &&
      other.readTo.indexed.every((p) => p.$2 == readTo[p.$1]);

  @override
  int get hashCode =>
      Object.hash(roomId, unreadFrom, waiting, Object.hashAll(readTo));

  @override
  String toString() =>
      'RoomRead($roomId, unreadFrom: $unreadFrom, readTo: $readTo, '
      'waiting: $waiting)';
}

/// Where the "new messages" line goes in one visit to a conversation.
///
/// Built from what was read *before* the visit, because opening a conversation
/// is what moves that. A message that turns up during the visit was seen
/// arriving and never counts, whatever time it carries; older history does,
/// and moves the line up.
class UnreadLine {
  UnreadLine(Iterable<RoomRead> rooms)
    : _rooms = {for (final room in rooms) room.roomId: _Reading(room)};

  final Map<String, _Reading> _rooms;

  List<WeftMessage>? _followed;

  /// Every message that was there at the start, or came with older history.
  final Set<String> _known = {};

  /// The oldest unread message, which the line goes above. Null when nothing
  /// is unread, or when no older message is loaded to draw a line under.
  String? get eventId => _eventId;
  String? _eventId;

  /// The oldest unread message loaded, whether or not a line can go above it.
  String? get oldestUnread => _oldestUnread;
  String? _oldestUnread;

  /// Whether the line belongs further back than what is loaded.
  bool get isFurtherBack =>
      (_oldestUnread != null && _eventId == null) ||
      _rooms.values.any((room) => room.isFurtherBack);

  /// Places the line in [messages], newest first.
  ///
  /// An empty list is one that has not loaded yet and says nothing.
  void follow(List<WeftMessage> messages) {
    if (messages.isEmpty || identical(messages, _followed)) return;
    _followed = messages;

    // What is older than everything known is history. The rest that is new
    // arrived: a timeline never shows a message while an older one that is
    // not loaded yet could still go above it.
    final history = _known.isEmpty
        ? 0
        : messages.lastIndexWhere((m) => _known.contains(m.eventId)) + 1;
    final fresh = _known.isNotEmpty && history == 0
        // Nothing known is left: a gap in the sync emptied the list.
        ? const <String>{}
        : {for (final m in messages.skip(history)) m.eventId};
    final byRoom = <String, List<WeftMessage>>{};
    for (final message in messages) {
      final id = message.eventId;
      if (!_known.contains(id) && !fresh.contains(id)) continue;
      (byRoom[message.roomId] ??= []).add(message);
    }
    final unread = <String>{
      for (final MapEntry(key: roomId, value: own) in byRoom.entries)
        ...?_rooms[roomId]?.unread(own, fresh),
    };
    _known.addAll(fresh);

    final at = messages.lastIndexWhere((m) => unread.contains(m.eventId));
    _oldestUnread = at < 0 ? null : messages[at].eventId;
    _eventId = at + 1 < messages.length ? _oldestUnread : null;
  }
}

/// One room's part in an [UnreadLine].
class _Reading {
  _Reading(this._room);

  final RoomRead _room;

  /// Points that were loaded at some time. The order of the messages says
  /// where they are, which a bridge's clock cannot upset, and goes on saying
  /// it when the message itself is deleted.
  final Set<String> _placed = {};

  /// Messages found at or before a place the user has read to.
  final Set<String> _passed = {};

  /// The messages [RoomRead.waiting] stands for, as far as they are loaded.
  final Set<String> _counted = {};

  /// Whether a message older than all that is unread was found by its time.
  bool _reached = false;

  /// Whether the message this was marked unread from is not loaded, which
  /// says that the line goes further up than anything that is.
  bool get isFurtherBack => switch (_room.unreadFrom) {
    final from? => !_reached && !_placed.contains(from.eventId),
    null => false,
  };

  /// The unread ones of [messages], which are this room's, newest first.
  /// [fresh] are those that were not there the last time.
  Iterable<String> unread(List<WeftMessage> messages, Set<String> fresh) sync* {
    final from = _room.unreadFrom;
    final points = from == null ? _room.readTo : [from];
    final wasPlaced = _placed.isNotEmpty;
    final loaded = {for (final m in messages) m.eventId};
    _placed.addAll([
      for (final point in points)
        if (loaded.contains(point.eventId)) point.eventId,
    ]);
    // A point that is not loaded (further back, or on a reaction) is compared
    // by time instead.
    DateTime? readAt;
    for (final (:eventId, :at) in points) {
      if (at == null || _placed.contains(eventId)) continue;
      if (readAt == null || at.isAfter(readAt)) readAt = at;
    }

    var passed = false;
    for (final message in messages) {
      final id = message.eventId;
      passed =
          passed ||
          _passed.contains(id) ||
          // History below a point that was loaded before it.
          (wasPlaced && fresh.contains(id)) ||
          // What was marked unread by hand is unread whatever came after it.
          (from == null && (_isAnswer(message) || _placed.contains(id)));
      if (passed) {
        _passed.add(id);
        continue;
      }
      if (_counts(message) && _isUnread(message, points, readAt)) yield id;
      // Marked unread from here: this one is, and nothing before it.
      if (id == from?.eventId) passed = true;
    }
  }

  bool _isUnread(
    WeftMessage message,
    List<EventPoint> points,
    DateTime? readAt,
  ) {
    if (points.isEmpty) {
      return _counted.contains(message.eventId) ||
          (_counted.length < _room.waiting && _counted.add(message.eventId));
    }
    if (readAt != null) {
      if (_room.unreadFrom == null) return message.timestamp.isAfter(readAt);
      if (!message.timestamp.isBefore(readAt)) return true;
      _reached = true;
      return false;
    }
    // Neither loaded nor dated: nothing can be said until it is loaded.
    return _placed.isNotEmpty;
  }

  /// Whether [message] shows that the user had read the room when they wrote
  /// it.
  ///
  /// Not one a machine wrote for them, which leaves the chat unread on
  /// purpose. A text message cannot say that it is one, and needs no telling:
  /// the phone's own count is right about them. Nor a deleted one, which no
  /// longer says who wrote it.
  static bool _isAnswer(WeftMessage message) =>
      message.isOwn &&
      !message.isAutoReply &&
      !message.redacted &&
      !message.isNetworkNotice &&
      !message.isMembershipChange &&
      message.network != ChatNetwork.sms;

  /// Whether [message] is something somebody else said.
  static bool _counts(WeftMessage message) =>
      !message.isOwn &&
      !message.redacted &&
      !message.isNetworkNotice &&
      !message.isMembershipChange;
}
