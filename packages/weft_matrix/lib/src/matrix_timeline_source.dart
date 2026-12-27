import 'dart:async';
import 'dart:io' show IOException;

import 'package:collection/collection.dart';
import 'package:http/http.dart' show ClientException;
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_richtext/weft_richtext.dart';

import 'device_unlock.dart';
import 'history.dart';
import 'mapping.dart';

/// Adapts a Matrix [sdk.Timeline] to the [TimelineSource] contract that
/// [MergedTimeline] consumes.
///
/// This is the seam that lets the merge logic stay pure Dart: everything
/// SDK-shaped stops here, and the watermark algorithm on the other side never
/// learns what a Matrix event is.
class MatrixTimelineSource extends TimelineSource {
  MatrixTimelineSource({
    required sdk.Timeline timeline,
    required this.network,
    required String? ownUserId,
    Duration clockOffset = Duration.zero,
    MergedIdentityResolver resolveSender = senderIsIdentity,
    PeopleLookup people = nobodyKnown,
    int Function()? peopleRevision,
    Set<String> purgedEventIds = const {},
  }) : _timeline = timeline,
       _ownUserId = ownUserId,
       _clockOffset = clockOffset,
       _resolveSender = resolveSender,
       _people = people,
       _peopleRevision = peopleRevision,
       _purgedEventIds = purgedEventIds {
    openTimelinesOf(timeline.room.client).add(timeline);
    if (timeline.room.client.database case final WeftMatrixStore store) {
      _cuts = store.cuts
          .where((cut) => cut.roomId == roomId)
          .listen(_startOver);
    }
    _requestMissingKeys();
  }

  StreamSubscription<HistoryCut>? _cuts;

  /// A gap: what lies below it is out of reach until the rest is loaded, and
  /// how far back the room is read is counted anew.
  void _startOver(HistoryCut cut) {
    _timeline.events.removeWhere(
      (e) => e.status.isSynced && !cut.keep.contains(e.eventId),
    );
    _reached = null;
    _reachedCount = -1;
    _reachedAt = null;
    // After a sync's gap its messages follow, and redraw the chat.
    if (cut.keep.isNotEmpty) _timeline.onUpdate?.call();
  }

  final sdk.Timeline _timeline;
  final String? _ownUserId;
  final Duration _clockOffset;

  /// Which annotation senders are the same person. Injected because the answer
  /// lives in the identity graph, which this package deliberately does not own.
  final MergedIdentityResolver _resolveSender;

  /// What the merged contacts in the room are called, and a number that moves
  /// whenever an answer of it may have.
  final PeopleLookup _people;
  final int Function()? _peopleRevision;

  /// Events this device has deleted and must never show again — a retention
  /// sweep's tombstones, read once when the timeline is opened.
  ///
  /// Deleting an event from the SDK's own database is not enough on its own:
  /// the homeserver still has it, and the next backfill of this room hands it
  /// straight back. Filtering here is what makes the deletion hold, and it is
  /// deliberately the *mapper* that filters rather than the renderer — an event
  /// that never becomes a [WeftMessage] cannot be re-indexed, notified on, or
  /// quoted in a reply preview either.
  ///
  /// A snapshot rather than a live query because this is read once per event
  /// per rebuild, hundreds of times a frame while scrolling. A sweep that
  /// purges something invalidates the open timelines, which rebuilds this
  /// source with a fresh set.
  final Set<String> _purgedEventIds;

  @override
  final ChatNetwork network;

  @override
  String get roomId => _timeline.room.id;

  @override
  Duration get clockOffset => _clockOffset;

  /// Mapping every event on each access would be O(n) per rebuild, and the
  /// timeline is read on every frame while scrolling. The cache is keyed on the
  /// timeline's own length and on a cheap hash of each event's id, status and
  /// type. A reaction, an edit and the redaction of either are all timeline
  /// events of their own, so the length moves for those; the hash is for what
  /// the SDK changes in place. A send replaces its local echo where it stands:
  /// the transaction id becomes the event id, then `sent` becomes `synced` with
  /// the id unchanged, and a late key turns an undecryptable event into a
  /// message. Keyed on the newest event alone, each of those waited for the
  /// next event in the room: a send behind a reply that landed first kept its
  /// clock, and a settled send stayed at `sent`.
  List<WeftMessage>? _cache;
  int _cacheLength = -1;
  int _cacheSignature = 0;

  /// Also keyed on how many member events the room holds: members are
  /// lazy-loaded, and a sender named by their id until their member event
  /// arrives would otherwise stay that way until the next message.
  static int _signatureOf(List<sdk.Event> events, sdk.Room room) {
    var hash = room.states[sdk.EventTypes.RoomMember]?.length ?? 0;
    for (final event in events) {
      hash = Object.hash(hash, event.eventId, event.status, event.type);
    }
    return hash;
  }

