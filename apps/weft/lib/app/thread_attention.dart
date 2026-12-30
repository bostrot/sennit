import 'dart:async';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import '../data/chat_repository.dart';
import '../data/counted_unread.dart';
import '../data/thread_reader.dart';
import 'labels.dart';
import 'notification_providers.dart';
import 'providers.dart';

/// Every unread thread, split by whether its notifications are on.
///
/// Compared by value, so what watches it hears only of a thread that came,
/// went or changed sides.
@immutable
class ThreadAttention {
  const ThreadAttention({this.waiting = const [], this.silenced = const []});

  /// The threads to count and announce, newest activity first.
  final List<UnreadThread> waiting;

  /// The threads the user turned notifications off for. They keep their
  /// unread mark in the chat they are in, and are counted nowhere else.
  final List<UnreadThread> silenced;

  static const _equality = ListEquality<UnreadThread>();

  @override
  bool operator ==(Object other) =>
      other is ThreadAttention &&
      _equality.equals(other.waiting, waiting) &&
      _equality.equals(other.silenced, silenced);

  @override
  int get hashCode =>
      Object.hash(_equality.hash(waiting), _equality.hash(silenced));
}

/// Whether [thread] in [chat] may be counted and announced: the rule a
/// notification is held to, [notificationsOffBy].
///
/// A mute is a mute here, mention or not; "mentions break through mutes" is a
/// choice about being notified. Mentions only lets a thread with a mention
/// through, since that is what the setting says.
bool threadNotifies(
  UnreadThread thread,
  Chat chat, {
  required NotificationPolicy policy,
  required DateTime now,
  LabelSchedules? labels,
}) {
  final source = chat.sources.firstWhereOrNull(
    (source) => source.roomId == thread.roomId,
  );
  final network = source?.network ?? thread.latestReply?.network;
  return notificationsOffBy(
        chat: chat,
        source: source,
        network: network ?? ChatNetwork.unknown,
        policy: policy,
        now: now,
        labels: labels,
        mentioned: thread.mentioned,
      ) ==
      null;
}

/// Whether [chat] may be held up to the user as waiting for them: the rule of
/// [threadNotifies], asked about the conversation itself.
///
/// Each leg is asked about on its own, since a merged contact can be muted on
/// one network and live on another: the [source] given, or else those with
/// something unread, one of which is enough. What one person writes is
/// addressed to the user, so mentions only leaves out groups alone.
bool chatNotifies(
  Chat chat, {
  required NotificationPolicy policy,
  required DateTime now,
  LabelSchedules? labels,
  ChatSource? source,
}) {
  bool notifies(ChatSource? leg) =>
      notificationsOffBy(
        chat: chat,
        source: leg,
        network:
            leg?.network ?? chat.lastMessage?.network ?? ChatNetwork.unknown,
        policy: policy,
        now: now,
        labels: labels,
        mentioned: !chat.isGroup || chat.unreadMention,
      ) ==
      null;
  if (source != null) return notifies(source);
  final unread = chat.sources.where((leg) => leg.unread > 0);
  return unread.isEmpty ? notifies(null) : unread.any(notifies);
}

