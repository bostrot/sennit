import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show IdentityGraph;
import 'package:weft_store/weft_store.dart';

import '../../app/providers.dart';
import '../../app/stores.dart';

/// How long a story stays up. Every network that has them uses a day, and the
/// bridges never redact one when it lapses, so the clock is kept here.
const Duration storyLifetime = Duration(hours: 24);

/// One person's current stories, across every network they post on.
///
/// A person, not a sender: someone merged across WhatsApp and Instagram is one
/// ring with both badges, and their stories play as one run.
class StatusEntry {
  const StatusEntry({
    required this.key,
    required this.senderName,
    required this.messages,
    required this.senderIds,
    this.avatarUrl,
    this.chatId,
    this.seen = const {},
  });

  /// The merged contact id, or the sender id for someone the graph has no
  /// contact for. Stable for as long as the merge is.
  final String key;

  final String senderName;
  final String? avatarUrl;

  /// Every Matrix user id these stories came from: one per network the person
  /// posted on. Muting hides all of them.
  final Set<String> senderIds;

  /// The conversation with this person, where a reply goes. Null when there
  /// is none to send into.
  final String? chatId;

  /// Oldest first: stories play in the order they were posted.
  final List<WeftMessage> messages;

  /// Event ids of [messages] the user has already watched.
  final Set<String> seen;

  /// The networks these stories came from, in stable enum order.
  List<ChatNetwork> get networks {
    final present = {for (final message in messages) message.network};
    return ChatNetwork.values.where(present.contains).toList(growable: false);
  }

  bool get allSeen => messages.every((m) => seen.contains(m.eventId));

  /// Where the viewer starts: the oldest story not watched yet, or the first
  /// one again once everything has been.
  int get firstUnseen {
    final index = messages.indexWhere((m) => !seen.contains(m.eventId));
    return index < 0 ? 0 : index;
  }

  DateTime get newest => messages.last.timestamp;
}

/// How statuses are shown: rings above the inbox, the broadcast group as a
/// normal chat, or not at all.
enum StatusMode { rings, group, off }

final statusModeProvider = Provider<StatusMode>((ref) {
  ref.watch(settingsRevisionProvider);
  final raw = storesOrNull(ref)?.settings.getString(WeftSettings.statusMode);
  return switch (raw) {
    'group' => StatusMode.group,
    'off' => StatusMode.off,
    _ => StatusMode.rings,
  };
});

/// Kept for the code that only asks "rings or not".
final statusRingsEnabledProvider = Provider<bool>(
  (ref) => ref.watch(statusModeProvider) == StatusMode.rings,
);

/// People whose statuses the user asked never to see.
class HiddenStatusSenders extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    final json = storesOrNull(
      ref,
    )?.settings.getJson(WeftSettings.statusHiddenSenders);
    final list = json?['senders'];
    if (list is! List) return const {};
    return {...list.whereType<String>()};
  }

  void hide(String senderId) => hideAll([senderId]);

  /// Mutes a person on every network at once: one ring is one person, so
  /// muting it must not leave their stories from another network behind.
  void hideAll(Iterable<String> senderIds) {
    state = {...state, ...senderIds};
    _persist();
  }

  void reset() {
    state = const {};
    _persist();
  }

  void _persist() {
    storesOrNull(ref)?.settings.setJson(WeftSettings.statusHiddenSenders, {
      'senders': state.toList()..sort(),
    });
  }
}

final hiddenStatusSendersProvider =
    NotifierProvider<HiddenStatusSenders, Set<String>>(HiddenStatusSenders.new);

/// Stories the user has watched, by event id.
///
/// Kept on the device and never sent anywhere. A Matrix read receipt in the
/// broadcast room is one the WhatsApp bridge forwards, and the poster would
/// see the user in their viewer list for every story Sennit merely loaded.
class SeenStories extends Notifier<Set<String>> {
  /// When each id was first seen, so the list can forget stories long gone.
  final Map<String, int> _at = {};

  @override
  Set<String> build() {
    _at.clear();
    final json = storesOrNull(ref)?.settings.getJson(WeftSettings.storySeen);
    final cutoff = DateTime.now()
        .subtract(storyLifetime * 2)
        .millisecondsSinceEpoch;
    for (final MapEntry(:key, :value) in (json ?? const {}).entries) {
      if (value is int && value >= cutoff) _at[key] = value;
    }
    return {..._at.keys};
  }

  void markSeen(String eventId) {
    if (state.contains(eventId)) return;
    _at[eventId] = DateTime.now().millisecondsSinceEpoch;
    state = {...state, eventId};
    storesOrNull(ref)?.settings.setJson(WeftSettings.storySeen, {..._at});
  }
}

final seenStoriesProvider = NotifierProvider<SeenStories, Set<String>>(
  SeenStories.new,
);

/// Every bridge status broadcast conversation the account has: one per
/// WhatsApp login today, and any other bridge that learns to deliver stories
/// the same way.
///
/// Detected regardless of the mode — the mode only decides which *shape* they
/// are shown in.
final statusChatsProvider = Provider<List<Chat>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  return [
    for (final chat in chats)
      if (isStatusBroadcastChat(chat)) chat,
  ];
});

/// The ids of [statusChatsProvider], for the inbox to leave out.
///
/// Rebuilt only when the set changes, not on every inbox change: the inbox
/// list and the rail badges both watch it.
final statusChatIdsProvider = Provider<Set<String>>((ref) {
  final ids = ref.watch(
    statusChatsProvider.select(
      (chats) => (chats.map((c) => c.id).toList()..sort()).join('\n'),
    ),
  );
  return ids.isEmpty ? const {} : ids.split('\n').toSet();
});

