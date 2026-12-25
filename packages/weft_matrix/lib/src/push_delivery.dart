import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'mapping.dart';

/// What a push gateway hands the app for one poke.
///
/// With [kEventIdOnlyFormat] this is nearly the whole payload: which room,
/// which event, and how many the server thinks are unread. Everything the user
/// eventually reads is fetched and decrypted afterwards, by
/// [MatrixNotificationPipeline].
@immutable
class MatrixPushPayload {
  const MatrixPushPayload({
    this.roomId,
    this.eventId,
    this.unreadCount,
    this.deviceIds = const [],
  });

  final String? roomId;
  final String? eventId;

  /// The homeserver's unread count *at push time*. Useful for a badge and
  /// nothing else — it is stale the moment the user reads on another device.
  final int? unreadCount;

  /// Pushkeys the poke was addressed to. Present so a device can notice a push
  /// meant for a token it has since rotated away from.
  final List<String> deviceIds;

  /// A poke with no event: the homeserver telling the app its unread count has
  /// dropped, typically to zero, because the user read the room somewhere else.
  ///
  /// It is a *dismissal*, not a notification, and the platform layer should
  /// clear the room's posted notifications rather than post anything. Sygnal
  /// sends these routinely; treating one as a malformed message payload is how
  /// a notification ends up outliving the message it was for.
  bool get isClearing => eventId == null;

  /// Parses whatever the platform handed over.
  ///
  /// Three shapes reach this, and all three are real:
  ///
  /// - the gateway's own `{"notification": {...}}` envelope, when the payload
  ///   is passed through verbatim;
  /// - a flattened FCM data map, where **every value is a string** because that
  ///   is all an FCM data message can carry — so `unread` arrives as `"3"`;
  /// - an APNs payload, where the Matrix keys sit beside `aps`.
  ///
  /// Returns null only when there is nothing Matrix-shaped in [data] at all.
  /// A payload with a room and no event is *not* null: see [isClearing].
  static MatrixPushPayload? fromJson(Map<Object?, Object?> data) {
    final envelope = data['notification'];
    final source = envelope is Map ? envelope : data;

    final roomId = _asString(source['room_id']);
    final eventId = _asString(source['event_id']);
    final counts = source['counts'];
    final unread = counts is Map
        ? _asInt(counts['unread'])
        : _asInt(source['unread']);

    if (roomId == null && eventId == null && unread == null) return null;

    final devices = source['devices'];
    return MatrixPushPayload(
      roomId: roomId,
      eventId: eventId,
      unreadCount: unread,
      deviceIds: devices is List
          ? [
              for (final device in devices)
                ?_asString(device is Map ? device['pushkey'] : device),
            ]
          : const [],
    );
  }

  @override
  String toString() =>
      'MatrixPushPayload(room: $roomId, event: $eventId, unread: $unreadCount)';
}

/// A notification that should be posted, and how loudly.
@immutable
class MatrixNotification {
  const MatrixNotification({
    required this.content,
    required this.decision,
    required this.message,
    this.chat,
    this.policy,
    this.words = WeftNotifyStrings.english,
  });

  /// The chat it was decided for, already merged. A reaction notification is
  /// redrawn from the ledger later — another person reacting, one taking it
  /// back — and needs the chat, the policy and the words it was decided under
  /// to do that without asking the pipeline again. Null from callers that post
  /// a finished [content] only.
  final Chat? chat;

  final NotificationPolicy? policy;

  final WeftNotifyStrings words;

  final NotificationContent content;

  /// The message it was decided about.
  ///
  /// Carried alongside [content] rather than being recoverable from it: a
  /// `NotificationContent` is already rendered for the shade — the body is
  /// degraded when previews are off, the sender has the network appended — and
  /// a consumer that needs the message as the app understands it, rather than
  /// as a row reads, cannot get back to it. The AI reply suggestions are that
  /// consumer: they keep a conversation buffer of [WeftMessage]s, and the push
  /// path is the one place where nothing else hands them the message.
  final WeftMessage message;

  /// The verdict it came from. Carried whole rather than flattened to a bool so
  /// the platform layer can read [DeliveredDecision.mentioned] for priority as
  /// well as [isSilent] for the channel.
  final DeliveredDecision decision;

