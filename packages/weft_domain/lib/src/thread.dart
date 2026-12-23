/// Threads as the timeline sees them.
///
/// A thread is not a room and not a chat: it is a set of messages in one room
/// that hang off one other message in the same room, by `m.thread` relation.
/// Telegram forum topics arrive over the bridge in exactly this shape, which is
/// what makes the feature worth having at all — a forum group with forty topics
/// is otherwise forty conversations flattened into one unreadable stream.
///
/// Like everything else in `weft_domain`, this is the *noun*. The verb that
/// produces one — walking a timeline, grouping replies onto their roots,
/// counting what is unread — is `groupThreads` in `weft_richtext`, beside the
/// other relation aggregations.
library;

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'message.dart';
import 'network.dart';

/// Whether a network has anything to map a Matrix thread onto.
///
/// Only two of the bridged networks have a native concept: Telegram forum
/// topics and Discord/Slack threads. Everywhere else a thread is a Matrix-side
/// construct the remote network never sees, and the honest behaviour there is to
/// render the messages flat — see [ThreadGrouping.flatten].
///
/// Stated as a function over [ChatNetwork] rather than as a field on the enum
/// because it is a question about *bridge* behaviour, not about what a network
/// is, and the enum is shared with code that has no bridges in it at all.
bool networkSupportsThreads(ChatNetwork network) => switch (network) {
  ChatNetwork.matrix ||
  ChatNetwork.telegram ||
  ChatNetwork.discord ||
  ChatNetwork.slack ||
  ChatNetwork.mattermost => true,
  _ => false,
};

/// One thread, as a row in the flat timeline needs to know it.
///
/// Deliberately a summary and not the messages. The flat timeline draws an
/// indicator under the root — "4 replies · Anna: on the way" — and the replies
/// themselves are only loaded and rendered once the thread is opened. Carrying
/// them here would mean every root in a forty-topic group holds its whole
/// sub-conversation in memory to draw one line.
@immutable
class ThreadSummary {
  const ThreadSummary({
    required this.rootEventId,
    required this.roomId,
    required this.replyCount,
    this.title,
    this.latestReply,
    this.unreadCount = 0,
  });

  /// The message the thread hangs off. Always a real event in [roomId]: a
  /// summary is only ever built for a root that was actually found.
  final String rootEventId;

  final String roomId;

  /// The topic's name, when the bridge gave one.
  ///
  /// Telegram forum topics have real names — "Bugs", "Off-topic" — and losing
  /// them is losing the only thing that tells forty threads apart. Null where
  /// the bridge said nothing, which is every non-forum thread; the indicator
  /// then falls back to the root message's own words, which is what a Matrix
  /// thread has instead of a name.
  final String? title;

  /// How many replies hang off the root, not counting the root itself.
  final int replyCount;

  /// The newest reply, for the one line of preview under the root.
  final WeftMessage? latestReply;

  /// Replies the user has not read.
  ///
  /// Counted per thread rather than inherited from the room, because that is the
  /// whole point: in a forum group the room badge says "68" and answers nothing,
  /// while "Bugs has 3 new" is the thing the user actually acts on.
  final int unreadCount;

  bool get hasUnread => unreadCount > 0;

  @override
  bool operator ==(Object other) =>
      other is ThreadSummary &&
      other.rootEventId == rootEventId &&
      other.roomId == roomId &&
      other.title == title &&
      other.replyCount == replyCount &&
      other.latestReply == latestReply &&
      other.unreadCount == unreadCount;

  @override
  int get hashCode => Object.hash(
    rootEventId,
    roomId,
    title,
    replyCount,
    latestReply,
    unreadCount,
  );

  @override
  String toString() =>
      'ThreadSummary($rootEventId, "${title ?? ''}", '
      '$replyCount replies, $unreadCount unread)';
}

/// A timeline split into what the flat view shows and what the threads hold.
///
/// The two halves are produced together because they are two readings of one
/// pass: a message is either a room-level message or a thread reply, and the
/// summary under a root is built from the replies that were taken out of the
/// flat list. Deriving them separately is how the indicator ends up claiming
/// four replies over a list that shows three.
@immutable
class ThreadGrouping {
  const ThreadGrouping({required this.messages, required this.threads});

  /// A grouping that took nothing out — every message stays where it was.
  ///
  /// What a network with no thread concept gets, and the reason it is a named
  /// constructor rather than a caller's `if`: **degrading must not lose
  /// messages**. A Signal conversation whose events happen to carry an
  /// `m.thread` relation — because a Matrix user in the room threaded a reply —
  /// renders as one flat conversation with every message present, rather than
  /// as a timeline with an indicator nobody on Signal can open and replies
  /// nobody can see.
  ThreadGrouping.flatten(List<WeftMessage> messages)
    : messages = List.unmodifiable(messages),
      threads = const {};

  /// The room-level timeline: everything that is not a thread reply, in the
  /// order it came in.
  final List<WeftMessage> messages;

  /// Summaries by root event id. Only roots that are present in [messages] and
  /// actually have replies appear here.
  final Map<String, ThreadSummary> threads;