  @override
  List<WeftMessage> get loaded {
    final events = _timeline.events;
    final signature = Object.hash(
      _signatureOf(events, _timeline.room),
      _peopleRevision?.call(),
    );

    if (_cache != null &&
        _cacheLength == events.length &&
        _cacheSignature == signature) {
      return _cache!;
    }

    final mapped = <WeftMessage>[];
    final calendarFiles = <String>{};
    final seen = <String>{};
    for (final event in events) {
      // Two pages from the store can overlap: see [WeftMatrixStore].
      if (!seen.add(event.eventId)) continue;
      if (_purgedEventIds.contains(event.eventId)) continue;
      final message =
          mapEvent(
            event,
            network: network,
            ownUserId: _ownUserId,
            timeline: _timeline,
            resolveSender: _resolveSender,
            people: _people,
          ) ??
          // Who joined, left, was added or removed: a quiet line in the
          // conversation. Here and nowhere else — see [mapMembershipChange].
          mapMembershipChange(
            event,
            network: network,
            ownUserId: _ownUserId,
            people: _people,
          );
      if (message == null) continue;
      mapped.add(message);
      if (isCalendarFile(event.content)) calendarFiles.add(event.eventId);
    }

    if (calendarFiles.isNotEmpty) _dropRepeatedInvites(mapped, calendarFiles);
    _cache = List.unmodifiable(_withReplyPreviews(mapped));
    _cacheLength = events.length;
    _cacheSignature = signature;
    return _cache!;
  }

  /// Takes out the calendar files that only repeat an invitation's card.
  ///
  /// A Sennit across a bridge sends the event's `.ics` for people without
  /// Sennit: after the text where the network has no captions, and again when
  /// the event moves. Here the card says it all, so a file of the same sender
  /// goes when it has the card's name, or a caption that is the card word for
  /// word. When an edit did not cross the bridge the captions differ, and the
  /// new card stays.
  static void _dropRepeatedInvites(
    List<WeftMessage> mapped,
    Set<String> calendarFiles,
  ) {
    bool repeats(WeftMessage file, WeftMessage card) {
      final invite = card.calendarInvite;
      if (invite == null ||
          card.eventId == file.eventId ||
          card.senderId != file.senderId ||
          card.timestamp.isAfter(file.timestamp)) {
        return false;
      }
      final own = file.calendarInvite;
      if (own == null) {
        return (file.attachmentName ?? file.body) ==
            calendarFileName(invite.title);
      }
      return own.title == invite.title &&
          own.start == invite.start &&
          own.end == invite.end &&
          own.cancelled == invite.cancelled;
    }

    final repeated = {
      for (final file in mapped)
        if (calendarFiles.contains(file.eventId) &&
            mapped.any((card) => repeats(file, card)))
          file.eventId,
    };
    mapped.removeWhere((message) => repeated.contains(message.eventId));
  }

  /// Fills in the reply previews this room can answer for itself.
  ///
  /// Deliberately partial: a reply whose target is not in this room is left
  /// with a null preview rather than a stub, because in a merged conversation
  /// the target may well be loaded on another leg, and a stub here would render
  /// "message not loaded" over a message that is two bubbles up. Resolving
  /// across legs is the merged layer's job — see `resolveReplyTarget`, which
  /// takes the whole candidate set — and this is the part that does not need
  /// it: the overwhelming majority of replies answer their own room.
  List<WeftMessage> _withReplyPreviews(List<WeftMessage> mapped) {
    // One pass to index, rather than a scan of the whole list per reply: a
    // thread of a thousand messages where most are replies is otherwise
    // quadratic on every timeline change.
    final byId = <String, WeftMessage>{
      for (final message in mapped) message.eventId: message,
    };

    for (var i = 0; i < mapped.length; i++) {
      final targetId = mapped[i].replyToEventId;
      if (targetId == null || !byId.containsKey(targetId)) continue;
      mapped[i] = mapped[i].copyWith(
        replyPreview: resolveReplyTarget(
          replyToEventId: targetId,
          loaded: [byId[targetId]!],
        ),
      );
    }
    return mapped;
  }

  /// The token behind which the server had nothing, once it said so.
  ///
  /// The SDK goes by the token alone, and by nothing at all in a room without
  /// events: a server that answers a page with no messages and the same token
  /// would be asked for ever, and an empty room held its whole merged chat
  /// back for good.
  String? _endToken;
  bool _ended = false;

  @override
  bool get hasMore =>
      _timeline.canRequestHistory &&
      !(_ended && _timeline.room.prev_batch == _endToken);