  /// Post without sound or vibration. Reached only through quiet hours with
  /// `deliverSilently`.
  bool get isSilent => decision is SilentDecision;

  @override
  String toString() =>
      'MatrixNotification(${content.groupKey}, '
      'silent: $isSilent, mention: ${content.isMention})';
}

/// The slice of a live session the notification path needs.
///
/// Deliberately expressed in [WeftMessage]s rather than `sdk.Event`s: the whole
/// point of the seam is that everything SDK-shaped — fetching an event by id,
/// decrypting it, working out which network a room belongs to — happens on the
/// far side of it, so the pipeline above can be tested by handing it messages.
abstract class MatrixNotificationSession {
  /// Reads through to a live client.
  ///
  /// [isOwnSender] says whether a sender id is the user under another name —
  /// a bridge handle merged into their own contact — so a reaction they made
  /// on their phone does not notify them, and a reaction to a message they
  /// sent from there does. [people] names the merged contacts among the
  /// senders.
  factory MatrixNotificationSession.forClient(
    sdk.Client client, {
    bool Function(String senderId)? isOwnSender,
    PeopleLookup people,
  }) = _ClientNotificationSession;

  /// Every id that counts as "the user". A set because the user is their
  /// Matrix id on their homeserver and may be reachable under others.
  Set<String> get ownUserIds;

  /// The textual forms a mention can take: the user's Matrix display name plus
  /// whatever each bridge calls them, since a bridged mention arrives as the
  /// literal characters of a name and nothing else.
  Set<String> get ownDisplayNames;

  /// Messages as they arrive on sync, already decrypted and mapped.
  ///
  /// This is the foreground half of the contract: the app that is open must
  /// reach the same verdict as the app that was asleep.
  Stream<WeftMessage> get incomingMessages;

  /// Fetches and decrypts one event, for a push that carried only its id.
  ///
  /// Null when the room is not known to this session, the event has been
  /// redacted away, or it could not be decrypted — all of which are ordinary
  /// and none of which is worth posting a notification about.
  Future<WeftMessage?> messageFor({
    required String roomId,
    required String eventId,
  });

  /// When the user last read [roomId], from their own read receipt.
  ///
  /// The receipt is account-wide, so this is how "already read on my laptop"
  /// becomes observable on the phone. Null when no receipt has been seen, which
  /// means "no idea", not "never read".
  DateTime? lastReadAt(String roomId);
}

/// The chat a room belongs to, as the app has already resolved it.
///
/// Injected rather than derived, and that is the single most important choice
/// in this file: the merge fold lives in `MatrixChatRepository._applyMerges`
/// and produces `merged:<contactId>` for a contact with two legs. Re-deriving a
/// conversation from a room id here would be a second answer to a question the
/// app has already answered, and the two would drift into a merged contact with
/// two notification threads.
typedef ChatForRoom = Chat? Function(String roomId);

/// The user's current notification policy, read per message.
///
/// A function rather than a value because the policy changes while the app
/// runs — a mute applied from the notification shade must affect the next
/// message, not the next launch.
typedef NotificationPolicyLookup = NotificationPolicy Function();

/// Whether a chat is on screen, in an app the user is looking at.
///
/// Asked with the *chat* id, after the merge fold, for the reason [ChatForRoom]
/// exists: a merged contact is open as one conversation, whichever leg the
/// message arrived on. Asked per message rather than held, because what is on
/// screen changes far more often than anything else the pipeline reads.
typedef ChatOpenLookup = bool Function(String chatId);

/// The user's label schedules, read per message for the same reason as
/// [NotificationPolicyLookup]: hours changed in settings apply to the next
/// message.
typedef LabelSchedulesLookup = LabelSchedules Function();

/// How long a message that arrived on sync waits for that sync to finish
/// before it is released anyway.
///
/// Long, because the sync that needs the wait most is the catch-up after hours
/// offline, which is also the slowest one to apply. It is a ceiling on a sync
/// that failed part-way, not a delay anyone sees: a healthy sync releases its
/// messages the moment it has been applied.
const kSyncSettleLimit = Duration(seconds: 10);

