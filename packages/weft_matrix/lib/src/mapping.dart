import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import 'bridge_state.dart' show isBridgeStateReport;
import 'ghost_names.dart';
import 'network_mute.dart';
import 'polls.dart';

/// State event types bridges use to announce themselves.
const List<String> bridgeStateEventTypes = ['m.bridge', 'uk.half-shot.bridge'];

/// Reads the network out of an `m.bridge` state event's content.
///
/// Shape per MSC2346: `{"protocol": {"id": "whatsapp", "displayname": "..."}}`.
/// Some bridges put a bare string in `protocol` instead, so both are accepted.
ChatNetwork networkFromBridgeStateContent(Map<String, Object?>? content) {
  if (content == null) return ChatNetwork.unknown;

  // Every spelling the event carries, tried until one resolves: an id that
  // is a repository URL — "github.com/bostrot/mautrix-mattermost" is real —
  // must not eclipse the displayname and bridgebot sitting beside it.
  final protocol = content['protocol'];
  final candidates = <String>[
    if (protocol is String) protocol,
    if (protocol is Map) ...[
      if (protocol['id'] is String) protocol['id'] as String,
      if (protocol['displayname'] is String) protocol['displayname'] as String,
    ],
  ];
  for (final candidate in candidates) {
    final network = ChatNetwork.fromBridgeProtocol(candidate);
    if (network != ChatNetwork.unknown) return network;
  }

  // The bridgebot's localpart still names the network.
  final bridgebot = content['bridgebot'];
  if (bridgebot is String) return networkFromBridgeBotId(bridgebot);

  return ChatNetwork.unknown;
}

/// The bridge an `m.bridge` state event's content announces, when Weft has no
/// [ChatNetwork] for it — null when it has one, or the event names nothing.
///
/// Its name and picture are the bridge's own (`protocol.displayname`,
/// `protocol.avatar_url`); [avatarUrl] is the raw `mxc://` URI, for the
/// caller to turn into something fetchable.
BridgeIdentity? unknownBridgeFromStateContent(Map<String, Object?>? content) {
  if (content == null) return null;
  if (networkFromBridgeStateContent(content) != ChatNetwork.unknown) {
    return null;
  }
  final protocol = content['protocol'];
  final bridgebot = content['bridgebot'];
  return switch (protocol) {
    final String id => BridgeIdentity.fromProtocol(id),
    final Map<Object?, Object?> p => BridgeIdentity.fromProtocol(
      p['id'] as String? ?? p['displayname'] as String?,
      displayName: p['displayname'] as String?,
      avatarUrl: p['avatar_url'] as String?,
    ),
    _ when bridgebot is String => BridgeIdentity.fromProtocol(
      _botLocalpart(bridgebot),
    ),
    _ => null,
  };
}

/// The bridge Weft has no network for that stamped [room], if one did.
BridgeIdentity? unknownBridgeOf(sdk.Room room) {
  for (final type in bridgeStateEventTypes) {
    for (final event in room.states[type]?.values ?? const <sdk.Event>[]) {
      final bridge = unknownBridgeFromStateContent(event.content);
      if (bridge != null) return bridge;
    }
  }
  return null;
}

/// Resolves the network from a bridge *bot* id, e.g. `@whatsappbot:example.org`.
///
/// Distinct from [networkFromUserId]: a bridgebot localpart usually has no
/// underscore to split on, and instead carries a `bot` suffix. Returns
/// [ChatNetwork.unknown] rather than defaulting to Matrix, because a caller
/// asking about a bridgebot wants to know when the answer is "no idea".
ChatNetwork networkFromBridgeBotId(String userId) =>
    ChatNetwork.fromBridgeProtocol(_botLocalpart(userId));

/// The part of a bridge bot's id that names its network.
String _botLocalpart(String userId) {
  var localpart = userId.startsWith('@') ? userId.substring(1) : userId;
  final colon = localpart.indexOf(':');
  if (colon >= 0) localpart = localpart.substring(0, colon);
  if (localpart.startsWith('_')) localpart = localpart.substring(1);

  // `whatsappbot`, `whatsapp_bot` and `whatsapp` all name the same bridge.
  return localpart.replaceFirst(RegExp(r'[-_]?bot$'), '');
}

/// The system lines bridges relay from a ghost as `m.notice`, matched against
/// the whole body.
///
/// The wording is the bridges' own, which is English whatever the user's
/// language, and every pattern is anchored at both ends: a person who writes
/// "my security code changed, is that bad?" is not matched, and neither is a
/// bot's long notice that happens to mention one of these.
final List<RegExp> _networkSystemLines = [
  // WhatsApp, a contact reinstalling or changing phones.
  RegExp(r'^your security code with .{1,100} (has )?changed\b.{0,120}$'),
  // Signal, the same event under its own name.
  RegExp(r'^your safety number with .{1,100} (has )?changed\b.{0,120}$'),
  RegExp(r'^(the )?(message|chat) history (was|has been) synced\.?$'),
  RegExp(
    r"^.{1,100} joined (the group )?(via|using|from) "
    r"(an? |this group's |the )?(group )?(invite )?link\.?$",
  ),
  RegExp(r'^messages and calls are end-to-end encrypted\b.{0,200}$'),
  // WhatsApp, a message whose keys have not arrived yet. The bridge edits the
  // real message in when they do, which turns the line back into a bubble.
  RegExp(r'^decrypting message from whatsapp failed\b.{0,300}$'),
];

/// Whether [content], sent by [senderId], is the chat network narrating the
/// conversation rather than somebody in it; see [WeftMessage.isNetworkNotice].
///
/// Never the user's own events, and never the bridge bot's — those are
/// [WeftMessage.isBridgeNotice]. From anyone else, a bridge's
/// [bridgeActionMessageKey] marker settles it; without one, only an
/// `m.notice` whose single-line body is one of [_networkSystemLines]. A bare
/// `m.notice` is not enough: Discord and Telegram bots speak in notices, and
/// some bridges relay a person's words as one.
bool isNetworkSystemNotice(
  Map<String, Object?> content, {
  required String senderId,
  String? ownUserId,
}) {
  if (senderId == ownUserId || bridgeBotNetworkOf(senderId) != null) {
    return false;
  }
  final msgtype = content['msgtype'];
  if (msgtype != sdk.MessageTypes.Notice && msgtype != sdk.MessageTypes.Text) {
    return false;
  }
  if (content[bridgeActionMessageKey] is Map) return true;
  if (msgtype != sdk.MessageTypes.Notice) return false;
  final body = content['body'];
  if (body is! String) return false;
  final line = body.trim().toLowerCase();
  if (line.isEmpty || line.contains('\n')) return false;
  return _networkSystemLines.any((pattern) => pattern.hasMatch(line));
}

/// The network [userId] bridges, if that account is a bridge bot at all.
///
/// A bridge bot's localpart names its network and ends in `bot`. Both halves
/// are required: `@signalbot:hs` is a bridge, while a person who happens to be
/// called `@signal:hs` is not, and one relay bot must not be able to rename
/// somebody's account. [ChatNetwork.matrix] is rejected for the same reason —
/// `@matrixbot:hs` is somebody's homeserver bot, not a bridge into Matrix.
///
/// Null rather than [ChatNetwork.unknown] for "not a bridge bot", so a caller
/// can tell the two answers apart in a single check.
ChatNetwork? bridgeBotNetworkOf(String userId) {
  var localpart = userId.split(':').first;
  if (localpart.startsWith('@')) localpart = localpart.substring(1);
  if (!localpart.endsWith('bot')) return null;

  final network = networkFromBridgeBotId(userId);
  if (network == ChatNetwork.unknown || network == ChatNetwork.matrix) {
    return null;
  }
  return network;
}

/// The bridge bot in [room], and the network it bridges, if one is a member.
({ChatNetwork network, String userId})? bridgeBotIn(sdk.Room room) {
  for (final participant in room.getParticipants()) {
    final network = bridgeBotNetworkOf(participant.id);
    if (network == null) continue;
    return (network: network, userId: participant.id);
  }
  return null;
}

/// Infers the network from a user id.
///
/// Bridge ghosts are namespaced by the bridge — `@whatsapp_4915112345678:hs`,
/// `@_discord_12345:hs`, `@telegram_9876:hs`. A localpart with no underscore is
/// a native Matrix account.
///
/// This is a heuristic and deliberately secondary to [networkFromBridgeStateContent]:
/// a real user who happens to be called `@signal_fan:hs` would be misread, which
/// is why room state wins whenever it exists.
ChatNetwork networkFromUserId(String userId) {
  var localpart = userId.startsWith('@') ? userId.substring(1) : userId;
  final colon = localpart.indexOf(':');
  if (colon >= 0) localpart = localpart.substring(0, colon);

  // Some bridges prefix with an underscore to keep ghosts out of search.
  if (localpart.startsWith('_')) localpart = localpart.substring(1);

  final underscore = localpart.indexOf('_');
  if (underscore <= 0) return ChatNetwork.matrix;

  final candidate = ChatNetwork.fromBridgeProtocol(
    localpart.substring(0, underscore),
  );
  return candidate == ChatNetwork.unknown ? ChatNetwork.matrix : candidate;
}