  /// How far back this room is read, by anything that happened in it and not
  /// only by what is shown: a page of reactions moves it on as well.
  ///
  /// The lowest a page ended on. A bridge writes the room's first events on
  /// the day it is connected and older messages after them, so the last event
  /// of a page can be newer than the page before it.
  @override
  DateTime? get oldestLoadedTimestamp {
    final events = _timeline.events;
    final last = events.lastOrNull?.eventId;
    if (events.length != _reachedCount || last != _reachedAt) {
      _reachedCount = events.length;
      _reachedAt = last;
      for (final at in [
        events.lastOrNull?.originServerTs,
        loaded.lastOrNull?.timestamp,
      ]) {
        final reached = _reached;
        if (at != null && (reached == null || at.isBefore(reached))) {
          _reached = at;
        }
      }
    }
    return _reached?.add(_clockOffset);
  }

  DateTime? _reached;
  int _reachedCount = 0;
  String? _reachedAt;

  Future<int>? _loading;

  @override
  Future<int> loadMore({int count = 30}) {
    final client = _timeline.room.client;
    if (client is HistoryPaging) {
      unawaited(client.checkStored(_timeline.room, gone: _purgedEventIds));
    }
    // One page at a time: the SDK answers a second request at once with
    // nothing, which reads as a room with nothing older.
    return _loading ??= _loadPage(count).whenComplete(() => _loading = null);
  }

  /// Pages in a row without any event.
  int _barren = 0;
  static const int _barrenLimit = 50;

  /// Whether [_findPlace] has been tried.
  bool _placed = false;

  Future<int> _loadPage(int count) async {
    final room = _timeline.room;
    final before = _timeline.events.length;
    final token = room.prev_batch;
    final page = HistoryPage();
    try {
      await page.run(() => _timeline.requestHistory(historyCount: count));
    } on HistoryMoved {
      // Reading goes on from the new place.
      return 0;
    } on sdk.MatrixException catch (error) {
      switch (error.error) {
        case sdk.MatrixError.M_FORBIDDEN ||
            sdk.MatrixError.M_GUEST_ACCESS_FORBIDDEN ||
            sdk.MatrixError.M_NOT_FOUND:
          throw HistoryRefused(error.errcode);
        // About the account, and signing in is what helps.
        case sdk.MatrixError.M_UNKNOWN_TOKEN:
          rethrow;
        case sdk.MatrixError.M_LIMIT_EXCEEDED:
          throw HistoryFailed(error.errcode, everyRoom: true);
        default:
          throw HistoryFailed(error.errcode);
      }
    } on ClientException {
      rethrow;
    } on IOException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } on Exception catch (error) {
      // An answer that is not the homeserver's: a proxy whose server is away.
      throw HistoryFailed('${error.runtimeType}', everyRoom: true);
    }
    if (page.moved) return 0;
    _requestMissingKeys();
    final added = _timeline.events.length - before;
    if (added != 0) {
      _barren = 0;
      return added > 0 ? added : 0;
    }
    if (room.prev_batch == token) {
      _ended = true;
      _endToken = token;
    } else if (page.received == 0 && room.prev_batch != null) {
      // Not the beginning, but no server should do that for ever.
      if (++_barren >= _barrenLimit) {
        _barren = 0;
        throw const HistoryFailed('empty pages');
      }
    } else if (room.prev_batch != null && !_placed) {
      await _findPlace();
      _placed = true;
    }
    return 0;
  }

  /// Goes to the oldest event the device has.
  ///
  /// A page of nothing new is what a room gives whose place was lost, as it
  /// was on every install before [WeftMatrixStore]. Without this the server
  /// would hand out again, page after page, everything the device holds.
  Future<void> _findPlace() async {
    final room = _timeline.room;
    final oldest = _timeline.events.lastWhereOrNull((e) => e.status.isSynced);
    if (oldest == null) return;
    final token = room.prev_batch;
    final sdk.EventContext around;
    try {
      around = await room.client.getEventContext(
        room.id,
        oldest.eventId,
        limit: 1,
      );
    } on sdk.MatrixException {
      // Then the long way, page by page.
      return;
    }
    // The token after the event and not the one before: what else the answer
    // holds lies between them, and must not be left out.
    final place = around.end;
    if (place == null || room.prev_batch != token) return;
    room.prev_batch = place;
    await room.client.database.setRoomPrevBatch(place, room.id, room.client);
  }

  /// Asks for the keys of the events here this device cannot read yet.
  ///
  /// The SDK only ever asks the server-side key backup on its own, and only for
  /// events it happens to decrypt; nothing asked the user's *other* devices,
  /// so a message from before this device signed in, missing from the backup,
  /// stayed "The sender has not sent us the session key." forever on the
  /// desktop while the phone next to it could read it. A key that arrives
  /// re-decrypts the event in place: the timeline listens for it.
  ///
  /// Each session is asked once per run (the SDK remembers), and an unverified
  /// device asks nobody: no well-behaved client shares keys with one.
  void _requestMissingKeys() {
    _timeline.requestKeys(onlineKeyBackupOnly: false);
  }

  /// Releases the underlying timeline's subscriptions.
  void dispose() {
    openTimelinesOf(_timeline.room.client).remove(_timeline);
    unawaited(_cuts?.cancel());
    _timeline.cancelSubscriptions();
  }
}