/// Holds each event of [source] until [settled] next fires.
///
/// A sync response is applied a room at a time, and within a room the timeline
/// comes before the receipts. So at the moment a message is announced, the
/// read receipt that came down *in the same response* has not been applied yet
/// — and that is exactly the pair a phone gets when it comes back online after
/// the conversation was had, and read, on a laptop. Deciding there and then
/// notifies about every one of those messages. Deciding once the response has
/// been applied in full is what lets the read marker speak first.
///
/// Order is kept. [limit] releases whatever is held if [settled] never fires —
/// a sync that threw half-way through must delay a notification, not lose it.
Stream<T> releaseWhenSettled<T>(
  Stream<T> source,
  Stream<void> settled, {
  Duration limit = kSyncSettleLimit,
}) {
  late final StreamController<T> controller;
  final held = <T>[];
  StreamSubscription<T>? sourceSub;
  StreamSubscription<void>? settledSub;
  Timer? timer;

  void release() {
    timer?.cancel();
    timer = null;
    if (held.isEmpty) return;
    final ready = List<T>.of(held);
    held.clear();
    ready.forEach(controller.add);
  }

  controller = StreamController<T>(
    onListen: () {
      settledSub = settled.listen((_) => release());
      sourceSub = source.listen(
        (event) {
          held.add(event);
          timer ??= Timer(limit, release);
        },
        onError: controller.addError,
        onDone: () {
          release();
          unawaited(settledSub?.cancel());
          unawaited(controller.close());
        },
      );
    },
    onCancel: () async {
      timer?.cancel();
      held.clear();
      await sourceSub?.cancel();
      await settledSub?.cancel();
    },
  );
  return controller.stream;
}

/// Turns Matrix events into notification decisions, whichever way they arrive.
///
/// Two entry points, one body: [handlePush] for an `event_id_only` poke that
/// woke the app, and the [MatrixNotificationSession.incomingMessages]
/// subscription for the app that is already running. They share the policy, the
/// clock, the read-marker lookup and — critically — the [NotificationDedupe],
/// because a message arriving by both routes is the normal case and must buzz
/// once.
///
/// What it does *not* do is post anything. Decisions and rendered content come
/// out of [notifications]; `flutter_local_notifications`, FCM and the platform
/// channels live above this in `apps/weft`, and nothing here imports them.
class MatrixNotificationPipeline {
  MatrixNotificationPipeline({
    required MatrixNotificationSession session,
    required ChatForRoom chatForRoom,
    required NotificationPolicyLookup policy,
    ChatOpenLookup? isChatOpen,
    LabelSchedulesLookup? labels,
    bool Function()? keepArchived,
    NotificationDedupe? dedupe,
    DateTime Function()? now,
    WeftNotifyStrings Function()? words,
  }) : _session = session,
       _chatForRoom = chatForRoom,
       _policy = policy,
       _isChatOpen = isChatOpen,
       _labels = labels,
       _keepArchived = keepArchived,
       _dedupe = dedupe ?? NotificationDedupe(),
       _now = now ?? DateTime.now,
       _words = words ?? _englishWords;

  final MatrixNotificationSession _session;
  final ChatForRoom _chatForRoom;
  final NotificationPolicyLookup _policy;

  /// Null wherever there is no screen to ask about — the background isolate,
  /// and every test that is not about this.
  final ChatOpenLookup? _isChatOpen;

  /// Null when the caller has no labels to offer — every test that is not
  /// about them.
  final LabelSchedulesLookup? _labels;

  /// Whether archived chats stay archived and quiet, read per message like the
  /// policy. Null is the default: they come back, and notify.
  final bool Function()? _keepArchived;
  final NotificationDedupe _dedupe;

  /// Chats that have already had their one notification as a pending request.
  ///
  /// A stranger gets announced once. Anyone who can find the user's handle
  /// could otherwise put forty rows in their shade by sending forty messages —
  /// the conversation would be held out of the inbox and still ringing the
  /// phone, which is the worst of both.
  ///
  /// Not bounded, unlike [_dedupe], and it does not need to be: it only ever
  /// grows by one per *conversation that is a request*, which is a number
  /// measured in tens over the life of an account, and answering one takes it
  /// out of the set the next time it is asked about.
  final Set<String> _announcedRequests = <String>{};
  final DateTime Function() _now;