/// Determines which network a room belongs to.
///
/// Room state first — [ChatNetwork.unknown] for a bridge Weft has no network
/// for, see [unknownBridgeOf] — then the ghost-localpart heuristic across the
/// room's members, then Matrix as the honest default.
ChatNetwork networkForRoom(sdk.Room room) {
  for (final type in bridgeStateEventTypes) {
    final states = room.states[type];
    if (states == null) continue;
    for (final event in states.values) {
      final network = networkFromBridgeStateContent(event.content);
      if (network != ChatNetwork.unknown) return network;
    }
  }

  // A bridge Weft has no network for is still a bridge: its rooms are its
  // own, not Matrix chats, and the inbox gives them its name.
  if (unknownBridgeOf(room) != null) return ChatNetwork.unknown;

  // Who *created* the room outranks who is in it: a bridge portal is created
  // by the bridge bot, while a Matrix-native room a bridge merely relays
  // into is created by a person.
  final creator = room.getState(sdk.EventTypes.RoomCreate)?.senderId;
  if (creator != null) {
    final fromCreator = networkFromBridgeBotId(creator);
    if (fromCreator != ChatNetwork.unknown) return fromCreator;
  }

  // Ghost-localpart fallback, by *majority*: one bridged ghost invited into
  // a Matrix room must not re-badge the whole room — that is exactly how a
  // native group with a single relay ghost stopped being a Matrix chat.
  final tally = <ChatNetwork, int>{};
  var others = 0;
  for (final participant in room.getParticipants()) {
    if (participant.id == room.client.userID) continue;
    others++;
    final network = networkFromUserId(participant.id);
    if (network != ChatNetwork.matrix) {
      tally[network] = (tally[network] ?? 0) + 1;
    }
  }
  for (final entry in tally.entries) {
    if (entry.value * 2 > others) return entry.key;
  }

  return ChatNetwork.matrix;
}

/// Maps a Matrix msgtype onto Weft's content kinds.
MessageKind messageKindFromMsgtype(String? msgtype, {bool isVoice = false}) {
  return switch (msgtype) {
    sdk.MessageTypes.Image => MessageKind.image,
    sdk.MessageTypes.Video => MessageKind.video,
    sdk.MessageTypes.Audio => isVoice ? MessageKind.voice : MessageKind.audio,
    sdk.MessageTypes.File => MessageKind.file,
    sdk.MessageTypes.Location => MessageKind.location,
    sdk.MessageTypes.Sticker => MessageKind.sticker,
    sdk.MessageTypes.Emote || sdk.MessageTypes.Notice => MessageKind.text,
    _ => MessageKind.text,
  };
}

/// Whether an audio event is a voice message rather than a music file.
///
/// MSC3245 marks voice messages with an `org.matrix.msc3245.voice` key; most
/// bridges set it, and the waveform extension is a reliable secondary signal.
bool isVoiceMessage(Map<String, Object?> content) {
  return content.containsKey('org.matrix.msc3245.voice') ||
      content.containsKey('org.matrix.msc1767.audio');
}

/// Converts a Matrix event into Weft's message model.
///
/// Returns null for events that are not conversation content — state changes,
/// reactions, replacements, and anything else the timeline should not render as
/// a bubble of its own.
///
/// Relations are folded *in* rather than rendered beside: a message carries the
/// reactions annotating it, the versions replacing it, and the id it answers.
/// All three need [timeline], because the SDK holds relations in the timeline's
/// aggregation tree rather than on the event — with no timeline this maps the
/// event exactly as it arrived, which is right for the inbox preview and wrong
/// for a bubble.
///
/// [resolveSender] decides which annotations are the same person; see
/// [MergedIdentityResolver]. The default treats every sender as their own
/// person, which is correct for an unmerged chat and for the inbox.
///
/// [people] names the merged contacts among the people in it: the sender, who
/// is mentioned, who voted or answered. See [PeopleLookup].
WeftMessage? mapEvent(
  sdk.Event event, {
  required ChatNetwork network,
  required String? ownUserId,
  sdk.Timeline? timeline,
  MergedIdentityResolver resolveSender = senderIsIdentity,
  PeopleLookup people = nobodyKnown,
}) {
  // A command Sennit sent the room's bridge, a mute carried to the network.
  // The bridge acts on it; the conversation has nothing to show for it.
  if (event.type == sdk.EventTypes.Message && isBridgeCommand(event.content)) {
    return null;
  }

  // An invitation's `.ics`, sent next to its card for people on a network:
  // the card already shows everything in it.
  if (isCalendarFileCompanion(event.content)) return null;

  // MSC3381 polls, both the unstable prefix every bridge sends today and the
  // stable one they will. The start event is the bubble; responses and the
  // end event are folded in from its reference relations, so the tally is
  // wherever the timeline has aggregated it to. WhatsApp and Signal deliver
  // theirs as an m.room.message carrying the poll block, so the content
  // decides, not only the type — and such a message whose block is unusable
  // still has its text to show.
  final pollType =
      event.type == kPollStartUnstable || event.type == kPollStartStable;
  final pollMessage =
      event.type == sdk.EventTypes.Message &&
      !event.redacted &&
      event.content[kPollStartUnstable] is Map;
  final poll = pollType || pollMessage
      ? _pollFrom(
          event,
          timeline: timeline,
          ownUserId: ownUserId,
          people: people,
        )
      : null;
  if (pollType && poll == null) return null;
  if (poll != null) {
    return WeftMessage(
      eventId: event.eventId,
      roomId: event.roomId ?? '',
      network: network,
      senderId: event.senderId,
      senderName: memberName(event.senderFromMemoryOrFallback, network, people),
      timestamp: event.originServerTs,
      kind: MessageKind.poll,
      isOwn: event.senderId == ownUserId,
      body: poll.question,
      redacted: event.redacted,
      deliveryState: _deliveryFor(event),
      poll: poll,
    );
  }

  // A Weft calendar invitation rides an ordinary message under a custom key,
  // so every other client still shows the text (and the .ics, where one was
  // attached). Weft peers additionally get the negotiation: answers arrive as
  // reference relations and fold onto the invite here.
  // The newest version of the event, because a moved appointment arrives as
  // an m.replace and the block worth reading is the replacement's.
  final display = timeline == null ? event : event.getDisplayEvent(timeline);
  if (display.content[kCalendarInviteKey] is Map ||
      event.content[kCalendarInviteKey] is Map) {
    final invite = _calendarInviteFrom(
      display.content[kCalendarInviteKey] is Map ? display : event,
      relationsOf: event,
      timeline: timeline,
      people: people,
    );
    if (invite != null) {
      return WeftMessage(
        eventId: event.eventId,
        roomId: event.roomId ?? '',
        network: network,
        senderId: event.senderId,
        senderName: memberName(
          event.senderFromMemoryOrFallback,
          network,
          people,
        ),
        timestamp: event.originServerTs,
        kind: MessageKind.event,
        isOwn: event.senderId == ownUserId,
        body: display.text,
        redacted: event.redacted,
        deliveryState: _deliveryFor(event),
        calendarInvite: invite,
      );
    }
  }

  // A call leaves marks in the room, and a conversation that hides them reads
  // as if nothing happened — "someone called" is exactly the kind of event a
  // person scrolls back to find. Invite, hangup and reject are the three that
  // mean something to a reader; answer, candidates and renegotiation are
  // plumbing.
  if (_callEventBodies.containsKey(event.type)) {
    return WeftMessage(
      eventId: event.eventId,
      roomId: event.roomId ?? '',
      network: network,
      senderId: event.senderId,
      senderName: memberName(event.senderFromMemoryOrFallback, network, people),
      timestamp: event.originServerTs,
      kind: MessageKind.event,
      isOwn: event.senderId == ownUserId,
      body: _callEventBodies[event.type]!,
      redacted: event.redacted,
      deliveryState: _deliveryFor(event),
    );
  }

  if (event.type != sdk.EventTypes.Message &&
      event.type != sdk.EventTypes.Sticker &&
      event.type != sdk.EventTypes.Encrypted) {
    return null;
  }

  final content = event.content;

  // A replacement is a relation wearing a message's clothes: same type, same
  // msgtype, a body of `* the new text` for clients that do not understand
  // edits. Rendering it is how an edited message becomes two bubbles, the
  // second one starting with a star.
  if (editTargetEventId(content) != null) return null;

  final msgtype = content['msgtype'] as String?;

  // An invitation whose custom block a bridge stripped down to the readable
  // line. Rebuilt here so the receiving Weft gets the same card the sender
  // rendered, answers folding in from the local room's relations. Notice too:
  // some bridges echo relayed messages as m.notice.
  if (msgtype == sdk.MessageTypes.Text ||
      msgtype == sdk.MessageTypes.Notice ||
      isCalendarFile(content)) {
    final bridgedInvite = _bridgedCalendarInviteFrom(
      display,
      relationsOf: event,
      timeline: timeline,
      people: people,
    );
    if (bridgedInvite == null && event.text.contains('📅')) {
      // A calendar-looking body that did not parse. Its length and type only:
      // the body is the user's message and never goes into a log.
      // ignore: avoid_print
      print(
        'weft: calendar-looking body did not parse as an invite '
        '(${event.text.length} chars, msgtype: $msgtype)',
      );
    }
    if (bridgedInvite != null) {
      return WeftMessage(
        eventId: event.eventId,
        roomId: event.roomId ?? '',
        network: network,
        senderId: event.senderId,
        senderName: memberName(
          event.senderFromMemoryOrFallback,
          network,
          people,
        ),
        timestamp: event.originServerTs,
        kind: MessageKind.event,
        isOwn: event.senderId == ownUserId,
        body: display.text,
        redacted: event.redacted,
        deliveryState: _deliveryFor(event),
        calendarInvite: bridgedInvite,
      );
    }
  }

  final voice = isVoiceMessage(content);

  // An event this device has no key for. The SDK hands it over with its own
  // English error as the body ("The sender has not sent us the session key."),
  // which read as something the other person had said; the flag lets the UI say
  // it in the user's language.
  final undecryptable =
      event.type == sdk.EventTypes.Encrypted ||
      msgtype == sdk.MessageTypes.BadEncrypted;

  final message = WeftMessage(
    eventId: event.eventId,
    roomId: event.roomId ?? '',
    network: network,
    senderId: event.senderId,
    senderName: memberName(event.senderFromMemoryOrFallback, network, people),
    timestamp: event.originServerTs,
    kind: event.type == sdk.EventTypes.Sticker
        ? MessageKind.sticker
        : messageKindFromMsgtype(msgtype, isVoice: voice),
    isOwn: event.senderId == ownUserId,
    // `== true` rather than a truthiness test: the key is a bool on the wire,
    // and a sender that put a string there meant something this build does not
    // understand. Reading that as "machine-written" would suppress a real
    // person's reply.
    isAutoReply: content[kAutoReplyKey] == true,
    // The bridge narrating its own connection state. `m.notice` alone is not
    // enough — some bridges relay a person's words as a notice — so the sender
    // has to be the bridge bot account itself, never one of its ghosts. What
    // it reports as a state it sends as text when something is wrong.
    isBridgeNotice:
        (msgtype == sdk.MessageTypes.Notice &&
            bridgeBotNetworkOf(event.senderId) != null) ||
        isBridgeStateReport(content, senderId: event.senderId),
    isNetworkNotice:
        !event.redacted &&
        isNetworkSystemNotice(
          content,
          senderId: event.senderId,
          ownUserId: ownUserId,
        ),
    // The event as sent. Edits are applied below, from the replacement chain,
    // rather than trusted from here: the body is the *original* text until
    // someone asks the timeline for the display event.
    //
    // `event.text`, NOT `event.body`: the SDK's `body` getter substitutes
    // 'Unknown message format of type "m.room.message"' when the content has
    // no body key — which perfectly legal bridged media (captionless photos,
    // albums) sometimes does, and which then rendered as that sentence in the
    // middle of a conversation.
    body: event.redacted || undecryptable
        ? ''
        : (event.text.isNotEmpty ? event.text : _fallbackBody(content)),
    formattedBody: event.redacted ? null : formattedBodyOf(content),
    replyToEventId: replyTargetEventId(content),
    replyPreview: storyReplyPreview(content, network: network, people: people),
    threadRootId: threadRootEventId(content),
    threadName: threadNameFromContent(content),
    redacted: event.redacted,
    deliveryState: _deliveryFor(event),
    // Marks the message as carrying a file. The value is not a fetchable URL
    // for encrypted rooms, so the UI asks the repository for bytes instead —
    // this only records that something is there to load.
    attachmentUrl: _hasAttachment(content) ? event.eventId : null,
    attachmentName: _attachmentName(content),
    geoUri: content['geo_uri'] is String ? content['geo_uri'] as String : null,
    durationMs: _durationMs(content),
    mediaWidth: _positiveInfoInt(content, 'w'),
    mediaHeight: _positiveInfoInt(content, 'h'),
    mediaSizeBytes: _positiveInfoInt(content, 'size'),
    mediaMimeType: _infoMimeType(content),
    playsAsGif: isGifVideo(content),
    mediaSpoiler: isMediaSpoiler(content),
    encrypted: event.room.encrypted,
    undecryptable: undecryptable,
    bridgedLinkPreviews: event.redacted ? null : bridgedLinkPreviewsOf(content),
  );

  // A redacted event has no content left to relate to. Its edits and its
  // reactions are gone from the server too, and showing a tally over "message
  // deleted" would be showing a count of something nobody can read.
  if (timeline == null || event.redacted) {
    return _withMentionNames(message, people);
  }

  final resolution = applyEdits(editsFor(event, timeline), message);
  final reactions = aggregateReactions(
    events: reactionsFor(event, timeline),
    resolveSender: resolveSender,
    localUserId: ownUserId,
  );
  if (resolution.history.isEmpty && reactions.isEmpty) {
    return _withMentionNames(message, people);
  }

  return _withMentionNames(
    resolution.message.copyWith(
      editHistory: resolution.history,
      reactions: reactions,
    ),
    people,
  );
}