  /// The summary hanging off [message], or null when nothing does.
  ThreadSummary? threadFor(WeftMessage message) => threads[message.eventId];

  /// Threads with unread replies, newest activity first — what a "jump to the
  /// next unread topic" affordance reads.
  List<ThreadSummary> get unreadThreads {
    final unread = threads.values.where((t) => t.hasUnread).toList()
      ..sort(compareThreadActivity);
    return List.unmodifiable(unread);
  }

  @override
  bool operator ==(Object other) =>
      other is ThreadGrouping &&
      const ListEquality<WeftMessage>().equals(other.messages, messages) &&
      const MapEquality<String, ThreadSummary>().equals(other.threads, threads);

  @override
  int get hashCode => Object.hash(
    const ListEquality<WeftMessage>().hash(messages),
    const MapEquality<String, ThreadSummary>().hash(threads),
  );

  @override
  String toString() =>
      'ThreadGrouping(${messages.length} messages, ${threads.length} threads)';
}

/// Newest activity first: the order every list of threads is read in.
///
/// A thread's activity is its newest reply. One with no reply known sorts
/// last rather than comparing equal to everything, and ties fall back to the
/// room and the root, so two lists of the same threads always come out in the
/// same order — a list that reshuffles between two syncs with nothing new in
/// it reads as though something happened.
int compareThreadActivity(ThreadSummary a, ThreadSummary b) {
  final at = a.latestReply?.timestamp;
  final bt = b.latestReply?.timestamp;
  if (at != null && bt != null) {
    final byTime = bt.compareTo(at);
    if (byTime != 0) return byTime;
  } else if (at != null) {
    return -1;
  } else if (bt != null) {
    return 1;
  }
  final byRoom = a.roomId.compareTo(b.roomId);
  if (byRoom != 0) return byRoom;
  return a.rootEventId.compareTo(b.rootEventId);
}

/// Where the user has read a thread up to: the later of the room's own read
/// point and the thread's.
///
/// Matrix has both. An unthreaded receipt covers everything before it, thread
/// replies included; a threaded one (`thread_id` naming the root) covers that
/// thread and nothing else. Reading one topic must clear that topic and leave
/// the forty others as new as they were, and reading the room on a client that
/// knows nothing of threads must still count. Null when neither is known,
/// which callers read as "nothing unread" — see `groupThreads`.
DateTime? threadReadUpTo({DateTime? room, DateTime? thread}) {
  if (room == null) return thread;
  if (thread == null) return room;
  return thread.isAfter(room) ? thread : room;
}

/// One thread with replies the user has not read, as the inbox lists it.
///
/// The inbox's question is not the timeline's. The timeline asks "what hangs
/// off this message?" and already has the message; the inbox asks "where is
/// something new waiting?" across every conversation, so a row has to carry
/// which conversation it is in, what the thread is about, and who said what
/// last — without opening a timeline for any of them.
@immutable
class UnreadThread {
  const UnreadThread({
    required this.chatId,
    required this.chatTitle,
    required this.summary,
    this.root,
    this.mentioned = false,
    this.mainUnread = false,
  });

  /// The conversation the thread is in — the one a tap opens it inside.
  final String chatId;

  /// What the inbox calls that conversation.
  final String chatTitle;

  /// The thread itself: its room, root, name, newest reply and unread count.
  final ThreadSummary summary;

  /// The message the thread hangs off, once it has been read back. Null until
  /// then; the row says what it can without it.
  final WeftMessage? root;

  /// Whether one of the replies not read yet mentions the user, which is what
  /// makes the thread count in a chat set to mentions only.
  final bool mentioned;

  /// Whether the thread's room has something unread besides its threads: a
  /// message in its own timeline, or a mark the user set by hand. A room
  /// without either is unread for its threads alone.
  final bool mainUnread;

  String get roomId => summary.roomId;

  String get rootEventId => summary.rootEventId;

  int get unreadCount => summary.unreadCount;

  WeftMessage? get latestReply => summary.latestReply;

  /// When something last happened in the thread.
  DateTime? get activityAt => summary.latestReply?.timestamp;

  UnreadThread copyWith({String? chatTitle, WeftMessage? root}) => UnreadThread(
    chatId: chatId,
    chatTitle: chatTitle ?? this.chatTitle,
    summary: summary,
    root: root ?? this.root,
    mentioned: mentioned,
    mainUnread: mainUnread,
  );

  /// [threads] newest activity first; see [compareThreadActivity].
  static List<UnreadThread> sorted(Iterable<UnreadThread> threads) =>
      List.unmodifiable(
        threads.toList()
          ..sort((a, b) => compareThreadActivity(a.summary, b.summary)),
      );

  @override
  bool operator ==(Object other) =>
      other is UnreadThread &&
      other.chatId == chatId &&
      other.chatTitle == chatTitle &&
      other.summary == summary &&
      other.root == root &&
      other.mentioned == mentioned &&
      other.mainUnread == mainUnread;

  @override
  int get hashCode =>
      Object.hash(chatId, chatTitle, summary, root, mentioned, mainUnread);

  @override
  String toString() => 'UnreadThread($chatId, $summary)';
}