/// Whether [chat] is a bridge's status broadcast conversation.
///
/// One predicate for every consumer — the feed, the inbox filter, and the
/// notification path, which must *never* notify for a status: statuses are
/// ambient by design, and a phone that buzzes for every contact's story is a
/// phone whose notifications stop being read.
bool isStatusBroadcastChat(Chat chat) =>
    chat.title.toLowerCase().contains('status broadcast');

/// The messages in every broadcast room, newest page only.
///
/// Reloaded when a broadcast room gets something new, and when the oldest
/// story in it lapses — not on every inbox change, and not when a story is
/// watched: that only re-sorts, in [statusFeedProvider].
final _storyMessagesProvider = FutureProvider<List<WeftMessage>>((ref) async {
  if (!ref.watch(statusRingsEnabledProvider)) return const [];
  // Keyed on each room's newest event, so the rest of the inbox moving does
  // not refetch a page of stories.
  ref.watch(
    statusChatsProvider.select(
      (chats) => [
        for (final c in chats) '${c.id}/${c.lastMessage?.eventId}',
      ].join('|'),
    ),
  );
  final statusChats = ref.read(statusChatsProvider);
  if (statusChats.isEmpty) return const [];

  final repository = ref.watch(chatRepositoryProvider);
  final messages = <WeftMessage>[];
  for (final chat in statusChats) {
    final timeline = await repository.timelineFor(chat.id);
    // One page is plenty: statuses expire after a day on the network itself.
    await timeline.loadMore(count: 60);
    for (final source in timeline.sources) {
      messages.addAll(source.loaded);
    }
  }

  // Drop each story the moment it lapses rather than at the next sync.
  final now = DateTime.now();
  DateTime? next;
  for (final message in messages) {
    final lapse = message.timestamp.add(storyLifetime);
    if (lapse.isAfter(now) && (next == null || lapse.isBefore(next))) {
      next = lapse;
    }
  }
  if (next != null) {
    final timer = Timer(
      next.difference(now) + const Duration(seconds: 1),
      ref.invalidateSelf,
    );
    ref.onDispose(timer.cancel);
  }
  return messages;
});

/// The ring row's content: current stories, one entry per person, unwatched
/// people first and the freshest first within each half.
final statusFeedProvider = Provider<AsyncValue<List<StatusEntry>>>((ref) {
  final hidden = ref.watch(hiddenStatusSendersProvider);
  final seen = ref.watch(seenStoriesProvider);
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final repository = ref.watch(chatRepositoryProvider);
  return ref
      .watch(_storyMessagesProvider)
      .whenData(
        (messages) => groupStories(
          messages,
          now: DateTime.now(),
          graph: repository.identityGraph,
          chats: chats,
          hidden: hidden,
          seen: seen,
          avatarFallback: (senderId, roomId) =>
              repository.avatarUrlFor(senderId, roomId: roomId),
        ),
      );
});

/// Sorts [messages] from the broadcast rooms into one [StatusEntry] per
/// person.
///
/// The person is the merged contact the sender belongs to, so someone with
/// stories on two networks is one ring. Their name and picture come from
/// their conversation, which is what the inbox shows — nicknames included —
/// and that conversation is also where a reply goes.
List<StatusEntry> groupStories(
  Iterable<WeftMessage> messages, {
  required DateTime now,
  required IdentityGraph graph,
  required List<Chat> chats,
  Set<String> hidden = const {},
  Set<String> seen = const {},
  String? Function(String senderId, String roomId)? avatarFallback,
}) {
  final cutoff = now.subtract(storyLifetime);
  final byPerson = <String, List<WeftMessage>>{};
  for (final message in messages) {
    if (message.timestamp.isBefore(cutoff) || message.redacted) continue;
    if (message.isOwn || message.isBridgeNotice) continue;
    if (message.isMembershipChange) continue;
    if (message.kind == MessageKind.event) continue;
    final key = graph.contactIdForUser(message.senderId) ?? message.senderId;
    byPerson.putIfAbsent(key, () => []).add(message);
  }

  final entries = <StatusEntry>[];
  for (final MapEntry(:key, value: stories) in byPerson.entries) {
    final senderIds = {for (final m in stories) m.senderId};
    // Muting is per person: one muted network mutes them all.
    if (senderIds.any(hidden.contains)) continue;
    stories.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final chat = chats.firstWhereOrNull(
      (c) => c.contactId == key && !c.isGroup && !isStatusBroadcastChat(c),
    );
    final latest = stories.last;
    entries.add(
      StatusEntry(
        key: key,
        senderName: chat?.title ?? latest.senderName,
        avatarUrl:
            chat?.avatarUrl ??
            graph.handleFor(latest.senderId)?.avatarUrl ??
            // Status senders are not always DM peers with handles of their
            // own, so fall back to the member state of the broadcast room.
            avatarFallback?.call(latest.senderId, latest.roomId),
        senderIds: senderIds,
        chatId: chat?.id,
        messages: List.unmodifiable(stories),
        seen: {
          for (final m in stories)
            if (seen.contains(m.eventId)) m.eventId,
        },
      ),
    );
  }
  entries.sort((a, b) {
    if (a.allSeen != b.allSeen) return a.allSeen ? 1 : -1;
    return b.newest.compareTo(a.newest);
  });
  return entries;
}