/// [message] with what the user calls the merged contacts its text mentions.
WeftMessage _withMentionNames(WeftMessage message, PeopleLookup people) {
  final names = mentionNamesIn(
    body: message.body,
    formattedBody: message.formattedBody,
    people: people,
  );
  return names.isEmpty ? message : message.copyWith(mentionNames: names);
}

/// [event] as a line about who is in the group, or null when it is not one
/// worth a line.
///
/// Only an `m.room.member` event, and only one a reader of the group would
/// want to see: someone joining, leaving, being added, invited, removed or
/// banned, or changing their name. Not a line:
///
/// - the user's own membership — their join when a portal is made, their
///   own leave — which they already know about;
/// - a bridge bot's, which is plumbing;
/// - an avatar change, and a profile refresh that changed nothing;
/// - an invitation a bridge bot sends, and a bridged ghost's join after
///   somebody else's invitation: the network already said "added", and the
///   join is the bridge acting it out;
/// - an invitation withdrawn, an unban and a knock.
///
/// Deliberately separate from [mapEvent]: the notification path and the
/// inbox preview map through that, and a membership change must reach
/// neither. Only the open timeline calls this.
///
/// Names come from the event itself — what the person was called when it
/// happened — and go through [ghostDisplayName], so a bridged ghost reads as
/// the contact's name rather than its id. A merged contact goes by the name
/// [people] has for them, then and now.
WeftMessage? mapMembershipChange(
  sdk.Event event, {
  required ChatNetwork network,
  required String? ownUserId,
  PeopleLookup people = nobodyKnown,
}) {
  if (event.type != sdk.EventTypes.RoomMember || event.redacted) return null;
  final targetId = event.stateKey;
  if (targetId == null || targetId.isEmpty || targetId == ownUserId) {
    return null;
  }
  if (bridgeBotNetworkOf(targetId) != null) return null;

  final content = event.content;
  final prev = event.prevContent ?? const <String, Object?>{};
  final now = content['membership'];
  final before = prev['membership'];
  final actorId = event.senderId;
  final byOther = actorId != targetId;
  final byBot = bridgeBotNetworkOf(actorId) != null;
  // A bridged group has no invitations: someone is put in, and that is all.
  final bridged = network != ChatNetwork.matrix;

  String? nameIn(Map<String, Object?> source) {
    final name = source['displayname'];
    return name is String && name.trim().isNotEmpty ? name : null;
  }

  String nameOf(String? name) => ghostDisplayName(
    name == null
        ? event.room.unsafeGetUserFromMemoryOrFallback(targetId)
        : sdk.User(targetId, displayName: name, room: event.room),
    network,
  );

  final MembershipChangeKind kind;
  var withActor = false;
  String? newName;
  switch (now) {
    case 'join' when before == 'join':
      final from = nameIn(prev);
      final to = nameIn(content);
      if (from == null || to == null) return null;
      if (nameOf(from) == nameOf(to)) return null;
      kind = MembershipChangeKind.renamed;
      newName = nameOf(to);
    case 'join':
      if (before == 'invite') {
        final invitedBy = event.unsigned?['prev_sender'];
        if (bridged &&
            invitedBy is String &&
            invitedBy != targetId &&
            bridgeBotNetworkOf(invitedBy) == null) {
          return null;
        }
      }
      kind = MembershipChangeKind.joined;
    case 'invite':
      if (!byOther || byBot || before == 'join') return null;
      kind = bridged
          ? MembershipChangeKind.added
          : MembershipChangeKind.invited;
      withActor = true;
    case 'leave' when !byOther:
      if (before == 'invite') {
        kind = MembershipChangeKind.declined;
      } else if (before == 'join') {
        kind = MembershipChangeKind.left;
      } else {
        return null;
      }
    case 'leave':
      if (before != 'join') return null;
      // A bridge bot taking a ghost out is the network saying they are gone,
      // with nobody to name as having done it.
      kind = byBot ? MembershipChangeKind.left : MembershipChangeKind.removed;
      withActor = !byBot;
    case 'ban':
      if (before == 'ban') return null;
      if (byBot) {
        if (before != 'join') return null;
        kind = MembershipChangeKind.left;
      } else {
        kind = MembershipChangeKind.banned;
        withActor = true;
      }
    default:
      return null;
  }

  final person = people(targetId)?.name;
  // The network caught up with the name the user already sees.
  if (person != null && person == newName) return null;

  final change = MembershipChange(
    kind: kind,
    targetId: targetId,
    targetName:
        person ??
        nameOf(
          kind == MembershipChangeKind.renamed
              ? nameIn(prev)
              : nameIn(content) ?? nameIn(prev),
        ),
    actorId: withActor ? actorId : null,
    actorName: withActor
        ? memberName(event.senderFromMemoryOrFallback, network, people)
        : null,
    newName: newName,
  );

  return WeftMessage(
    eventId: event.eventId,
    roomId: event.roomId ?? '',
    network: network,
    senderId: actorId,
    senderName: memberName(event.senderFromMemoryOrFallback, network, people),
    timestamp: event.originServerTs,
    kind: MessageKind.text,
    isOwn: actorId == ownUserId,
    // The group narrating itself: quiet everywhere the network's own lines
    // already are — no notification, no badge, nothing for the AI to read.
    isNetworkNotice: true,
    membershipChange: change,
  );
}

