import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'bridge_identity.dart';
import 'message.dart';
import 'network.dart';
import 'request.dart';

/// One room feeding a chat, on one network.
@immutable
class ChatSource {
  const ChatSource({
    required this.roomId,
    required this.network,
    this.handleId,
    this.muted = false,
    this.unread = 0,
    this.bridge,
  });

  final String roomId;
  final ChatNetwork network;
  final String? handleId;
  final bool muted;

  /// The bridge carrying this leg when Weft has no network for it, and so
  /// [network] is [ChatNetwork.unknown].
  final BridgeIdentity? bridge;

  /// The rail entry this leg belongs to.
  InboxNetwork get inboxNetwork => switch (bridge) {
    final bridge? => InboxNetwork.bridge(bridge),
    null => InboxNetwork(network),
  };

  /// Unread messages on *this* leg.
  ///
  /// A merged conversation sums its legs into one badge, which is what the
  /// inbox row shows and the right answer there. The rail asks a different
  /// question — which networks have something waiting — and answering it from
  /// the sum lit up every network a merged contact spans, so one WhatsApp
  /// message marked Signal, Telegram and Instagram unread as well.
  final int unread;

  /// This leg with [unread] messages waiting.
  ChatSource withUnread(int unread) => ChatSource(
    roomId: roomId,
    network: network,
    handleId: handleId,
    muted: muted,
    unread: unread,
    bridge: bridge,
  );

  /// Whether [other] is this leg in every respect, not merely the same room.
  ///
  /// `==` is identity — the room — which is what a set of legs wants. This is
  /// the other question: has anything about the leg *changed*.
  bool sameContentAs(ChatSource other) =>
      other.roomId == roomId &&
      other.network == network &&
      other.handleId == handleId &&
      other.muted == muted &&
      other.unread == unread &&
      other.bridge == bridge;

  @override
  bool operator ==(Object other) =>
      other is ChatSource && other.roomId == roomId;

  @override
  int get hashCode => roomId.hashCode;
}

/// A conversation as the user sees it in the inbox.
///
/// A plain chat has exactly one source. A merged chat has several, one per
/// network, and is otherwise identical — the inbox and timeline never branch on
/// which it is.
@immutable
class Chat {
  const Chat({
    required this.id,
    required this.title,
    required this.sources,
    this.contactId,
    this.avatarUrl,
    this.lastMessage,
    this.lastReaction,
    DateTime? activityAt,
    this.unreadCount = 0,
    this.isGroup = false,
    this.isNoteToSelf = false,
    this.pinned = false,
    this.pinOrder,
    this.archived = false,
    this.muted = false,
    this.request,
    this.participantCount,
    this.reactedUpTo,
    this.openSince,
    this.unreadMention = false,
    this.canMentionEveryone = false,
    ChatNetwork? preferredSendNetwork,
  }) : _preferredSendNetwork = preferredSendNetwork,
       _activityAt = activityAt;

  /// Room id for a single-source chat; `merged:<contactId>` for a merged one.
  final String id;

  final String title;
  final List<ChatSource> sources;

  /// The unified contact this chat belongs to, when it is a DM.
  final String? contactId;

  final String? avatarUrl;
  final WeftMessage? lastMessage;

  /// The newest reaction in this conversation, from the user or from anyone
  /// else, or null when none is known.
  ///
  /// Beside [lastMessage] rather than in its place: a reaction is activity —
  /// somebody did something here, and the row should move up and say so — but
  /// it is not a message. Whatever asks "who spoke last" (needs-reply, reply
  /// reminders, the default send network, Siri) still gets the message.
  ///
  /// Carries [WeftMessage.reactionKey]; its kind and body are those of the
  /// message reacted to, where that message is known.
  final WeftMessage? lastReaction;

  /// When something last happened here, as far as the inbox's order goes.
  ///
  /// A message or a reaction, from either side — and nothing else. A contact
  /// changing their profile picture, a room renamed, a bridge updating its
  /// state or an edit to an old message is not news, and used to put the
  /// conversation on top of the inbox all the same.
  ///
  /// The newest of the two previews' times and `activityAt`, which a source
  /// passes for activity it knows the time of but cannot preview yet — a
  /// reaction still encrypted, a message being read back from a cache — and
  /// for a conversation with no activity at all, the time it has for it.
  DateTime? get lastActivityAt {
    DateTime? newest;
    for (final at in [
      lastMessage?.timestamp,
      lastReaction?.timestamp,
      _activityAt,
    ]) {
      if (at != null && (newest == null || at.isAfter(newest))) newest = at;
    }
    return newest;
  }

