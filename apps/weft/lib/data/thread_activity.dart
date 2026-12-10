import 'dart:collection';

import 'package:weft_domain/weft_domain.dart';

/// A room-level event, as much of it as a read check needs.
typedef MainTimelineMark = ({String eventId, String senderId, DateTime at});

/// What the inbox knows about threads in each room, without a timeline open.
///
/// The timeline groups threads from the messages it has loaded, which is only
/// ever the conversation on screen. The inbox's list of unread threads asks the
/// same question of every conversation at once, so it is answered from what
/// sync delivers instead: each thread reply as it arrives, each room-level
/// message's id and time, and the roots once they have been read back.
///
/// Memory only, and bounded. What it forgets on a restart it learns again
/// from the cached timelines of rooms that have something unread, which is the
/// only kind of room an unread thread can be in.
class ThreadActivityLog {
  /// Replies kept per thread. A topic that has had more than this since the
  /// user last read it shows this many as new, which is already "a lot".
  static const int repliesPerThread = 100;

  /// Event times kept per room, for turning a receipt's event into a time.
  static const int eventTimesPerRoom = 400;

  final Map<String, _RoomThreads> _rooms = {};

  _RoomThreads _room(String roomId) =>
      _rooms.putIfAbsent(roomId, _RoomThreads.new);

  /// The rooms anything is known about.
  Iterable<String> get roomIds => _rooms.keys;

  /// Notes a room-level event — anything not in a thread. True when it is now
  /// the newest one known.
  bool noteMain(
    String roomId, {
    required String eventId,
    required String senderId,
    required DateTime at,
  }) {
    final room = _room(roomId).._noteTime(eventId, at);
    final newest = room.newestMain;
    if (newest != null && !at.isAfter(newest.at)) return false;
    room.newestMain = (eventId: eventId, senderId: senderId, at: at);
    return true;
  }

  /// Notes the time of an event that is neither a message nor a reply — a
  /// reaction, an edit — so a receipt on it can still be placed.
  void noteEvent(String roomId, String eventId, DateTime at) =>
      _room(roomId)._noteTime(eventId, at);

  /// Notes a thread reply. True when it changed what the log holds.
  bool noteReply(WeftMessage reply) {
    final rootId = reply.threadRootId;
    if (rootId == null || rootId.isEmpty) return false;
    final room = _room(reply.roomId).._noteTime(reply.eventId, reply.timestamp);
    final replies = room.replies.putIfAbsent(rootId, () => {});
    if (replies[reply.eventId] == reply) return false;
    replies[reply.eventId] = reply;
    if (replies.length > repliesPerThread) {
      final oldest = replies.values.reduce(
        (a, b) => a.timestamp.isAfter(b.timestamp) ? b : a,
      );
      replies.remove(oldest.eventId);
    }
    return true;
  }

  /// Notes the message a thread hangs off, once it has been read back.
  bool noteRoot(WeftMessage root) {
    final room = _room(root.roomId);
    if (room.roots[root.eventId] == root) return false;
    room.roots[root.eventId] = root;
    return true;
  }

  /// Takes a deleted reply out of its thread. True when it was in one.
  bool forget(String roomId, String eventId) {
    final room = _rooms[roomId];
    if (room == null) return false;
    for (final replies in room.replies.values) {
      if (replies.remove(eventId) != null) return true;
    }
    return false;
  }

  /// When [eventId] in [roomId] was sent, when it is known.
  DateTime? eventAt(String roomId, String eventId) =>
      _rooms[roomId]?.times[eventId];

  /// The newest room-level event known in [roomId].
  MainTimelineMark? newestMain(String roomId) => _rooms[roomId]?.newestMain;

  /// Every thread with a known reply in [roomId], by root, oldest reply first.
  Map<String, List<WeftMessage>> threadsIn(String roomId) {
    final room = _rooms[roomId];
    if (room == null) return const {};
    return {
      for (final entry in room.replies.entries)
        if (entry.value.isNotEmpty)
          entry.key: entry.value.values.toList()
            ..sort((a, b) => a.timestamp.compareTo(b.timestamp)),
    };
  }

  /// The newest reply known in the thread under [rootEventId].
  WeftMessage? newestReply(String roomId, String rootEventId) {
    final replies = _rooms[roomId]?.replies[rootEventId]?.values;
    if (replies == null || replies.isEmpty) return null;
    return replies.reduce((a, b) => b.timestamp.isAfter(a.timestamp) ? b : a);
  }

  /// Whether [rootEventId] has a known thread in [roomId].
  bool hasThread(String roomId, String rootEventId) =>
      _rooms[roomId]?.replies[rootEventId]?.isNotEmpty ?? false;

  /// The root of the thread under [rootEventId], once read back.
  WeftMessage? rootOf(String roomId, String rootEventId) =>
      _rooms[roomId]?.roots[rootEventId];

  /// Forgets every room not in [roomIds] — left, forgotten, or never there.
  void retainOnly(Set<String> roomIds) =>
      _rooms.removeWhere((id, _) => !roomIds.contains(id));
}

class _RoomThreads {
  final LinkedHashMap<String, DateTime> times = LinkedHashMap();
  MainTimelineMark? newestMain;
  final Map<String, Map<String, WeftMessage>> replies = {};
  final Map<String, WeftMessage> roots = {};

  void _noteTime(String eventId, DateTime at) {
    times
      ..remove(eventId)
      ..[eventId] = at;
    while (times.length > ThreadActivityLog.eventTimesPerRoom) {
      times.remove(times.keys.first);
    }
  }
}