/// The link previews the sender attached, or null when they attached none.
///
/// [bridgeLinkPreviewsKey] is what the mautrix bridges write — WhatsApp,
/// Signal and Telegram all carry the preview the remote app showed — and
/// `m.url_previews` is MSC4095's name for the same list. Either is read as-is;
/// cleaning happens in `embeddedLinkPreview`, which is where the rest of the
/// preview path's sanitising lives.
///
/// An empty list is returned as an empty list, not as null: it is a sender
/// saying "no preview for this one", which the card honours.
List<Map<String, Object?>>? bridgedLinkPreviewsOf(
  Map<String, Object?> content,
) {
  final raw = content[bridgeLinkPreviewsKey] ?? content[_urlPreviews];
  if (raw is! List) return null;
  return [
    for (final entry in raw)
      if (entry is Map) entry.cast<String, Object?>(),
  ];
}

const String _urlPreviews = 'm.url_previews';

/// The sender's HTML body, when they sent one in the format Matrix defines.
///
/// Guarded on `format` rather than on the key's presence: `formatted_body`
/// without `org.matrix.custom.html` beside it is a body in some *other* format,
/// and handing it to an HTML parser would be reading a document in a language
/// nobody claimed it was written in. Empty is treated as absent, since a sender
/// that set the key to `""` meant no formatting.
String? formattedBodyOf(Map<String, Object?> content) {
  if (content['format'] != 'org.matrix.custom.html') return null;
  final formatted = content['formatted_body'];
  return formatted is String && formatted.isNotEmpty ? formatted : null;
}

/// Extracts a rich reply's target.
///
/// Replies are *not* an `m.relates_to` rel_type — they are the nested
/// `m.in_reply_to` object, which is why this can't go through the SDK's
/// `relationshipType`.
String? replyTargetEventId(Map<String, Object?> content) {
  final relatesTo = content['m.relates_to'];
  if (relatesTo is! Map) return null;

  final inReplyTo = relatesTo['m.in_reply_to'];
  if (inReplyTo is! Map) return null;

  final eventId = inReplyTo['event_id'];
  return eventId is String && eventId.isNotEmpty ? eventId : null;
}

/// The thread this event hangs off, or null when it is a room-level message.
///
/// Read from `rel_type` and pointedly **not** from the nested `m.in_reply_to`
/// beside it, which is where [replyTargetEventId] looks. Nearly every thread
/// reply carries both: the spec has the sender add a reply fallback so that a
/// client with no thread support renders the exchange as a chain rather than
/// losing it. Reading the fallback as a thread relation would put every ordinary
/// reply in a room into a thread of its own, and a group chat would come apart
/// into one thread per answer.
///
/// The event id is required to be a non-empty string. A `rel_type` of `m.thread`
/// with no `event_id` is a relation to nothing, and treating it as a thread root
/// of `""` would gather every such event into one phantom thread.
String? threadRootEventId(Map<String, Object?> content) {
  final relatesTo = content['m.relates_to'];
  if (relatesTo is! Map) return null;
  if (relatesTo['rel_type'] != 'm.thread') return null;

  final eventId = relatesTo['event_id'];
  return eventId is String && eventId.isNotEmpty ? eventId : null;
}

/// Vendor keys a bridge writes a forum topic's name into, in preference order.
///
/// Telegram forum topics have real names — "Bugs", "Off-topic" — and there is no
/// spec key for one: a Matrix thread has no name at all, only the message it
/// hangs off. The bridges that relay topics therefore invent a key, and the
/// spellings differ between mautrix-telegram and a bridge fork, so both are
/// read. An unknown bridge simply matches nothing and the thread falls back to
/// its root's own words, which is the Matrix answer.
const List<String> kThreadNameKeys = [
  bridgeThreadNameKey,
  'xyz.maubot.telegram.topic_name',
  'fi.mau.telegram.topic_name',
];