  final DateTime? _activityAt;

  /// [lastReaction] when it is newer than [lastMessage], else [lastMessage]:
  /// what the inbox row's preview line describes.
  WeftMessage? get lastActivity {
    final reaction = lastReaction;
    final message = lastMessage;
    if (reaction == null) return message;
    if (message == null || reaction.timestamp.isAfter(message.timestamp)) {
      return reaction;
    }
    return message;
  }

  /// Newest activity first, conversations with none known last.
  ///
  /// A total order, unlike the "0 when either is null" it replaces, which made
  /// the sort's result depend on where the nulls happened to start.
  static int byActivity(Chat a, Chat b) {
    final at = a.lastActivityAt;
    final bt = b.lastActivityAt;
    if (at == null) return bt == null ? 0 : 1;
    if (bt == null) return -1;
    return bt.compareTo(at);
  }

  final int unreadCount;
  final bool isGroup;

  /// Whether this is the user's own chat with nobody else in it.
  ///
  /// Not a group and not a person either: there is no one to call, to wait
  /// for, or to read what was sent. [contactId] is null.
  final bool isNoteToSelf;
  final bool pinned;

  /// Where this pin stands among the others: the `order` of the room's
  /// `m.favourite` tag, lower first, or null for a pin without one — those
  /// follow the ordered pins. Meaningless unless [pinned]; see [PinOrder].
  final double? pinOrder;
  final bool archived;
  final bool muted;

  /// Where this conversation stands as a chat *request*, or null — the normal
  /// case — for a conversation that was never one.
  ///
  /// Null rather than a `none` member of [ChatRequestState] so that the
  /// ordinary path stays the default: `chat.request == null` is what almost
  /// every chat is, and a value everything had to compare against `none` would
  /// make the rare case the one the code is written around.
  final ChatRequestState? request;

  /// How many people are in this conversation *besides* the user, or null when
  /// the membership is not known.
  ///
  /// Carried for one purpose: the group read semantic. Blue ticks mean everyone
  /// has read it, and "everyone" is a number — without it a client holding one
  /// receipt cannot tell one reader out of one from one out of nine, and the
  /// honest answer is then to stop at delivered. See [resolveDeliveryState].
  ///
  /// Null is the normal state for a bridged group whose membership the bridge
  /// has not backfilled, and is not an error. It costs a mark that would have
  /// been wrong as often as it was right.
  final int? participantCount;

  /// How many people have to have read a message before it counts as read.
  ///
  /// [participantCount] when the membership is known, and **1 for a chat that is
  /// not a group** whatever the membership says — that is what "not a group"
  /// means, and a DM whose summary has not arrived would otherwise lose its blue
  /// ticks for no reason a user could name.
  ///
  /// Null only for a group whose size is genuinely unknown, where
  /// [resolveDeliveryState] stops at delivered rather than guessing: one receipt
  /// out of nine looks exactly like one out of one.
  /// When the newest message the user still has a reaction on was sent, or
  /// null when they have none that this device has seen.
  ///
  /// Their own reactions only — from their account, which is also where a
  /// double-puppeting bridge puts the ones made on the phone — and a reaction
  /// taken back no longer counts. Measured by the *message's* time, not the
  /// reaction's: a thumbs-up on the last thing someone said is what answers
  /// it, whenever it was pressed. Reply reminders and the "needs reply" filter
  /// read it, when the user lets a reaction count as a reply.
  final DateTime? reactedUpTo;

  /// When the first message was sent that the user has not written anything
  /// after, or null when this device cannot say: it has not seen their last
  /// answer, or there may be messages between that it never got.
  ///
  /// Equal to the time of [lastMessage], that one is all that is open. For a
  /// chat whose last message is the user's it says nothing.
  final DateTime? openSince;

  /// [openSince] for the chats, or legs, of one person taken as one: the
  /// earliest, and null as soon as one is not known. Those the user had the
  /// last word in have nothing open.
  static DateTime? openSinceAcross(Iterable<Chat> chats) {
    DateTime? first;
    for (final chat in chats) {
      final last = chat.lastMessage;
      if (last == null || last.isOwn) continue;
      final since = chat.openSince;
      if (since == null) return null;
      if (first == null || since.isBefore(first)) first = since;
    }
    return first;
  }