  /// Read per notification rather than held, so a locale change between two
  /// messages reaches the second one. English when the caller supplied none —
  /// see `docs/architecture/l10n-pipeline.md`, "Packages and their words".
  final WeftNotifyStrings Function() _words;

  final _controller = StreamController<MatrixNotification>.broadcast();
  StreamSubscription<WeftMessage>? _sub;

  /// Notifications to post, in the order they were decided.
  Stream<MatrixNotification> get notifications => _controller.stream;

  /// The shared ledger of event ids already decided on. Exposed so a dismissed
  /// notification can be forgotten and allowed to notify again.
  NotificationDedupe get dedupe => _dedupe;

  /// Starts the foreground path. Idempotent.
  void start() {
    _sub ??= _session.incomingMessages.listen(
      (message) => unawaited(_handle(message)),
    );
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    await _controller.close();
  }

  /// Decides what to do about a push poke.
  ///
  /// Returns null when there is no verdict to reach — a clearing push, a room
  /// this session has never synced, an event that would not decrypt, or a room
  /// the inbox has not folded into a chat yet. Null is not a suppression: it
  /// means the question could not be asked, and the caller should neither post
  /// nor record a reason.
  Future<NotificationDecision?> handlePush(Map<Object?, Object?> data) async {
    final payload = MatrixPushPayload.fromJson(data);
    final roomId = payload?.roomId;
    final eventId = payload?.eventId;
    if (payload == null || roomId == null || eventId == null) return null;

    // Cheapest possible early out, and the one that matters most on battery:
    // the sync path has very often already decided this exact event by the time
    // the push lands, and fetching it again would cost a round trip and a
    // decrypt to reach the same answer.
    if (_dedupe.contains(eventId)) {
      return const NotificationDecision.suppress(
        NotificationSuppression.duplicate,
      );
    }

    final message = await _session.messageFor(roomId: roomId, eventId: eventId);
    if (message == null) return null;

    return _handle(message);
  }

  /// Decides what to do about a message that arrived on sync.
  ///
  /// Public because the foreground subscription is not the only caller: a
  /// re-evaluation after the user changes their policy goes through here too.
  Future<NotificationDecision?> handleMessage(WeftMessage message) =>
      _handle(message);

  /// Decides on a message that did not come from the homeserver.
  ///
  /// This is what the settings screen's "send test notification" runs: a
  /// synthetic message, and the [chat] the caller wants it attributed to, put
  /// through the *same* evaluate-render-emit steps a real message takes. That
  /// is the whole point of it living here rather than in the button — a test
  /// that posts through a path of its own proves only that the path of its own
  /// works. When the policy suppresses it, the returned reason is the answer
  /// the user pressed the button for: "quiet hours", not silence.
  ///
  /// The dedupe ledger is deliberately skipped. Pressing the button twice must
  /// notify twice, and a synthetic event id has no second delivery to collapse
  /// — recording it would only spend a slot in a bounded ledger that exists to
  /// cover the window between a push and a sync.
  Future<NotificationDecision> handleSynthetic({
    required WeftMessage message,
    required Chat chat,
  }) => _decide(message, chat, dedupe: false);

  Future<NotificationDecision?> _handle(WeftMessage message) async {
    final chat = _chatForRoom(message.roomId);
    // No chat means the inbox has not seen this room yet — during first sync,
    // or for a room that has just been joined. Grouping without it would have
    // to invent a key, and an invented key is the failure this whole path is
    // designed around.
    if (chat == null) return null;

    return _decide(message, chat);
  }