/// A bridged thread's name, when the bridge announced one.
///
/// Trimmed, and empty is treated as absent: a bridge that writes the key with no
/// value has told us nothing, and an indicator captioned with the empty string
/// reads as a rendering bug rather than as a topic with no name.
String? threadNameFromContent(Map<String, Object?> content) {
  for (final key in kThreadNameKeys) {
    final value = content[key];
    if (value is String) {
      final name = value.trim();
      if (name.isNotEmpty) return name;
    }
    // The fork nests it under an object rather than writing a bare string.
    if (value is Map) {
      final name = value['name'];
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
  }
  return null;
}

/// The event an `m.replace` replaces, or null when this is not a replacement.
///
/// The mirror of [replyTargetEventId], and the two must not be confused: a
/// reply quotes another message, a replacement *becomes* one. The rel_type is
/// what tells them apart, and both can be absent from the same relation block.
String? editTargetEventId(Map<String, Object?> content) {
  final relatesTo = content['m.relates_to'];
  if (relatesTo is! Map) return null;
  if (relatesTo['rel_type'] != sdk.RelationshipTypes.edit) return null;

  final eventId = relatesTo['event_id'];
  return eventId is String && eventId.isNotEmpty ? eventId : null;
}

/// The annotation key an `m.reaction` carries, or null when it carries none.
String? annotationKey(Map<String, Object?> content) {
  final relatesTo = content['m.relates_to'];
  if (relatesTo is! Map) return null;
  if (relatesTo['rel_type'] != sdk.RelationshipTypes.reaction) return null;

  final key = relatesTo['key'];
  return key is String && key.isNotEmpty ? key : null;
}

/// Maps an `m.reaction` event, or null for anything that is not one.
///
/// Null for a redacted annotation too, and by construction rather than by a
/// check: redaction strips `m.relates_to`, so an un-reacted reaction has no
/// target and no key left to read. That is the behaviour the tally wants —
/// counting it would leave a chip standing for a reaction the sender withdrew.
ReactionEvent? mapReaction(sdk.Event event) {
  if (event.type != sdk.EventTypes.Reaction) return null;

  final content = event.content;
  final relatesTo = content['m.relates_to'];
  if (relatesTo is! Map) return null;

  final targetId = relatesTo['event_id'];
  final key = annotationKey(content);
  if (targetId is! String || targetId.isEmpty || key == null) return null;

  return ReactionEvent(
    eventId: event.eventId,
    roomId: event.roomId ?? '',
    senderId: event.senderId,
    targetEventId: targetId,
    key: key,
    timestamp: event.originServerTs,
  );
}

/// The reaction [key] as words for a line of text: itself when it is an emoji,
/// and for a custom emoji (see `isImageReactionKey`) the shortcode its sender
/// attached — `:blobcat:` — or [kImageReactionStandIn] when there is none.
///
/// Only for the inbox and notification previews, which carry the key to show
/// it and do nothing else with it. The tallies keep the URI: reacting with the
/// same picture again has to send the same key.
String reactionKeyText(Map<String, Object?> content, String key) {
  if (!isImageReactionKey(key)) return key;
  for (final field in const ['shortcode', bridgeReactionShortcodeKey]) {
    final value = content[field];
    if (value is! String) continue;
    final name = value.trim().replaceAll(RegExp(r'^:+|:+$'), '');
    if (name.isNotEmpty) return ':$name:';
  }
  return kImageReactionStandIn;
}

/// Turns a reaction to one of the user's own messages into something the
/// notification rules can decide on, or null when it is not one.
///
/// [target] is the event the reaction was put on, which the caller has to
/// fetch: a reaction carries only its id. [isOwnSender] widens "the user"
/// past [ownUserId] to the bridge handles merged into their own contact — what
/// a bridge relays from their phone without double puppeting. Null when the
/// reaction is the user's own, when the target is somebody else's message — a thumbs-up between two
/// other people is not the user's business — or when either side does not map.
///
/// The result borrows the target's kind and text, so the notification renders
/// "Photo · beach.jpg" for a photo exactly as it would have for the photo
/// itself, and carries the emoji as [WeftMessage.reactionKey].
WeftMessage? mapReactionNotice(
  sdk.Event reaction, {
  required sdk.Event? target,
  required ChatNetwork network,
  required String? ownUserId,
  bool Function(String senderId)? isOwnSender,
  PeopleLookup people = nobodyKnown,
}) {
  final annotation = mapReaction(reaction);
  if (annotation == null || target == null || ownUserId == null) return null;
  bool own(String senderId) =>
      senderId == ownUserId || (isOwnSender?.call(senderId) ?? false);
  if (own(reaction.senderId)) return null;
  if (target.eventId != annotation.targetEventId) return null;
  if (!own(target.senderId)) return null;

  final reactedTo = mapEvent(
    target,
    network: network,
    ownUserId: ownUserId,
    people: people,
  );
  if (reactedTo == null || reactedTo.redacted) return null;

  return WeftMessage(
    eventId: reaction.eventId,
    roomId: reaction.roomId ?? '',
    network: network,
    senderId: reaction.senderId,
    senderName: memberName(
      reaction.senderFromMemoryOrFallback,
      network,
      people,
    ),
    timestamp: reaction.originServerTs,
    kind: reactedTo.kind,
    isOwn: false,
    reactionKey: reactionKeyText(reaction.content, annotation.key),
    replyToEventId: target.eventId,
    body: reactedTo.body,
    formattedBody: reactedTo.formattedBody,
    transcript: reactedTo.transcript,
    mentionNames: reactedTo.mentionNames,
  );
}

/// What an event does to a conversation's place in the inbox.
enum RoomActivityKind {
  /// Somebody said something: a message, a sticker, a poll, a call.
  message,

  /// Somebody reacted to something.
  reaction,
}

/// Whether [event] is news that moves its conversation up the inbox, and as
/// what — or null for everything that is not.
///
/// Matrix orders rooms by their newest event, whatever it is, so a bridged
/// contact changing their profile picture put the conversation on top with
/// nothing new in it. Only a message or a reaction counts here, from the user
/// or from anyone else. Not activity:
///
/// - state of any kind: membership and profile changes, the room's name,
///   avatar, topic, power levels, the bridge's own state;
/// - an edit (`m.replace`) — correcting an old message is not a new one, and
///   moving the row would put a three-day-old conversation on top for a typo;
/// - a poll vote or any other `m.reference`, receipts, typing, call plumbing;
/// - a bridge narrating its connection ([WeftMessage.isBridgeNotice]), the
///   network narrating the chat ([WeftMessage.isNetworkNotice]) and a server
///   notice;
/// - a withdrawn reaction — redaction strips its key.
///
/// A redacted *message* stays a message, at its own time: the row says
/// "message deleted" where it was, rather than falling back down.
///
/// An undecrypted event is judged by its relation, which Matrix keeps in the
/// clear for exactly this kind of question.
RoomActivityKind? roomActivityOf(sdk.Event event) {
  final content = event.content;
  final relatesTo = content['m.relates_to'];
  final relType = relatesTo is Map ? relatesTo['rel_type'] : null;
  switch (event.type) {
    case sdk.EventTypes.Reaction:
      // A bridge bot confirms a command with a tick on it. That is the bridge
      // talking to Sennit, not anyone talking to the user.
      if (bridgeBotNetworkOf(event.senderId) != null) return null;
      return annotationKey(content) == null ? null : RoomActivityKind.reaction;
    case sdk.EventTypes.Encrypted:
      return switch (relType) {
        sdk.RelationshipTypes.reaction => RoomActivityKind.reaction,
        sdk.RelationshipTypes.edit || sdk.RelationshipTypes.reference => null,
        _ => RoomActivityKind.message,
      };
    case sdk.EventTypes.Message:
      if (relType == sdk.RelationshipTypes.edit) return null;
      if (isBridgeCommand(content)) return null;
      if (isCalendarFileCompanion(content)) return null;
      final msgtype = content['msgtype'];
      if (msgtype == 'm.server_notice') return null;
      if (msgtype == sdk.MessageTypes.Notice &&
          bridgeBotNetworkOf(event.senderId) != null) {
        return null;
      }
      if (isBridgeStateReport(content, senderId: event.senderId)) return null;
      if (relType != sdk.RelationshipTypes.edit &&
          isNetworkSystemNotice(content, senderId: event.senderId)) {
        return null;
      }
      return RoomActivityKind.message;
    case sdk.EventTypes.Sticker ||
        kPollStartUnstable ||
        kPollStartStable ||
        sdk.EventTypes.CallInvite ||
        sdk.EventTypes.CallHangup ||
        sdk.EventTypes.CallReject:
      return RoomActivityKind.message;
  }
  return null;
}

/// [event] mapped for the inbox preview, reading as its newest version when
/// [edit] — the replacement the room last saw for it — is given.
///
/// The inbox has no timeline to aggregate edits from, only the one event the
/// room knows was last; without this, a message corrected after it was sent
/// previewed as nothing at all.
///
/// [isOwnSender] widens "the user" past [ownUserId] to the bridge handles
/// merged into their own contact, as [mapReactionNotice] does: a message they
/// sent from their phone through a bridge without double puppeting comes from
/// such a handle, and is their answer, not a message waiting for one.
WeftMessage? mapPreview(
  sdk.Event event, {
  required ChatNetwork network,
  required String? ownUserId,
  sdk.Event? edit,
  bool Function(String senderId)? isOwnSender,
  PeopleLookup people = nobodyKnown,
}) {
  final mapped = mapEvent(
    event,
    network: network,
    ownUserId: ownUserId,
    people: people,
  );
  final message =
      mapped != null &&
          !mapped.isOwn &&
          (isOwnSender?.call(mapped.senderId) ?? false)
      ? mapped.copyWith(isOwn: true)
      : mapped;
  final replacement = edit == null ? null : mapEdit(edit);
  if (message == null ||
      message.redacted ||
      replacement == null ||
      replacement.targetEventId != event.eventId) {
    return message;
  }
  return _withMentionNames(applyEdits([replacement], message).message, people);
}

/// A reaction as an inbox preview: the emoji, who put it there, and the
/// message it was put on, or null when [reaction] is not a live reaction.
///
/// [target] is the message reacted to, when it is at hand. Its kind and words
/// are borrowed so the row can say what was reacted to — "a photo", "see you
/// at six" — and without it the preview names the emoji alone. Unlike
/// [mapReactionNotice] it maps the user's own reactions too, and carries no
/// reply relation: the row would draw a reply arrow for it.
WeftMessage? mapReactionPreview(
  sdk.Event reaction, {
  required sdk.Event? target,
  required ChatNetwork network,
  required String? ownUserId,
  PeopleLookup people = nobodyKnown,
}) {
  final annotation = mapReaction(reaction);
  if (annotation == null) return null;
  final reactedTo = target == null || target.eventId != annotation.targetEventId
      ? null
      : mapEvent(
          target,
          network: network,
          ownUserId: ownUserId,
          people: people,
        );
  final readable = reactedTo != null && !reactedTo.redacted;

  return WeftMessage(
    eventId: reaction.eventId,
    roomId: reaction.roomId ?? '',
    network: network,
    senderId: reaction.senderId,
    senderName: memberName(
      reaction.senderFromMemoryOrFallback,
      network,
      people,
    ),
    timestamp: reaction.originServerTs,
    kind: readable ? reactedTo.kind : MessageKind.text,
    isOwn: reaction.senderId == ownUserId,
    reactionKey: reactionKeyText(reaction.content, annotation.key),
    body: readable ? spoilerSafePreview(reactedTo).body : '',
    transcript: readable ? reactedTo.transcript : null,
  );
}

/// Maps an `m.replace` event, or null for anything that is not one.
///
/// The replacement text comes from `m.new_content`, which is the authoritative
/// copy; the top-level `body` is the fallback the spec has senders prepend `* `
/// to so that clients which ignore edits still show something readable. Falling
/// back to it means stripping that star, or every edit in the history sheet
/// reads as a bullet list.
EditEvent? mapEdit(sdk.Event event) {
  if (event.type != sdk.EventTypes.Message) return null;

  final content = event.content;
  final targetId = editTargetEventId(content);
  if (targetId == null) return null;

  final newContent = content['m.new_content'];
  final replacement = newContent is Map<String, Object?> ? newContent : null;

  final body = replacement?['body'];
  return EditEvent(
    eventId: event.eventId,
    roomId: event.roomId ?? '',
    senderId: event.senderId,
    targetEventId: targetId,
    body: body is String ? body : _withoutEditFallback(event.body),
    formattedBody: replacement == null
        ? null
        : formattedBodyOf(replacement.cast<String, Object?>()),
    timestamp: event.originServerTs,
  );
}

/// Removes the `* ` a sender prepends to an edit's fallback body.
///
/// Only the first one, and only when it is followed by something: a message
/// that genuinely reads `* ` is a message about a bullet.
String _withoutEditFallback(String body) =>
    body.length > 2 && body.startsWith('* ') ? body.substring(2) : body;

/// The annotations [timeline] has aggregated against [event].
///
/// Read off the aggregation tree rather than by scanning the timeline, because
/// that tree is where the SDK removes a redacted annotation — a scan would keep
/// counting reactions their senders have taken back.
List<ReactionEvent> reactionsFor(sdk.Event event, sdk.Timeline timeline) =>
    event
        .aggregatedEvents(timeline, sdk.RelationshipTypes.reaction)
        .map(mapReaction)
        .whereType<ReactionEvent>()
        .toList(growable: false);

/// The replacements [timeline] has aggregated against [event].
///
/// Unfiltered by sender: `applyEdits` is what rejects an edit from anyone other
/// than the original author, and it reports what it rejected rather than
/// swallowing it, which is how a bridge attributing edits wrongly becomes
/// visible instead of silent.
List<EditEvent> editsFor(sdk.Event event, sdk.Timeline timeline) => event
    .aggregatedEvents(timeline, sdk.RelationshipTypes.edit)
    .map(mapEdit)
    .whereType<EditEvent>()
    .toList(growable: false);

DeliveryState? _deliveryFor(sdk.Event event) {
  // Matrix has no delivery receipts, only read receipts; `synced` means the
  // server accepted and echoed the event, which is the strongest guarantee
  // available at send time. Read state is applied separately from receipts.
  return switch (event.status) {
    sdk.EventStatus.error => DeliveryState.failed,
    sdk.EventStatus.sending => DeliveryState.sending,
    sdk.EventStatus.sent => DeliveryState.sent,
    sdk.EventStatus.synced => DeliveryState.delivered,
  };
}

/// Whether the event carries a file, plain (`url`) or encrypted (`file`).
bool _hasAttachment(Map<String, Object?> content) =>
    content['url'] is String || content['file'] is Map;

/// The MSC2530 `filename`, which is present only when `body` is a caption.
///
/// Guarded on there actually being an attachment, because `filename` beside no
/// file names nothing — and because the one thing this field is read for
/// downstream is "trust `body` as a caption verbatim". A text message carrying a
/// stray `filename` key would otherwise silence the filename heuristic for a
/// bubble that has no file in it at all.
///
/// A `filename` equal to `body` is treated as absent: several bridges write the
/// name into both keys for an uncaptioned photo, and taking that at face value
/// makes `IMG_4021.jpg` a caption and prints it under the picture — the exact
/// thing the key exists to prevent.
String? _attachmentName(Map<String, Object?> content) {
  if (!_hasAttachment(content)) return null;
  final name = content['filename'];
  if (name is! String || name.isEmpty) return null;
  return name == content['body'] ? null : name;
}

/// What to say for a message with no text and no top-level file.
///
/// A captionless photo says nothing — the bubble draws the picture. Anything
/// else is a shape this client does not know; it gets a quiet placeholder and
/// one diagnostic line naming the content *keys* (never the values — this is
/// message content) so the next report can say what the bridge actually sent.
String _fallbackBody(Map<String, Object?> content) {
  if (_hasAttachment(content)) return '';

  // Bridged albums: a list of media objects under a vendor key
  // (a gallery-images key and friends). Named rather than fetched —
  // per-part download needs upstream SDK support — but "album of 4 photos"
  // beats a sentence about message formats.
  for (final entry in content.entries) {
    final value = entry.value;
    if (value is List && value.isNotEmpty) {
      final first = value.first;
      if (first is Map && (first['url'] is String || first['file'] is Map)) {
        return value.length == 1
            ? 'A photo album'
            : 'A photo album of ${value.length} images';
      }
    }
  }

  assert(() {
    // ignore: avoid_print
    print(
      'weft: unrenderable m.room.message, '
      'msgtype=${content['msgtype']}, keys=${content.keys.toList()}',
    );
    return true;
  }());
  final msgtype = content['msgtype'];
  return msgtype is String && msgtype.isNotEmpty
      ? 'Unsupported message ($msgtype)'
      : 'Unsupported message';
}

/// Reads a positive integer out of `info` — `w`, `h` or `size`, which is where
/// a sender announces the shape and the length of an attachment.
///
/// Defensive about the value's type and sign because `info` is whatever the
/// sending client wrote: a string `"1600"`, a float, a zero from a client that
/// fills the key in whether or not it knows the answer. Anything that is not a
/// usable positive integer comes back null, which the bubble already handles as
/// "unknown" — a zero would otherwise become an aspect ratio nobody can divide
/// by, or a file that claims to be empty.
int? _positiveInfoInt(Map<String, Object?> content, String key) {
  final info = content['info'];
  if (info is! Map) return null;
  final value = info[key];
  if (value is! num) return null;
  final pixels = value.round();
  return pixels > 0 ? pixels : null;
}

/// `info.mimetype`, lower-cased, or the encrypted `file` block's when `info`
/// has none — the same fallback the SDK's `attachmentMimetype` makes.
String? _infoMimeType(Map<String, Object?> content) {
  final info = content['info'];
  final file = content['file'];
  final declared =
      (info is Map ? info['mimetype'] : null) ??
      (file is Map ? file['mimetype'] : null);
  if (declared is! String || declared.trim().isEmpty) return null;
  return declared.trim().toLowerCase();
}

/// Whether a video event is a GIF in a video container.
///
/// WhatsApp's GIFs are MP4s with a playback flag, and the mautrix bridges
/// (whatsapp, meta, signal, telegram) relay that flag as `fi.mau.gif` in
/// `info`, alongside `fi.mau.loop` and `fi.mau.autoplay`. Either the GIF flag or
/// the loop-and-autoplay pair is enough: both say "play this in place, on
/// repeat", which is the only thing the bubble needs to know.
///
/// `== true` rather than truthiness, for the same reason as the auto-reply
/// key: a sender that put a string there meant something this build does not
/// understand.
bool isGifVideo(Map<String, Object?> content) {
  if (content['msgtype'] != sdk.MessageTypes.Video) return false;
  final info = content['info'];
  if (info is! Map) return false;
  return info['fi.mau.gif'] == true ||
      (info['fi.mau.loop'] == true && info['fi.mau.autoplay'] == true);
}

/// Whether [content]'s attachment is marked as a spoiler (MSC4193), under
/// the unstable key or the stable one it is proposed to become.
bool isMediaSpoiler(Map<String, Object?> content) =>
    content['page.codeberg.everypizza.msc4193.spoiler'] == true ||
    content['m.spoiler'] == true;

int? _durationMs(Map<String, Object?> content) {
  final info = content['info'];
  if (info is Map && info['duration'] is num) {
    return (info['duration'] as num).round();
  }
  final audio = content['org.matrix.msc1767.audio'];
  if (audio is Map && audio['duration'] is num) {
    return (audio['duration'] as num).round();
  }
  return null;
}

/// The bodies of the call lines. The app puts them in the reader's language
/// where it draws them.
const String callStartedBody = '📞 Call started';
const String callEndedBody = '📞 Call ended';
const String callDeclinedBody = '📞 Call declined';

/// The call events worth a bubble, and what that bubble says.
const Map<String, String> _callEventBodies = {
  sdk.EventTypes.CallInvite: callStartedBody,
  sdk.EventTypes.CallHangup: callEndedBody,
  sdk.EventTypes.CallReject: callDeclinedBody,
};

/// The name on a vote or an answer to an invitation.
String _answererName(sdk.Event event, PeopleLookup people) =>
    people(event.senderId)?.name ??
    ghostDisplayName(event.senderFromMemoryOrFallback, ChatNetwork.matrix);

/// Parses the start event and folds in whatever responses the timeline holds.
///
/// The definition comes from the newest version of the event: Messenger
/// adds answers to a running poll, which mautrix bridges as an edit.
PollData? _pollFrom(
  sdk.Event event, {
  sdk.Timeline? timeline,
  String? ownUserId,
  PeopleLookup people = nobodyKnown,
}) {
  final display = timeline == null ? event : event.getDisplayEvent(timeline);
  final start =
      pollStartBlock(display.content) ?? pollStartBlock(event.content);
  if (start == null) return null;
  return foldPoll(
    start,
    creatorId: event.senderId,
    ownUserId: ownUserId,
    related: [
      if (timeline != null)
        for (final related in event.aggregatedEvents(
          timeline,
          sdk.RelationshipTypes.reference,
        ))
          if (isPollResponseType(related.type) || isPollEndType(related.type))
            PollRelatedEvent(
              type: related.type,
              senderId: related.senderId,
              senderName: _answererName(related, people),
              timestamp: related.originServerTs,
              content: related.content,
            ),
    ],
  );
}

/// The content key a Weft calendar invitation rides under.
const String kCalendarInviteKey = 'com.bostrot.weft.calendar';

/// Marks an `.ics` file sent next to an invitation's card: where the network
/// takes no caption, and again whenever the event is moved or called off. Its
/// value is the invitation's uid. Sennit does not draw such a message; the
/// invitation's block rides along, so a Sennit from before this key shows the
/// card rather than a loose file.
const String kCalendarFileKey = 'com.bostrot.weft.calendar.file';

/// Whether [content] is a file that only accompanies an invitation's card.
bool isCalendarFileCompanion(Map<String, Object?> content) =>
    content[kCalendarFileKey] != null;

/// Whether [content] is a calendar file, by its type or its name: bridges
/// keep one or the other.
bool isCalendarFile(Map<String, Object?> content) {
  if (content['msgtype'] != sdk.MessageTypes.File) return false;
  final info = content['info'];
  final type = info is Map ? info['mimetype'] : null;
  if (type is String && type.toLowerCase().startsWith('text/calendar')) {
    return true;
  }
  final name = content['filename'] ?? content['body'];
  return name is String && name.toLowerCase().endsWith('.ics');
}

/// The relation type its answers use.
const String kCalendarResponseType = 'com.bostrot.weft.calendar.response';

/// The content key that marks a message as machine-written.
///
/// Sent on an auto-reply's own `m.room.message` content alongside the ordinary
/// `body`, exactly the way [kCalendarInviteKey] rides an invitation: every
/// other client shows the text and ignores the key, and a client that
/// understands it can say more. Read back into [WeftMessage.isAutoReply].
///
/// It buys two things, and it is worth being precise about which. In the
/// transcript it draws the "sent automatically" chip, so a person scrolling
/// back can tell what they wrote from what their model wrote for them. In
/// `weft_autoreply` it is the echo guard: two Sennit users who have both
/// switched auto-reply on would otherwise answer each other until one of their
/// caps ran out.
///
/// **It does not survive a bridge.** A reply relayed to WhatsApp arrives there
/// as plain text with no custom keys and comes back the same way. That is not a
/// defect to be fixed with a cleverer marker — no network but Matrix has
/// anywhere to put one — and it is why the loop guard that actually holds is
/// the hard cap per conversation, which needs no cooperation from the far side.
const String kAutoReplyKey = 'com.bostrot.weft.auto_reply';

/// The key a reply to a story carries, so its quote can be drawn.
///
/// The story lives in the bridge's broadcast room, not in the conversation the
/// reply was sent to, so `m.in_reply_to` names an event that room has never
/// seen. Sennit writes who posted the story and what it said beside it.
const String kStoryReplyKey = 'com.bostrot.sennit.story_reply';

/// The quote of a story reply, read from what the reply itself carries.
///
/// Null for every other message, which leaves it to the usual lookup. The
/// preview is resolved, not a stub: the story is in another room and no
/// pagination here would ever reach it.
ReplyPreview? storyReplyPreview(
  Map<String, Object?> content, {
  required ChatNetwork network,
  PeopleLookup people = nobodyKnown,
}) {
  final story = content[kStoryReplyKey];
  final targetId = replyTargetEventId(content);
  if (story is! Map || targetId == null) return null;
  String? text(String key) =>
      story[key] is String ? story[key] as String : null;
  final roomId = text('room_id');
  if (roomId == null) return null;
  final senderId = text('sender_id');
  final person = senderId == null ? null : people(senderId);
  return ReplyPreview(
    eventId: targetId,
    roomId: roomId,
    senderId: senderId,
    senderName: person?.name ?? text('sender_name'),
    kind: MessageKind.values.asNameMap()[text('kind')] ?? MessageKind.text,
    network: network,
    body: text('body') ?? '',
  );
}

/// The human-readable line [sendCalendarInvite] writes into the body — and
/// the only part of an invitation that survives a trip through a bridge.
/// Matching it on the way back in is what makes an invite sent over Signal
/// or WhatsApp interactive for a Weft on the receiving end.
///
/// Two shapes, because it is a wire format and older Wefts still send the
/// first:
/// - v1, `📅 Dinner — 22.8.2026, 19:30`: the sender's local time, German
///   date order, no end and no zone;
/// - v2, `📅 Dinner — 2026-08-22 19:30–21:00 (UTC+02:00)`: ISO date order
///   that reads the same in every language, an optional end (with its own
///   date when it falls on another day) and the sender's UTC offset, so the
///   receiver lands on the same instant wherever it is. See
///   [bridgedCalendarInviteLine].
final RegExp bridgedCalendarInvitePattern = RegExp(
  r'^📅 (.+) — (?:'
  r'(\d{1,2})\.(\d{1,2})\.(\d{4}), (\d{1,2}):(\d{2})'
  r'|(\d{4})-(\d{2})-(\d{2}) (\d{1,2}):(\d{2})'
  r'(?:[–-](?:(\d{4})-(\d{2})-(\d{2}) )?(\d{1,2}):(\d{2}))?'
  r' \(UTC([+−-])(\d{2}):?(\d{2})\)'
  r')$',
);

/// [bridgedCalendarInvitePattern]'s v2 line for an invitation: what people
/// read and what a bridge carries.
String bridgedCalendarInviteLine(
  String title,
  DateTime start, {
  DateTime? end,
}) {
  final from = start.toLocal();
  final buffer = StringBuffer('📅 $title — ${_isoDate(from)} ${_hhmm(from)}');
  if (end != null) {
    final until = end.toLocal();
    final sameDay =
        until.year == from.year &&
        until.month == from.month &&
        until.day == from.day;
    buffer.write('–${sameDay ? '' : '${_isoDate(until)} '}${_hhmm(until)}');
  }
  buffer.write(' (${_utcOffset(from)})');
  return buffer.toString();
}

/// One point in time the way [bridgedCalendarInviteLine] writes it, for
/// lines that mention a time without being an invitation ("proposing …").
String bridgedCalendarTime(DateTime time) {
  final t = time.toLocal();
  return '${_isoDate(t)} ${_hhmm(t)} (${_utcOffset(t)})';
}

String _two(int n) => n.toString().padLeft(2, '0');
String _isoDate(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';
String _hhmm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String _utcOffset(DateTime t) {
  final offset = t.timeZoneOffset;
  final minutes = offset.inMinutes.abs();
  return 'UTC${offset.isNegative ? '-' : '+'}'
      '${_two(minutes ~/ 60)}:${_two(minutes % 60)}';
}

/// Digits from other scripts folded to ASCII. A bridge carries the line as
/// typed, and a keyboard or a relaying client may have localised the numbers.
String _foldDigits(String text) => String.fromCharCodes(
  text.runes.map((rune) {
    for (final zero in const [0x0660, 0x06F0, 0x0966, 0xFF10]) {
      if (rune >= zero && rune <= zero + 9) return 0x30 + rune - zero;
    }
    return rune;
  }),
);

/// What an invitation line says: title, start, end, and whether it was
/// called off.
typedef BridgedCalendarInvite = ({
  String title,
  DateTime start,
  DateTime? end,
  bool cancelled,
});

/// The emoji that opens a cancelled invitation's line, before the sender's
/// own word for it and a colon: `🚫 Abgesagt: 📅 Dinner — …`.
const String kBridgedCancelledMark = '🚫';

/// The answers a bridged reply line can carry, by the emoji that opens it:
/// `✅ Accepted: 📅 Dinner — …`. The word after the emoji is the replier's
/// own language and is never read; the emoji and the invitation line are.
const Map<String, CalendarReply> kBridgedReplyMarks = {
  '✅': CalendarReply.accepted,
  '❌': CalendarReply.declined,
  '🔄': CalendarReply.reschedule,
};

/// [text] split at the invitation line it quotes: the `<emoji> <word>: `
/// lead-in and the `📅 …` line, or null when it is not shaped like that.
({String mark, String lead, String line})? _quotedInvite(String text) {
  final at = text.indexOf('📅 ');
  if (at <= 0) return null;
  final lead = text.substring(0, at);
  if (!lead.endsWith(': ')) return null;
  final mark = lead.split(' ').first;
  return (mark: mark, lead: lead, line: text.substring(at));
}

/// The invitation [line] names, or null when it is not one. A line led by
/// [kBridgedCancelledMark] is the same invitation, called off. Visible for
/// testing; the app reads invitations through the mapping.
BridgedCalendarInvite? parseBridgedCalendarInvite(String line) {
  var text = line.trim();
  var cancelled = false;
  if (text.startsWith('* ')) text = text.substring(2); // an edit's fallback
  final quoted = _quotedInvite(text);
  if (quoted != null) {
    if (quoted.mark != kBridgedCancelledMark) return null;
    cancelled = true;
    text = quoted.line;
  }
  final match = bridgedCalendarInvitePattern.firstMatch(_foldDigits(text));
  if (match == null) return null;
  int at(int group) => int.parse(match[group]!);

  if (match[2] != null) {
    // v1: the sender's local time, which is all it ever said.
    return (
      title: match[1]!,
      start: DateTime(at(4), at(3), at(2), at(5), at(6)),
      end: null,
      cancelled: cancelled,
    );
  }

  final sign = match[17] == '+' ? 1 : -1;
  final offset = Duration(hours: at(18), minutes: at(19)) * sign;
  DateTime instant(int y, int mo, int d, int h, int mi) =>
      DateTime.utc(y, mo, d, h, mi).subtract(offset).toLocal();

  final start = instant(at(7), at(8), at(9), at(10), at(11));
  DateTime? end;
  if (match[15] != null) {
    end = match[12] != null
        ? instant(at(12), at(13), at(14), at(15), at(16))
        : instant(at(7), at(8), at(9), at(15), at(16));
    // "23:00–01:00" without a date crosses midnight.
    if (!end.isAfter(start)) end = end.add(const Duration(days: 1));
  }
  return (title: match[1]!, start: start, end: end, cancelled: cancelled);
}

/// A bridged answer to an invitation: what was answered, the time proposed
/// instead (for a [CalendarReply.reschedule] that names one), and the
/// invitation line it quotes.
typedef BridgedCalendarReply = ({
  CalendarReply reply,
  DateTime? proposedStart,
  BridgedCalendarInvite invite,
});

final _v2Time = RegExp(
  r'(\d{4})-(\d{2})-(\d{2}) (\d{1,2}):(\d{2}) \(UTC([+−-])(\d{2}):?(\d{2})\)',
);
final _v1Time = RegExp(r'(\d{1,2})\.(\d{1,2})\.(\d{4}), (\d{1,2}):(\d{2})');

/// The answer [text] gives, when it is a reply line Sennit writes for a
/// bridge (see [kBridgedReplyMarks]); null otherwise. Visible for testing.
BridgedCalendarReply? parseBridgedCalendarReply(String text) {
  final quoted = _quotedInvite(text.trim());
  if (quoted == null) return null;
  final reply = kBridgedReplyMarks[quoted.mark];
  if (reply == null) return null;
  final invite = parseBridgedCalendarInvite(quoted.line);
  if (invite == null || invite.cancelled) return null;

  DateTime? proposed;
  if (reply == CalendarReply.reschedule) {
    final lead = _foldDigits(quoted.lead);
    final v2 = _v2Time.firstMatch(lead);
    final v1 = _v1Time.firstMatch(lead);
    if (v2 != null) {
      int at(int group) => int.parse(v2[group]!);
      final offset =
          Duration(hours: at(7), minutes: at(8)) * (v2[6] == '+' ? 1 : -1);
      proposed = DateTime.utc(
        at(1),
        at(2),
        at(3),
        at(4),
        at(5),
      ).subtract(offset).toLocal();
    } else if (v1 != null) {
      int at(int group) => int.parse(v1[group]!);
      proposed = DateTime(at(3), at(2), at(1), at(4), at(5));
    }
  }
  return (reply: reply, proposedStart: proposed, invite: invite);
}

/// Answers to the bridged invitation [invite] that came back over the bridge
/// as text: the newest per person, from everyone but [senderId] (who sent the
/// invitation).
List<CalendarResponse> _bridgedRepliesTo(
  BridgedCalendarInvite invite, {
  required String senderId,
  required sdk.Timeline timeline,
  required PeopleLookup people,
}) {
  final latest = <String, (sdk.Event, BridgedCalendarReply)>{};
  for (final candidate in timeline.events) {
    if (candidate.senderId == senderId) continue;
    if (candidate.type != sdk.EventTypes.Message) continue;
    final text = candidate.text;
    if (!text.contains('📅')) continue;
    final reply = parseBridgedCalendarReply(text);
    if (reply == null ||
        reply.invite.title != invite.title ||
        !reply.invite.start.isAtSameMomentAs(invite.start)) {
      continue;
    }
    final previous = latest[candidate.senderId];
    if (previous == null ||
        candidate.originServerTs.isAfter(previous.$1.originServerTs)) {
      latest[candidate.senderId] = (candidate, reply);
    }
  }
  return [
    for (final MapEntry(key: sender, value: (event, reply)) in latest.entries)
      CalendarResponse(
        senderId: sender,
        senderName: _answererName(event, people),
        reply: reply.reply,
        proposedStart: reply.proposedStart,
      ),
  ];
}

/// What [event] says about an invitation, for following it into a device
/// calendar: an invitation as sent, or an edit that moves or cancels one —
/// native block or bridged line alike. Null for everything else.
///
/// Unlike the mapping for the timeline, an edit is read on its own here: the
/// edit *is* the news, and the original may be long out of memory.
CalendarInvite? calendarInviteUpdateFrom(sdk.Event event) {
  if (event.type != sdk.EventTypes.Message) return null;
  final content = event.content;
  // The card's own event, or its edit, says the same.
  if (isCalendarFileCompanion(content)) return null;
  final target = editTargetEventId(content);
  final source = target == null ? content : content['m.new_content'];
  if (source is! Map) return null;

  final block = source[kCalendarInviteKey];
  if (block is Map) {
    final uid = block['uid'];
    final title = block['title'];
    final start = DateTime.tryParse(block['start'] as String? ?? '');
    if (uid is! String || title is! String || start == null) return null;
    return CalendarInvite(
      uid: uid,
      title: title,
      start: start.toLocal(),
      end: DateTime.tryParse(block['end'] as String? ?? '')?.toLocal(),
      cancelled: block['cancelled'] == true,
    );
  }

  final body = source['body'];
  if (body is! String || !body.contains('📅')) return null;
  final parsed = parseBridgedCalendarInvite(body);
  if (parsed == null) return null;
  return CalendarInvite(
    uid: 'bridged-${target ?? event.eventId}',
    title: parsed.title,
    start: parsed.start,
    end: parsed.end,
    cancelled: parsed.cancelled,
  );
}

CalendarInvite? _bridgedCalendarInviteFrom(
  sdk.Event event, {
  sdk.Event? relationsOf,
  sdk.Timeline? timeline,
  required PeopleLookup people,
}) {
  // An event that still carries the custom key takes the native path.
  if (event.content[kCalendarInviteKey] is Map) return null;
  final parsed = parseBridgedCalendarInvite(event.text);
  if (parsed == null) return null;
  // Answers in two kinds: a Sennit on this side answering with a reference,
  // and people on the far side, whose answers come back as text lines.
  final responses = {
    for (final response in [
      if (timeline != null)
        ..._bridgedRepliesTo(
          parsed,
          senderId: event.senderId,
          timeline: timeline,
          people: people,
        ),
      ..._calendarResponsesFor(
        relationsOf ?? event,
        timeline: timeline,
        people: people,
      ),
    ])
      response.senderId: response,
  };
  return CalendarInvite(
    // The original uid was stripped with the rest of the block; the event id
    // is just as unique and stable within this room. The *original's* id:
    // [event] is the newest edit's content, and a uid that changed with every
    // reschedule would make each one a new invitation.
    uid: 'bridged-${(relationsOf ?? event).eventId}',
    title: parsed.title,
    start: parsed.start,
    end: parsed.end,
    cancelled: parsed.cancelled,
    responses: responses.values.toList(growable: false),
  );
}

CalendarInvite? _calendarInviteFrom(
  sdk.Event event, {
  sdk.Event? relationsOf,
  sdk.Timeline? timeline,
  required PeopleLookup people,
}) {
  final block = event.content[kCalendarInviteKey];
  if (block is! Map) return null;
  final uid = block['uid'];
  final title = block['title'];
  final start = DateTime.tryParse(block['start'] as String? ?? '');
  if (uid is! String || title is! String || start == null) return null;

  return CalendarInvite(
    uid: uid,
    title: title,
    start: start.toLocal(),
    end: DateTime.tryParse(block['end'] as String? ?? '')?.toLocal(),
    cancelled: block['cancelled'] == true,
    // Answers reference the *original* event id, edits notwithstanding.
    responses: _calendarResponsesFor(
      relationsOf ?? event,
      timeline: timeline,
      people: people,
    ),
  );
}

List<CalendarResponse> _calendarResponsesFor(
  sdk.Event event, {
  sdk.Timeline? timeline,
  required PeopleLookup people,
}) {
  final responses = <String, CalendarResponse>{};
  if (timeline != null) {
    // Latest answer per person wins, same rule as polls.
    final latest = <String, sdk.Event>{};
    for (final related in event.aggregatedEvents(
      timeline,
      sdk.RelationshipTypes.reference,
    )) {
      if (related.type != kCalendarResponseType) continue;
      final previous = latest[related.senderId];
      if (previous == null ||
          related.originServerTs.isAfter(previous.originServerTs)) {
        latest[related.senderId] = related;
      }
    }
    for (final entry in latest.entries) {
      final reply = switch (entry.value.content['response']) {
        'accept' => CalendarReply.accepted,
        'decline' => CalendarReply.declined,
        'reschedule' => CalendarReply.reschedule,
        _ => null,
      };
      if (reply == null) continue;
      responses[entry.key] = CalendarResponse(
        senderId: entry.key,
        senderName: _answererName(entry.value, people),
        reply: reply,
        // Written in UTC; the card shows it on the reader's own clock, as it
        // does the invitation's own start.
        proposedStart: DateTime.tryParse(
          entry.value.content['proposed_start'] as String? ?? '',
        )?.toLocal(),
      );
    }
  }
  return responses.values.toList(growable: false);
}