/// [chatNotifies] as the settings stand, followed for as long as [ref] lives:
/// a timed mute or a label's hours ending by the clock ask again.
bool Function(Chat chat, {ChatSource? source}) watchChatNotifies(
  Ref ref,
  DateTime now,
) {
  final policy = ref.watch(notificationPolicyProvider);
  final labels = ref.watch(labelSchedulesBookProvider);
  DateTime? lapse;
  for (final override in policy.chats.values) {
    final until = override.mutedUntil;
    if (until != null &&
        now.isBefore(until) &&
        (lapse == null || until.isBefore(lapse))) {
      lapse = until;
    }
  }
  if (lapse != null || !labels.isEmpty) {
    // At least once a minute, as in [watchThreadAttention].
    const minute = Duration(minutes: 1);
    final left = lapse?.difference(now) ?? minute;
    final timer = Timer(left < minute ? left : minute, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return (chat, {source}) => chatNotifies(
    chat,
    policy: policy,
    now: now,
    labels: labels,
    source: source,
  );
}

/// The unread threads of every conversation, by whether they may be counted.
///
/// Archived conversations are in it on purpose: archiving a busy group is how
/// people keep it out of the way, and a reply to them in one of its topics is
/// exactly what they would otherwise never see. Requests and the bridges'
/// service rooms are not, for the reasons the inbox leaves them out. Titled
/// from [chatsProvider], so a nickname the user gave a chat is what the row
/// says.
///
/// Follows every way a mute changes: a push rule through [chatsProvider], this
/// device's policy and label hours directly, and a timed mute or a label's
/// hours ending by the clock.
///
/// A function each count calls rather than a provider they share: a provider
/// between them and [chatsProvider] is recomputed while a covered screen comes
/// back into view, and tells its dependents so in the middle of that build.
/// The work is still done once per list; see [_AttentionCache].
ThreadAttention watchThreadAttention(Ref ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final repository = ref.watch(chatRepositoryProvider);
  final policy = ref.watch(notificationPolicyProvider);
  final labels = ref.watch(labelSchedulesBookProvider);
  final cache = ref.watch(_attentionCacheProvider);
  final now = clock.now();
  if (!cache.holds(chats, repository, policy, labels, now)) {
    final (attention, until) = _attentionOf(
      chats,
      repository,
      policy,
      labels,
      now,
    );
    cache
      ..chats = chats
      ..repository = repository
      ..policy = policy
      ..labels = labels
      ..until = until;
    // The same lists while nothing in them moved, so the inbox is not rebuilt
    // by every sync there is.
    if (attention != cache.attention) cache.attention = attention;
  }

  // At least once a minute while the answer depends on the clock: a timer does
  // not run while the app is suspended.
  final until = cache.until;
  if (until != null) {
    final left = until.difference(now);
    const minute = Duration(minutes: 1);
    final timer = Timer(left < minute ? left : minute, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return cache.attention;
}

final _attentionCacheProvider = Provider((ref) => _AttentionCache());

/// The last answer of [watchThreadAttention], and what it was worked out from.
class _AttentionCache {
  List<Chat>? chats;
  ChatRepository? repository;
  NotificationPolicy? policy;
  LabelSchedules? labels;

  /// When the clock alone may change the answer; null when it cannot.
  DateTime? until;

  ThreadAttention attention = const ThreadAttention();

  bool holds(
    List<Chat> chats,
    ChatRepository repository,
    NotificationPolicy policy,
    LabelSchedules labels,
    DateTime now,
  ) =>
      identical(chats, this.chats) &&
      identical(repository, this.repository) &&
      identical(policy, this.policy) &&
      identical(labels, this.labels) &&
      (until == null || now.isBefore(until!));
}

/// The split at [now], and when the clock alone may change it.
(ThreadAttention, DateTime?) _attentionOf(
  List<Chat> chats,
  ChatRepository repository,
  NotificationPolicy policy,
  LabelSchedules labels,
  DateTime now,
) {
  final threads = repository.unreadThreadsOrNone();
  if (threads.isEmpty) return (const ThreadAttention(), null);
  final service = repository.serviceChatIds;
  final byId = {for (final chat in chats) chat.id: chat};
  final waiting = <UnreadThread>[];
  final silenced = <UnreadThread>[];
  DateTime? nextLapse;
  for (final thread in threads) {
    final chat = byId[thread.chatId];
    if (chat == null || chat.isPendingRequest || service.contains(chat.id)) {
      continue;
    }
    final notifies = threadNotifies(
      thread,
      chat,
      policy: policy,
      now: now,
      labels: labels,
    );
    (notifies ? waiting : silenced).add(thread.copyWith(chatTitle: chat.title));
    final until = policy.overrideFor(chat.id).mutedUntil;
    if (until != null &&
        now.isBefore(until) &&
        (nextLapse == null || until.isBefore(nextLapse))) {
      nextLapse = until;
    }
  }

  // Label hours turn on the minute.
  if (!labels.isEmpty) {
    final minute = now.add(const Duration(minutes: 1));
    if (nextLapse == null || minute.isBefore(nextLapse)) nextLapse = minute;
  }
  return (
    ThreadAttention(
      waiting: List.unmodifiable(waiting),
      silenced: List.unmodifiable(silenced),
    ),
    nextLapse,
  );
}

/// Every thread with replies the user has not read and has not turned
/// notifications off for, newest activity first: the inbox's "Unread
/// threads", the card and the list behind it alike.
final unreadThreadsProvider = Provider<List<UnreadThread>>(
  (ref) => watchThreadAttention(ref).waiting,
);

/// The conversations, with replies in silenced threads taken out of their
/// unread counts. Null until the first list arrives.
///
/// For whatever adds up what is waiting: the sidebar's badges, the unread
/// filter, the home screen widget. The chat's own row reads [chatsProvider]
/// and keeps its mark.
///
/// A provider that adds them up calls this; see [watchThreadAttention] for why.
/// Everything else reads [attentionChatsProvider].
List<Chat>? watchAttentionChats(Ref ref) {
  final chats = ref.watch(chatsProvider).value;
  if (chats == null) return null;
  // Sennit Web is told by the phone, which has the threads.
  if (ref.watch(chatRepositoryProvider) case final CountedUnread phone) {
    return withCountedUnread(chats, phone.countedUnread);
  }
  return withoutSilencedThreads(chats, watchThreadAttention(ref));
}

/// [watchAttentionChats], for a widget or a service to read.
final attentionChatsProvider = Provider<List<Chat>?>(watchAttentionChats);

/// [chats] with the replies in [attention]'s silenced threads not counted.
List<Chat> withoutSilencedThreads(List<Chat> chats, ThreadAttention attention) {
  if (attention.silenced.isEmpty) return chats;
  final replies = <String, int>{};
  // Rooms with something unread that does count.
  final live = {for (final thread in attention.waiting) thread.roomId};
  for (final thread in attention.silenced) {
    replies.update(
      thread.roomId,
      (count) => count + thread.unreadCount,
      ifAbsent: () => thread.unreadCount,
    );
    if (thread.mainUnread) live.add(thread.roomId);
  }

  int counted(ChatSource source) {
    final silenced = replies[source.roomId];
    if (silenced == null || source.unread == 0) return source.unread;
    if (!live.contains(source.roomId)) return 0;
    // The homeserver already leaves out what its own push rule silences.
    if (source.muted) return source.unread;
    final left = source.unread - silenced;
    return left > 0 ? left : 1;
  }

  return withCountedUnread(chats, {
    for (final chat in chats)
      for (final source in chat.sources)
        if (replies.containsKey(source.roomId))
          if (counted(source) case final left when left != source.unread)
            source.roomId: left,
  });
}

/// [chats] with the rooms in [counted] holding that many unread messages.
List<Chat> withCountedUnread(List<Chat> chats, Map<String, int> counted) {
  if (counted.isEmpty) return chats;
  return [
    for (final chat in chats)
      if (chat.unreadCount > 0 && chat.roomIds.any(counted.containsKey))
        _recounted(chat, counted)
      else
        chat,
  ];
}

Chat _recounted(Chat chat, Map<String, int> counted) {
  final sources = [
    for (final source in chat.sources)
      source.withUnread(counted[source.roomId] ?? source.unread),
  ];
  return chat.copyWith(
    sources: sources,
    unreadCount: sources.fold<int>(0, (sum, s) => sum + s.unread),
  );
}

/// The rooms that count for less in [attention] than they hold in [chats], as
/// [CountedUnread.countedUnread] names them to Sennit Web.
Map<String, int> countedUnreadOf(List<Chat> chats, List<Chat> attention) {
  if (identical(chats, attention)) return const {};
  final held = {
    for (final chat in chats)
      for (final source in chat.sources) source.roomId: source.unread,
  };
  return {
    for (final chat in attention)
      for (final source in chat.sources)
        if (held[source.roomId] != source.unread) source.roomId: source.unread,
  };
}