  /// Whether a message the user has not read yet mentions them: by name, by
  /// id, or the whole room with `@room`. Only meaningful while
  /// [unreadCount] is above zero; the inbox row draws an `@` for it.
  final bool unreadMention;

  /// Whether the user may notify everyone here with `@room` — a group whose
  /// power levels let them, the `notifications.room` level Matrix checks
  /// before an `@room` pings anyone. False for a conversation with a person.
  final bool canMentionEveryone;

  int? get peerCount => participantCount ?? (isGroup ? null : 1);

  /// Whether this conversation is still waiting for the user to answer it.
  ///
  /// The inbox holds these out of the main list; the notification rules treat
  /// them differently; and nothing here sends a read receipt. See
  /// [ChatRequestPlan.markRead] for why that last one is the load-bearing part.
  bool get isPendingRequest => request == ChatRequestState.pending;

  final ChatNetwork? _preferredSendNetwork;

  /// The network the user picked for this chat, as given — [sendNetwork]
  /// is what it resolves to. For carrying a chat across a wire unchanged.
  ChatNetwork? get preferredSendNetwork => _preferredSendNetwork;

  bool get isMerged => sources.length > 1;

  /// Networks feeding this chat, in stable enum order.
  List<ChatNetwork> get networks {
    final seen = sources.map((s) => s.network).toSet();
    return ChatNetwork.values.where(seen.contains).toList(growable: false);
  }

  /// Rail entries feeding this chat: [networks], with each bridge Weft has
  /// no network for as an entry of its own.
  List<InboxNetwork> get inboxNetworks {
    final known = networks.where((n) => n != ChatNetwork.unknown);
    final bridges = <InboxNetwork>{
      for (final s in sources)
        if (s.network == ChatNetwork.unknown) s.inboxNetwork,
    };
    return [for (final n in known) InboxNetwork(n), ...bridges];
  }

  /// What to call [network] in this chat, and which picture it has: the
  /// bridge of the leg in [roomId], or else of the leg a send on [network]
  /// takes, when Weft has no network for it.
  InboxNetwork entryFor(ChatNetwork network, {String? roomId}) {
    final leg =
        sources.firstWhereOrNull(
          (s) => s.roomId == roomId && s.network == network,
        ) ??
        sourceFor(network);
    return leg?.inboxNetwork ?? InboxNetwork(network);
  }

  /// The bridge behind this chat when it is the only thing carrying it.
  BridgeIdentity? get soleBridge => switch (inboxNetworks) {
    [final only] => only.bridge,
    _ => null,
  };

  /// Which network an outgoing message rides.
  ///
  /// An explicit user choice always wins. Otherwise it defaults to the network
  /// of the last inbound message — replying on whichever app they actually used
  /// is nearly always what's wanted. Falls back to the first source so this is
  /// never null for a chat that has any source at all.
  ChatNetwork? get sendNetwork {
    if (_preferredSendNetwork != null &&
        sources.any((s) => s.network == _preferredSendNetwork)) {
      return _preferredSendNetwork;
    }
    final last = lastMessage;
    if (last != null &&
        !last.isOwn &&
        sources.any((s) => s.network == last.network)) {
      return last.network;
    }
    return sources.firstOrNull?.network;
  }

  /// True when [sendNetwork] came from an explicit user choice rather than
  /// being inferred, so the UI can show the chip as pinned.
  bool get hasExplicitSendNetwork =>
      _preferredSendNetwork != null &&
      sources.any((s) => s.network == _preferredSendNetwork);

  ChatSource? sourceFor(ChatNetwork network) =>
      sources.firstWhereOrNull((s) => s.network == network);

  List<String> get roomIds =>
      sources.map((s) => s.roomId).toList(growable: false);

