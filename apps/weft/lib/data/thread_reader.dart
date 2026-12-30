import 'package:weft_domain/weft_domain.dart';

import 'chat_repository.dart';

/// Read state kept per thread, not only per conversation.
///
/// A narrow interface for the reason `LinkPreviewSender` gives: only the
/// Matrix repository has threaded receipts to keep, and the fakes that
/// `implements ChatRepository` should not each have to grow five methods they
/// would answer with nothing. Callers go through [ThreadReading], which falls
/// back to the whole-conversation answer for every repository that is not one
/// of these — demo mode, Sennit Web, SMS.
abstract interface class ThreadReader {
  /// One number for where the local user has read [chatId] up to, threads
  /// included: it moves whenever any of the user's own read points in the
  /// conversation does, from this device or another.
  int ownReadFingerprint(String chatId);

  /// Where the user has read the thread under [rootEventId] in [roomId] up
  /// to: the later of the room's own read point and the thread's. Null means
  /// "no read point yet", which counts nothing as unread.
  DateTime? threadReadAt(String chatId, String roomId, String rootEventId);

  /// Every thread with replies the user has not read, across every
  /// conversation — archived ones included — newest activity first.
  List<UnreadThread> unreadThreads();

  /// Marks the thread under [rootEventId] in [roomId] read up to [eventId] —
  /// that thread and nothing else.
  Future<void> markThreadRead(
    String chatId,
    String roomId,
    String rootEventId, {
    required String eventId,
  });

  /// Marks what the conversation's own timeline shows as read, leaving its
  /// threads' replies as they were.
  ///
  /// With [keepFlagged], a room the user marked unread by hand is left alone:
  /// opening a conversation clears that flag, a message landing in one that is
  /// already open does not.
  Future<void> markMainTimelineRead(String chatId, {bool keepFlagged = false});
}

/// [ThreadReader]'s questions, asked of any repository.
extension ThreadReading on ChatRepository {
  ThreadReader? get _threads => switch (this) {
    final ThreadReader reader => reader,
    _ => null,
  };

  /// Whether this repository keeps read state per thread. One that does not
  /// has only the whole conversation to mark read.
  bool get readsThreads => this is ThreadReader;

  /// See [ThreadReader.ownReadFingerprint]; otherwise a hash of
  /// [ChatRepository.ownReadUpTo].
  int ownReadFingerprintOf(String chatId) {
    final threads = _threads;
    if (threads != null) return threads.ownReadFingerprint(chatId);
    var hash = 0;
    for (final marker in ownReadUpTo(chatId)) {
      hash = Object.hash(hash, marker.roomId, marker.eventId, marker.at);
    }
    return hash;
  }

  /// See [ThreadReader.threadReadAt]; otherwise the newest of
  /// [ChatRepository.ownReadUpTo], which is what reading the whole room says
  /// about every thread in it.
  DateTime? threadReadAtOf(String chatId, String roomId, String rootEventId) {
    final threads = _threads;
    if (threads != null) {
      return threads.threadReadAt(chatId, roomId, rootEventId);
    }
    DateTime? newest;
    for (final marker in ownReadUpTo(chatId)) {
      if (newest == null || marker.at.isAfter(newest)) newest = marker.at;
    }
    return newest;
  }

  /// See [ThreadReader.unreadThreads]; otherwise none.
  List<UnreadThread> unreadThreadsOrNone() =>
      _threads?.unreadThreads() ?? const [];

  /// See [ThreadReader.markThreadRead]; otherwise nothing, since a
  /// repository without threaded receipts has no thread to mark.
  Future<void> markThreadReadIn(
    String chatId,
    String roomId,
    String rootEventId, {
    required String eventId,
  }) async =>
      _threads?.markThreadRead(chatId, roomId, rootEventId, eventId: eventId);

  /// See [ThreadReader.markMainTimelineRead]; otherwise
  /// [ChatRepository.markRead], for conversations that have no threads.
  Future<void> markMainTimelineReadOf(
    String chatId, {
    bool keepFlagged = false,
  }) =>
      _threads?.markMainTimelineRead(chatId, keepFlagged: keepFlagged) ??
      markRead(chatId);
}