  /// Evaluate, render, emit — the three steps every notification takes, with
  /// the chat already resolved and nothing left to look up.
  Future<NotificationDecision> _decide(
    WeftMessage message,
    Chat chat, {
    bool dedupe = true,
  }) async {
    final policy = _policy();
    final decision = evaluateNotification(
      message: message,
      chat: chat,
      policy: policy,
      now: _now(),
      lastReadAt: _session.lastReadAt(message.roomId),
      ownUserIds: _session.ownUserIds,
      ownDisplayNames: _session.ownDisplayNames,
      dedupe: dedupe ? _dedupe : null,
      // Only ever consulted for a pending request, where it is the difference
      // between one silent notification and none. Recorded per chat rather
      // than derived from the timeline: a background isolate handling a push
      // has no timeline to count, and "have we already announced this
      // stranger?" is a question about what *this* app has done.
      isFirstFromSender:
          !chat.isPendingRequest || _announcedRequests.add(chat.id),
      // Never for a synthetic message: the test button must not be answered
      // with "you are looking at it" by whatever happens to be on screen.
      chatOpen: dedupe && (_isChatOpen?.call(chat.id) ?? false),
      labels: _labels?.call(),
      keepArchived: _keepArchived?.call() ?? false,
    );

    if (decision case final DeliveredDecision delivered) {
      final words = _words();
      final content = NotificationContent.forMessage(
        message: message,
        chat: chat,
        policy: policy,
        decision: delivered,
        words: words,
      );
      if (!_controller.isClosed) {
        _controller.add(
          MatrixNotification(
            content: content,
            decision: delivered,
            message: message,
            chat: chat,
            policy: policy,
            words: words,
          ),
        );
      }
    }
    return decision;
  }
}

/// [MatrixNotificationSession] over a live SDK client.
class _ClientNotificationSession implements MatrixNotificationSession {
  _ClientNotificationSession(
    this._client, {
    this.isOwnSender,
    this.people = nobodyKnown,
  });

  final sdk.Client _client;
  final bool Function(String senderId)? isOwnSender;
  final PeopleLookup people;

  @override
  Set<String> get ownUserIds {
    final id = _client.userID;
    return id == null ? const {} : {id};
  }

  @override
  Set<String> get ownDisplayNames {
    final id = _client.userID;
    if (id == null) return const {};

    // Per room, not once: a bridge sets its own display name for the user in
    // the rooms it manages, so the name a WhatsApp contact would type is only
    // visible on that room's member event. Collecting them all is what lets a
    // mention by any of those names be recognised.
    final names = <String>{};
    for (final room in _client.rooms) {
      final name = room.unsafeGetUserFromMemoryOrFallback(id).displayName;
      if (name != null && name.trim().isNotEmpty) names.add(name.trim());
    }
    return names;
  }

  @override
  Stream<WeftMessage> get incomingMessages =>
      // Held until the sync that carried them has been applied in full, so a
      // receipt in the same response is in [lastReadAt] before anything is
      // decided. See [releaseWhenSettled].
      releaseWhenSettled(_timelineMessages, _client.onSync.stream);

  Stream<WeftMessage> get _timelineMessages async* {
    await for (final event in _client.onTimelineEvent.stream) {
      // Sync decrypts before this stream fires; an event still typed
      // `m.room.encrypted` here is one whose keys have not arrived. It is
      // queued for a later decrypt by the SDK, and notifying about a message
      // nobody can read yet would be worse than staying quiet.
      if (event.type == sdk.EventTypes.Encrypted) continue;

      final room = event.room;
      final message = event.type == sdk.EventTypes.Reaction
          ? await _reactionNotice(event, room)
          : mapEvent(
              event,
              network: networkForRoom(room),
              ownUserId: _client.userID,
              people: people,
            );
      if (message != null) yield message;
    }
  }

  /// A reaction to the user's own message, with the message fetched — from
  /// the local store when the room has it, the server when not.
  Future<WeftMessage?> _reactionNotice(sdk.Event event, sdk.Room room) async {
    final targetId = mapReaction(event)?.targetEventId;
    if (targetId == null || event.senderId == _client.userID) return null;
    if (isOwnSender?.call(event.senderId) ?? false) return null;
    try {
      final target = await room.getEventById(targetId);
      return mapReactionNotice(
        event,
        target: target,
        network: networkForRoom(room),
        ownUserId: _client.userID,
        people: people,
        isOwnSender: isOwnSender,
      );
    } on Exception {
      return null;
    }
  }