  Chat copyWith({
    String? title,
    List<ChatSource>? sources,
    String? avatarUrl,
    WeftMessage? lastMessage,
    WeftMessage? lastReaction,
    int? unreadCount,
    bool? pinned,
    Object? pinOrder = _sentinel,
    bool? archived,
    bool? muted,
    Object? request = _sentinel,
    int? participantCount,
    DateTime? reactedUpTo,
    Object? openSince = _sentinel,
    bool? unreadMention,
    bool? canMentionEveryone,
    Object? preferredSendNetwork = _sentinel,
  }) {
    return Chat(
      id: id,
      title: title ?? this.title,
      sources: sources ?? this.sources,
      contactId: contactId,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      lastMessage: lastMessage ?? this.lastMessage,
      lastReaction: lastReaction ?? this.lastReaction,
      activityAt: _activityAt,
      unreadCount: unreadCount ?? this.unreadCount,
      isGroup: isGroup,
      isNoteToSelf: isNoteToSelf,
      pinned: pinned ?? this.pinned,
      pinOrder: identical(pinOrder, _sentinel)
          ? this.pinOrder
          : pinOrder as double?,
      archived: archived ?? this.archived,
      muted: muted ?? this.muted,
      // A sentinel rather than `??`, because clearing it is what accepting a
      // request *is*: an accepted conversation is an ordinary one, and a null
      // that meant "leave it alone" would leave the row in the requests
      // section for ever.
      request: identical(request, _sentinel)
          ? this.request
          : request as ChatRequestState?,
      participantCount: participantCount ?? this.participantCount,
      reactedUpTo: reactedUpTo ?? this.reactedUpTo,
      openSince: identical(openSince, _sentinel)
          ? this.openSince
          : openSince as DateTime?,
      unreadMention: unreadMention ?? this.unreadMention,
      canMentionEveryone: canMentionEveryone ?? this.canMentionEveryone,
      preferredSendNetwork: identical(preferredSendNetwork, _sentinel)
          ? _preferredSendNetwork
          : preferredSendNetwork as ChatNetwork?,
    );
  }

  static const Object _sentinel = Object();

  /// Whether [other] is this conversation in every respect that can be drawn
  /// or acted on, not merely the same conversation.
  ///
  /// `==` is identity — two snapshots of one chat are equal, which is what
  /// keeps a selection or a lookup stable across syncs. That makes it the
  /// wrong question for "does this row need redrawing", and every sync hands
  /// out a fresh [Chat] per conversation whether or not anything moved: a
  /// consumer comparing with `==` never redraws, and one comparing by
  /// reference always does. This is the comparison in between, and it covers
  /// **every** field — one left out is one that can change without the screen
  /// noticing.
  bool sameContentAs(Chat other) {
    if (identical(this, other)) return true;
    if (other.id != id ||
        other.title != title ||
        other.unreadCount != unreadCount ||
        other.avatarUrl != avatarUrl ||
        other.contactId != contactId ||
        other.isGroup != isGroup ||
        other.isNoteToSelf != isNoteToSelf ||
        other.pinned != pinned ||
        other.pinOrder != pinOrder ||
        other.archived != archived ||
        other.muted != muted ||
        other.request != request ||
        other.participantCount != participantCount ||
        other.reactedUpTo != reactedUpTo ||
        other.openSince != openSince ||
        other.unreadMention != unreadMention ||
        other.canMentionEveryone != canMentionEveryone ||
        other._preferredSendNetwork != _preferredSendNetwork ||
        other._activityAt != _activityAt ||
        other.sources.length != sources.length) {
      return false;
    }
    for (var i = 0; i < sources.length; i++) {
      if (!sources[i].sameContentAs(other.sources[i])) return false;
    }
    return _samePreview(lastMessage, other.lastMessage) &&
        _samePreview(lastReaction, other.lastReaction);
  }

  static bool _samePreview(WeftMessage? last, WeftMessage? otherLast) {
    if (identical(last, otherLast)) return true;
    if (last == null || otherLast == null) return false;
    // `WeftMessage ==` is the event plus everything that can change for it;
    // the rest is what the inbox row also reads off a preview.
    return last == otherLast &&
        last.timestamp == otherLast.timestamp &&
        last.kind == otherLast.kind &&
        last.isOwn == otherLast.isOwn &&
        last.network == otherLast.network &&
        last.senderName == otherLast.senderName &&
        last.replyToEventId == otherLast.replyToEventId &&
        last.reactionKey == otherLast.reactionKey;
  }

  /// Whether two inboxes hold the same conversations, in the same order, with
  /// nothing about any of them changed.
  static bool sameContentList(List<Chat> a, List<Chat> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!a[i].sameContentAs(b[i])) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) => other is Chat && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Chat($id, "$title", ${sources.length} sources)';
}