  @override
  Future<WeftMessage?> messageFor({
    required String roomId,
    required String eventId,
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;

    try {
      // Decrypts on the way out for an encrypted room, which is the half of
      // `event_id_only` push that has to work: the payload carried no text, so
      // this call *is* the message.
      final event = await room.getEventById(eventId);
      if (event == null || event.type == sdk.EventTypes.Encrypted) return null;
      if (event.type == sdk.EventTypes.Reaction) {
        return await _reactionNotice(event, room);
      }

      return mapEvent(
        event,
        network: networkForRoom(room),
        ownUserId: _client.userID,
        people: people,
      );
    } on Exception {
      // An unreachable server or a failed decrypt. The event will come down
      // sync later and be decided then.
      return null;
    }
  }

  @override
  DateTime? lastReadAt(String roomId) {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;
    // `latestOwnReceipt` is the newest of the user's public and private read
    // receipts, so a message read on their laptop stops the phone notifying
    // about it as soon as that receipt syncs.
    //
    // Both timelines, because which one a receipt lands in is the *sending*
    // client's choice: Element and everything else thread-aware files a read
    // of the ordinary timeline under `thread_id: main`, and the SDK keeps
    // those apart from the unthreaded ones. Reading `global` alone made every
    // read on such a client invisible here.
    return latestReadAt(
      room.receiptState.global.latestOwnReceipt?.timestamp,
      room.receiptState.mainThread?.latestOwnReceipt?.timestamp,
    );
  }
}

/// The later of two read markers, either of which may be missing.
@visibleForTesting
DateTime? latestReadAt(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a.isAfter(b) ? a : b;
}

/// One event taken away — deleted by its sender, by a moderator, or by a
/// bridge relaying a delete from the network it bridges.
@immutable
class MatrixRedaction {
  const MatrixRedaction({required this.eventId, this.roomId, this.sentAt});

  /// The event that was redacted, not the redaction itself.
  final String eventId;

  final String? roomId;

  /// When the redacted event was sent: what matches it to a line of a
  /// conversation notification another process posted, whose lines carry a
  /// time and no event id. Null when the event could not be found.
  final DateTime? sentAt;

  @override
  bool operator ==(Object other) =>
      other is MatrixRedaction &&
      other.eventId == eventId &&
      other.roomId == roomId &&
      other.sentAt == sentAt;

  @override
  int get hashCode => Object.hash(eventId, roomId, sentAt);

  @override
  String toString() => 'MatrixRedaction($eventId in $roomId)';
}

/// The events redacted as the redactions arrive on sync.
///
/// What a withdrawn reaction and a deleted message both look like: an
/// `m.room.redaction` naming the event. The notification layer takes the
/// reaction or the message out of what the shade shows. Bridged networks'
/// deletes arrive the same way, as the bridge's own redaction.
Stream<MatrixRedaction> matrixRedactions(sdk.Client client) => client
    .onTimelineEvent
    .stream
    .where((event) => event.type == sdk.EventTypes.Redaction)
    .asyncMap((event) async {
      final redacts = event.redacts ?? event.content['redacts'];
      if (redacts is! String || redacts.isEmpty) return null;
      DateTime? sentAt;
      try {
        // The local copy first, the homeserver after: a redacted event keeps
        // its timestamp either way.
        sentAt = (await event.room.getEventById(redacts))?.originServerTs;
      } on Object catch (error) {
        debugPrint('weft: could not look up a redacted event: $error');
      }
      return MatrixRedaction(
        eventId: redacts,
        roomId: event.room.id,
        sentAt: sentAt,
      );
    })
    .where((redaction) => redaction != null)
    .cast<MatrixRedaction>();

/// Whether [eventId] in [roomId] has been redacted, asked of the homeserver.
///
/// For notifications posted while the app was not running — by the iOS
/// service extension, which never syncs — whose message may have been
/// deleted before the app came back. The homeserver rather than the local
/// store, because the store has not seen the redaction yet if the app has not
/// synced since. False when it cannot tell: a notification is not taken down
/// on a guess.
Future<bool> matrixEventRedacted(
  sdk.Client client,
  String roomId,
  String eventId,
) async {
  try {
    final event = await client.getOneRoomEvent(roomId, eventId);
    return event.unsigned?['redacted_because'] != null;
  } on Object {
    // Including a 404: an event the server will not return may be one the
    // user can no longer see, which is not the same as deleted.
    return false;
  }
}

String? _asString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// FCM data messages carry only strings, so `"3"` and `3` are the same number
/// arriving by two transports.
int? _asInt(Object? value) => switch (value) {
  final int v => v,
  final num v => v.round(),
  final String v => int.tryParse(v.trim()),
  _ => null,
};

WeftNotifyStrings _englishWords() => WeftNotifyStrings.english;
