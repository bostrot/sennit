import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_richtext/weft_richtext.dart';
import 'package:weft_sms/weft_sms.dart' show isSmsRoomId;
import 'package:weft_store/weft_store.dart';

import '../services/attachments/attachment_outbox.dart';
import '../services/attachments/attachment_picker.dart'
    show attachmentSourceForFile;
import '../services/attachments/background_upload.dart';
import '../services/attachments/media_exporter.dart' show isNoSpace;
import '../services/attachments/media_shrinker.dart';
import '../services/attachments/video_poster.dart';
import 'accepted_name.dart';
import 'archive_returns.dart';
import 'attachment_preparer.dart';
import 'auto_reply_transport.dart';
import 'name_merges.dart';
import 'calendar_file_sender.dart';
import '../services/contacts/contact_book.dart'
    show ContactIdentity, contactAccount;
import 'device_contact_finder.dart';
import 'story_reply_transport.dart';
import 'room_joiner.dart';
import 'chat_nicknames.dart';
import 'chat_repository.dart';
import 'direct_peer.dart';
import 'group_photo_editor.dart';
import 'media_sender.dart';
import 'mention_content.dart';
import 'messenger_place_source.dart';
import 'missing_media_source.dart';
import 'note_to_self.dart';
import 'once_sender.dart';
import 'first_sync.dart';
import 'formatted_text_sender.dart';
import 'link_preview_sender.dart';
import 'own_reactions.dart';
import 'peer_presence.dart';
import 'people_directory.dart';
import 'room_history.dart';
import 'person_blocker.dart';
import 'profile_lookups.dart';
import 'room_activity.dart';
import 'send_order.dart';
import 'send_queue_source.dart';
import 'sms_chat_repository.dart';
import 'thread_activity.dart';
import 'read_points.dart';
import 'thread_reader.dart';
import 'timely_sender.dart';
import '../services/contacts/separated_chats.dart';
import '../services/diagnostics/log_scrubber.dart';
import '../services/messenger_link/messenger_link.dart';
import '../services/occasions/occasions.dart' show YearlyDate;
import '../services/sync/accepted_requests.dart';

/// Reads the whole of a picked file.
///
/// The one place the send path touches the disk, and injected for exactly that
/// reason: everything else about an attachment is decided from an
/// [AttachmentSource]'s header slice, so a test that supplies bytes here can
/// drive the entire pipeline without one.
typedef AttachmentBytesLoader =
    Future<Uint8List> Function(AttachmentSource source);

/// The command prefix of the bridge that carries [network], or null when
/// Sennit cannot learn it or the user has no login on that bridge.
typedef BridgeCommandPrefixLookup =
    Future<String?> Function(ChatNetwork network);

/// Reads the file [AttachmentSource.filename] names.
///
/// The pickers Sennit uses hand over a real path, and Android's share-in copies a
/// `content://` grant to a temp file before building a source, so by the time a
/// source reaches the repository its name is always openable. Read per upload
/// attempt rather than held: a twenty-photo share must not pin twenty files in
/// memory from the moment it is enqueued.
Future<Uint8List> readAttachmentFile(AttachmentSource source) =>
    File(source.filename).readAsBytes();

/// [ChatRepository] backed by a live Matrix session.
///
/// Rooms become chats; the identity graph decides which of those chats are the
/// same person and get folded into one merged conversation. The UI above this
/// is identical to the demo path — that is the point of the interface.
class MatrixChatRepository
    implements
        ChatRepository,
        AutoReplyTransport,
        NameMergeSource,
        HandSeparator,
        SeparationAnswerer,
        AttachmentPreparer,
        MediaSender,
        StoryReplyTransport,
        SendQueueSource,
        OnceSender,
        SendOrder,
        TimelySender,
        ThreadReader,
        ReadPointReader,
        FirstSyncState,
        RoomJoiner,
        PersonBlocker,
        LinkPreviewSender,
        FormattedTextSender,
        GroupPhotoEditor,
        DeviceContactFinder,
        PeopleDirectory,
        RoomHistory,
        MissingMediaSource,
        MessengerPlaceSource,
        NoteToSelfOpener {
  MatrixChatRepository(
    this._session, {
    IdentityStore? store,
    SearchStore? searchStore,
    RetentionStore? retention,
    SettingsStore? settings,
    MatrixAttachmentTransport? transport,
    AttachmentBytesLoader readBytes = readAttachmentFile,
    VideoPosterLoader videoPoster = extractVideoPoster,
    MediaShrinker? shrinker,
    AttachmentOutbox? outbox,
    SmsChatRepository? sms,
    void Function(List<UploadTask> tasks)? onUploads,
    void Function({
      required Map<String, bool?> messages,
      required bool offline,
    })?
    onSending,
    void Function(List<Separation> separated)? onSeparated,
    void Function(List<Separation> separated)? onSeparatedHere,
    void Function(List<Separation> separated)? onSeparatedUnsure,
    void Function(Set<String> rooms)? onRestored,
    void Function()? onOpen,
    bool settingsCurrent = true,
    BridgeCommandPrefixLookup? commandPrefixFor,
    ChatNicknames nicknames = const ChatNicknames(),
    this.archiveNoteDelay = const Duration(seconds: 5),
    NoteToSelfRooms? notesToSelf,
  }) : _store = store,
       _nicknames = nicknames,
       _settings = settings,
       _searchStore = searchStore,
       _retention = retention,
       _transportOverride = transport,
       _readBytes = readBytes,
       _videoPoster = videoPoster,
       _shrinker = shrinker ?? MediaShrinker(),
       _outbox = outbox,
       _sms = sms,
       _onUploads = onUploads,
       _onSending = onSending,
       _onSeparated = onSeparated,
       _onSeparatedHere = onSeparatedHere,
       _onSeparatedUnsure = onSeparatedUnsure,
       _onRestored = onRestored,
       _onOpen = onOpen,
       _settingsCurrent = settingsCurrent,
       _commandPrefixFor = commandPrefixFor,
       _activity = RoomActivityLog(settings: settings),
       _notes = notesToSelf ?? NoteToSelfRooms(_session.client) {
    // Rehydrate: stored handles and decisions rebuild the same partition the
    // user last saw, which is what makes an unmerge survive a restart.
    final storedHandles = _store?.loadHandles() ?? const <NetworkHandle>[];
    _graph = _loadGraph(storedHandles);
    // What the database already says, so the first rebuild does not say it
    // again. `_handleFingerprints` starts empty on every launch while the rows
    // it describes do not, and the refresh below reads an empty map as "none of
    // these handles has ever been written" — so every launch rewrote every
    // handle, plus the `unified_contact` row each merged one points at, one
    // synchronous SQLite statement at a time on the UI thread, before the inbox
    // had drawn. Seeded from the same rows the graph was just rehydrated from,
    // a handle that has not moved since the last run costs nothing.
    for (final handle in storedHandles) {
      _handleFingerprints[handle.id] = handleFingerprint(_asPersisted(handle));
    }
    _sendNetworks.addAll(_store?.loadSendNetworks() ?? const {});
    _acceptedRequests.addAll(_storedAccepted());
    _ownReactions = OwnReactionLog.fromJson(
      _settings?.getJson(WeftSettings.notifyOwnReactions),
    );
    _resolveMediaSupport();
    _rebuild();
    _noteMoved(synced: false);
    _syncSub = _session.client.onSync.stream.listen((update) {
      for (final MapEntry(:key, :value) in {...?update.rooms?.join}.entries) {
        if (value.timeline?.limited ?? false) _activity.forgetTurns(key);
      }
      _forgetStalePeers(update);
      _scheduleRebuild();
      unawaited(_checkArchive());
      unawaited(_publishAccepted(synced: true));
    });
    _ownReactionSub = _session.client.onTimelineEvent.stream.listen(
      (event) => unawaited(_noteOwnReaction(event)),
    );
    _syncStatusSub = _session.client.onSyncStatus.stream.listen(_onSyncStatus);
    _activitySubs = [
      _session.client.onTimelineEvent.stream.listen(
        (event) => _onActivityEvent(event, live: true),
      ),
      _session.client.onHistoryEvent.stream.listen(_onActivityEvent),
    ];
    unawaited(_seedActivity());
    unawaited(_seedThreads());
    if (_outbox != null) {
      _restored = _restoreFiles();
      // Not when only the session ended: the account is still here then.
      _signedOutSub = _session.states
          .where((state) => state == WeftSessionState.loggedOut)
          .listen((_) => _forgetUploads());
    }

    final sms = _sms;
    if (sms != null) {
      // SMS text goes through *this* repository's indexer rather than through a
      // second one, so a hybrid query covers it without knowing SMS exists. The
      // room id is resolved to a chat id at index time: a thread that has since
      // been merged must file its rows under the merged conversation, or the
      // search result opens a chat the inbox no longer shows.
      sms.indexer = (roomId, messages, {String chatTitle = ''}) =>
          indexMessages(
            chatForRoom(roomId)?.id ?? roomId,
            messages,
            chatTitle: chatTitle,
          );
      _smsSub = sms.updates.listen((_) {
        _rebuild();
        // Not before the first sync: the tags may be days old until then.
        if (_archiveChecked) unawaited(_checkArchive());
      });
      // Not awaited, and it must not be: reading the provider is a method
      // channel round trip, and the inbox has four other networks to draw
      // meanwhile. A phone where Sennit is not the default SMS app settles
      // immediately on "no threads" and nothing here ever fires again.
      unawaited(sms.start());
    }
  }

  /// How long the archive has to be quiet before [movedToArchive] tells.
  final Duration archiveNoteDelay;

  final WeftMatrixSession _session;
  final NoteToSelfRooms _notes;
  final IdentityStore? _store;
  final SettingsStore? _settings;
  final SearchStore? _searchStore;

  /// Self-deleting chats: which conversations erase themselves, and what has
  /// already been erased here. Null wherever retention is not configured, and
  /// every path below reads it as "nothing self-deletes".
  final RetentionStore? _retention;

  final AttachmentBytesLoader _readBytes;

  /// One frame of a video being sent, for its preview.
  final VideoPosterLoader _videoPoster;

  final MediaShrinker _shrinker;

  /// What was sent and is not in its chat yet, for after a restart. Null for
  /// a repository that sends no files, like the one behind a notification.
  final AttachmentOutbox? _outbox;

  /// The bytes of each photo scaled down for sending, held against the source
  /// that stands for them until the upload — and any retry of it — is over.
  final Expando<Uint8List> _shrunkBytes = Expando('shrunk photo');

  /// SMS, when this device has it and Sennit holds the role. Null everywhere
  /// else, which is the state every path below has to work in anyway.
  final SmsChatRepository? _sms;

  /// Told about every change to the upload queue, so the app can keep
  /// uploads running — with their progress in a notification — after the user
  /// leaves it.
  final void Function(List<UploadTask> tasks)? _onUploads;

  /// Told what became of the messages behind the uploads that are over, by the
  /// same ids: true once one is out, false when it was refused, null while it
  /// is on its way or waits. And whether there is no connection.
  final void Function({
    required Map<String, bool?> messages,
    required bool offline,
  })?
  _onSending;

  /// Takes back what the user gave a contact from the chats that turned out
  /// not to be theirs, before anybody sees those chats on their own.
  /// Told about every chat taken out of a contact, once on each device.
  final void Function(List<Separation> separated)? _onSeparated;

  /// Told about those this device took out, to tidy up the settings the
  /// devices share: once for all of them.
  final void Function(List<Separation> separated)? _onSeparatedHere;

  /// Told instead of [_onSeparatedHere] about those of which the user could
  /// not say which does not belong.
  final void Function(List<Separation> separated)? _onSeparatedUnsure;

  /// Told the rooms of chats that were put back.
  final void Function(Set<String> rooms)? _onRestored;

  /// Told when two came apart without a word about who left, or when that
  /// word has come.
  final void Function()? _onOpen;

  /// Whether the shared settings are what the other devices last made them.
  /// Before that, this one may be about to do again what another has done.
  bool _settingsCurrent;

  /// Device sync has caught up, or has nothing to catch up with.
  void settingsAreCurrent() {
    if (_settingsCurrent) return;
    _settingsCurrent = true;
    _separationsDirty = true;
    _scheduleRebuild();
  }

  late IdentityGraph _graph;
  StreamSubscription<sdk.SyncUpdate>? _syncSub;
  StreamSubscription<sdk.Event>? _ownReactionSub;

  /// The user's own reactions, for [Chat.reactedUpTo]. Persisted, because sync
  /// hands each one over once and a restart must not forget the chats it
  /// answered.
  late OwnReactionLog _ownReactions;
  StreamSubscription<sdk.SyncStatusUpdate>? _syncStatusSub;
  List<StreamSubscription<sdk.Event>> _activitySubs = const [];

  /// What last happened in each room that moves it up the inbox. See
  /// [RoomActivityLog] for why that is not `Room.lastEvent`.
  final RoomActivityLog _activity;
  StreamSubscription<void>? _smsSub;

  final _chatsController = StreamController<List<Chat>>.broadcast();
  List<Chat> _chats = const [];

  /// [_chats] by conversation id and by room id.
  ///
  /// Nearly every question asked of this class starts with "which chat is
  /// this", and it is asked per visible row and per bubble: who is typing, is
  /// the peer online, who has read what. Answered by scanning the inbox, each
  /// of those cost the length of the inbox — a few thousand comparisons, a few
  /// dozen times a frame. Rebuilt with the list, in [_rebuild].
  Map<String, Chat> _chatById = const {};
  Map<String, Chat> _chatByRoomId = const {};

  /// Coalesces the initial-sync storm: sync can tick many times a second
  /// while a large account catches up, and every tick used to rebuild every
  /// chat — three membership scans per room, per tick — which is most of what
  /// "the app takes long to load" was. One trailing rebuild per 300ms keeps
  /// the inbox as fresh as an eye can tell and cuts the work by an order of
  /// magnitude.
  Timer? _rebuildDebounce;
  final DateTime _bornAt = DateTime.now();
  void _scheduleRebuild() {
    // The whole room scan runs on the UI thread, so its cadence *is* the
    // scroll's frame budget. While the initial sync storm is still landing —
    // the first half minute — one rebuild every 1.5s keeps the inbox alive
    // without re-scanning the world under the user's finger; after that the
    // 300ms trailing edge is imperceptible again.
    final settling =
        DateTime.now().difference(_bornAt) < const Duration(seconds: 30);
    _rebuildDebounce ??= Timer(
      Duration(milliseconds: settling ? 1500 : 300),
      () {
        _rebuildDebounce = null;
        _rebuild();
      },
    );
  }

  final Map<String, ChatNetwork> _sendNetworks = {};

  /// Whether the homeserver serves media from the authenticated endpoint.
  /// Assumed true (the modern default) until the probe answers; a rebuild
  /// follows so avatars correct themselves rather than staying broken.
  bool _authenticatedMedia = true;

  /// What was last written to the identity store per handle, so an unchanged
  /// handle is not rewritten on every sync-driven refresh.
  ///
  /// Seeded in the constructor from the rows already in the database, because
  /// an empty map at launch means every one of them gets written back
  /// unchanged. See [handleFingerprint] for why comparing these strings is the
  /// same question as comparing the rows.
  final Map<String, String> _handleFingerprints = {};

  /// The newest event each room was receipted up to, from this session.
  ///
  /// `Room.notificationCount` is the *server's* number and only moves after
  /// the receipt lands and a sync returns; until then the badge the user just
  /// cleared would still glow. A room whose last event is the one we already
  /// receipted reads as zero, whatever the server still says.
  final Map<String, String> _readUpTo = {};

  /// How many messages a room marked unread from one of them has waiting,
  /// by room id — the badge [markUnreadFrom] asked for. Read only while the
  /// room's unread flag stands, and dropped when the room is read.
  final Map<String, int> _unreadFrom = {};

  /// Thread replies and room-level messages as sync delivers them, for the
  /// inbox's unread threads and for deciding whether a room with threads in
  /// it has been read. See [ThreadActivityLog].
  final ThreadActivityLog _threads = ThreadActivityLog();

  /// Where this session read each thread up to, by room and then root.
  ///
  /// The threaded receipt's twin of [_readUpTo]: the row leaves the inbox's
  /// list the moment the thread is read, not a server round trip and a sync
  /// later.
  final Map<String, Map<String, DateTime>> _threadReadAt = {};

  /// Thread roots already asked of the database or the server.
  final Set<String> _threadRootLookups = {};

  /// Profiles fetched for DM partners whose member event was never loaded.
  final Map<String, sdk.Profile> _profiles = {};
  final Set<String> _profilesInFlight = {};

  /// Profile lookups go out a few at a time. One rebuild of a large account
  /// asks for a profile per conversation, and issuing them together was a
  /// couple of thousand requests in one frame — see [LookupLane].
  final LookupLane _profileLane = LookupLane();

  /// The room's member list is lazy-loaded, so a bridged contact's avatar is
  /// usually not in memory at all — which is why avatars stayed as initials
  /// however the URL was built. Ask the server once per peer, then rebuild.
  ///
  /// Two lookups, in order. The global profile is first because it is one
  /// request that answers for every room the user shares. But a bridge ghost's
  /// global profile is frequently empty — many bridges only put the contact's
  /// picture on the *member event* of the portal room — so an empty answer
  /// falls back to reading `m.room.member` state from [room] directly.
  void _ensureProfile(String userId, {sdk.Room? room}) {
    if (_profiles.containsKey(userId) || _profilesInFlight.contains(userId)) {
      return;
    }
    _profilesInFlight.add(userId);

    Future<(sdk.Profile, bool failed)> lookup() async {
      var failed = false;
      sdk.Profile? profile;
      try {
        profile = await _client.getProfileFromUserId(userId);
      } on Exception catch (error) {
        failed = true;
        debugPrint('weft: profile fetch failed: $error');
      }
      if (profile?.avatarUrl != null || room == null) {
        return (profile ?? sdk.Profile(userId: userId), failed);
      }
      try {
        final member = await _client.getRoomStateWithKey(
          room.id,
          'm.room.member',
          userId,
        );
        final avatar = member['avatar_url'];
        return (
          sdk.Profile(
            userId: userId,
            displayName:
                (member['displayname'] as String?) ?? profile?.displayName,
            avatarUrl: avatar is String ? Uri.tryParse(avatar) : null,
          ),
          false,
        );
      } on Exception catch (error) {
        debugPrint('weft: member state fetch failed: $error');
        return (profile ?? sdk.Profile(userId: userId), true);
      }
    }

    _profileLane.add(() async {
      final (profile, failed) = await lookup();
      // What the inbox shows for this person right now. Read before the answer
      // is filed, because afterwards it *is* the answer.
      final shown = _graph.handleFor(userId);
      _profiles[userId] = profile;
      _profilesInFlight.remove(userId);
      // An answer that came out of a *network failure* is not an answer: a
      // DNS blip during first sync used to cache "no name, no picture" for
      // the rest of the session. The empty result still serves for now, but
      // it expires, so a later rebuild asks again on a healthier connection.
      if (failed && profile.avatarUrl == null && profile.displayName == null) {
        Timer(const Duration(seconds: 45), () => _profiles.remove(userId));
      }
      // A name is as much a reason to redraw as a picture: chats waiting on a
      // lazy-loaded member are titled by their raw identifier until this lands.
      //
      // Only when it says something the inbox is not already showing, though,
      // and never straight away. A rebuild scans every room and, when a handle
      // moved, scores every pair of them for a merge; one per answer made a
      // launch cost the square of the account — a thousand contacts, a
      // thousand full rebuilds, back to back on the UI thread, every time the
      // app was opened. Scheduled, the answers that land within one window
      // share a single rebuild.
      final name = profile.displayName?.trim();
      final news =
          _thumbnail(profile.avatarUrl?.toString()) != shown?.avatarUrl ||
          (name != null &&
              name.isNotEmpty &&
              stripNetworkTag(name) != shown?.displayName);
      if (news) _scheduleRebuild();
    });
  }

  Future<void> _resolveMediaSupport() async {
    try {
      final supported = await _client.authenticatedMediaSupported();
      if (supported == _authenticatedMedia) return;
      _authenticatedMedia = supported;
      _rebuild();
    } on Object catch (error) {
      // Probe failed; the assumed default stands.
      //
      // `Object`, not `Exception`. The repository is built before the client
      // necessarily has a homeserver, and asking one that is not there throws
      // a `TypeError` from inside the SDK — an `Error`, which an `on Exception`
      // clause does not catch. That escaped as an unhandled exception on every
      // launch of a signed-out app: loud, alarming, and about a probe whose
      // failure this method is written to tolerate.
      debugPrint('weft: media-auth probe failed, assuming default: $error');
    }
  }

  /// Timelines are expensive to build and hold subscriptions, so an open chat
  /// reuses its sources instead of rebuilding them on every sync.
  final Map<String, MergedTimeline> _timelines = {};
  final Map<String, List<TimelineSource>> _sources = {};

  /// The identity graph as the store has it: stored handles with their
  /// contact assignment, and every merge verdict.
  ///
  /// A Matrix account known only from a group has no conversation this device
  /// would learn of it from, so a verdict about one from another device brings
  /// it along.
  IdentityGraph _loadGraph(List<NetworkHandle> storedHandles) {
    final decisions = _store?.loadDecisions() ?? const <StoredDecision>[];
    final known = {for (final handle in storedHandles) handle.id};
    final accounts = <String>{};
    for (final decision in decisions) {
      if (decision.verdict != MergeVerdict.merged.name) continue;
      final ids = decision.pair.split('|');
      if (!ids.any(known.contains)) continue;
      accounts.addAll(
        ids.where(
          (id) =>
              !known.contains(id) &&
              _isMatrixId(id) &&
              networkFromUserId(id) == ChatNetwork.matrix,
        ),
      );
    }
    return IdentityGraph(
      // The scorer reads its two knobs from settings: the country code that
      // makes national numbers comparable, and whether same-name pairs merge
      // on their own. Auto-merge defaults on — its rule is narrow enough to
      // trust (the same first and last name of two words or more, middle
      // names aside; different networks; one-to-one; never two contacts that
      // already share a network; never again after an unmerge) and it is what
      // makes a fresh login fold a person's three apps into one conversation
      // without a tour through the merge screen.
      scorer: MergeScorer(
        config: MergeScoringConfig(
          autoMergeOnIdentitySignal:
              _settings?.getBool(
                WeftSettings.autoMergeOnIdentitySignal,
                fallback: true,
              ) ??
              true,
          defaultCountryCode: _settings?.getString(
            WeftSettings.defaultCountryCode,
          ),
        ),
      ),
      handles: [
        for (final handle in storedHandles) _withCheckedPhone(handle),
        for (final id in accounts) _accountHandle(id),
      ],
      decisions: [
        for (final d in decisions)
          MergeDecision(
            pair: d.pair,
            verdict: d.verdict == MergeVerdict.merged.name
                ? MergeVerdict.merged
                : MergeVerdict.rejected,
            source: MergeDecisionSource.fromName(d.source),
            decidedAt: d.decidedAt,
          ),
      ],
      idFactory: _idFactory(),
    );
  }

  /// [handle] without its number when nobody but the account itself could have
  /// said so. Rows of older versions, and of chats that are gone, may have one.
  NetworkHandle _withCheckedPhone(NetworkHandle handle) =>
      handle.phoneE164 == null ||
          isNamedByNetwork(handle, ownId: _client.userID)
      ? handle
      : NetworkHandle(
          id: handle.id,
          network: handle.network,
          remoteId: handle.remoteId,
          matrixUserId: handle.matrixUserId,
          roomId: handle.roomId,
          displayName: handle.displayName,
          avatarUrl: handle.avatarUrl,
          email: handle.email,
          avatarDHash: handle.avatarDHash,
          unifiedContactId: handle.unifiedContactId,
        );

  /// Re-reads the merge verdicts and send networks another device wrote into
  /// the store through device sync, and redraws the inbox with them.
  ///
  /// The graph is rebuilt rather than patched: a verdict that arrives is a
  /// verdict about the partition, and rehydrating from every verdict is the one
  /// path that already turns "merged a–b, rejected b–c" into contacts — the
  /// same path a restart takes, so a synced merge looks exactly like one made
  /// here before the last launch.
  void reloadSyncedPreferences() {
    final store = _store;
    if (store == null) return;
    final current = {for (final h in _graph.handles) h.id: h};
    for (final stored in store.loadHandles()) {
      current.putIfAbsent(stored.id, () => stored);
    }
    // Where a contact comes apart, the first keeps its id, and with it the
    // chat that is open: who stayed before who left, and of those the bridges'
    // own chats.
    final left = switch (_settings) {
      final settings? => {
        for (final decision in store.loadDecisions())
          if (decision.verdict == MergeVerdict.rejected.name)
            ...?SeparatedChats(settings).saidOf(decision.pair)?.who,
      },
      null => const <String>{},
    };
    _graph = _loadGraph([
      for (final gone in [false, true])
        for (final filed in [true, false])
          for (final h in current.values)
            if (left.contains(h.id) == gone && _filed.contains(h.id) == filed)
              h.copyWith(unifiedContactId: _graph.contactIdOf(h.id)),
    ]);
    // Merged again on another device: who left here once says nothing about
    // the next time.
    bool together(String pair) {
      final [a, b] = [for (final id in pair.split('|')) _graph.contactIdOf(id)];
      return a != null && a == b;
    }

    _leftHere.removeWhere((pair, _) => together(pair));
    if (_settings case final settings?) {
      final chats = SeparatedChats(settings);
      if (chats.own.keys.any(together)) {
        chats.own = {...chats.own}..removeWhere((pair, _) => together(pair));
      }
    }
    _sendNetworks
      ..clear()
      ..addAll(store.loadSendNetworks());
    _reloadAccepted();
    _separationsDirty = true;
    // What another device merged by itself has to pass here as well.
    _handlesDirty = true;
    _invalidateTimelines();
    _persistGraph();
    _rebuild();
  }

  static String Function() _idFactory() {
    // Stamped per run: the old counter restarted at zero every launch and
    // collided with ids already persisted, which dropped freshly unmerged
    // (and brand-new) handles into strangers' contacts. The graph now also
    // refuses colliding ids outright; this makes them not happen at all.
    var n = 0;
    final run = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    return () => 'contact_${run}_${n++}';
  }

  sdk.Client get _client => _session.client;

  @override
  IdentityGraph get identityGraph => _graph;

  @override
  List<ChatNetwork> get availableNetworks {
    // Only networks the user actually has rooms on — an empty rail is better
    // than one advertising bridges they never set up.
    final seen = <ChatNetwork>{};
    for (final room in _client.rooms) {
      seen.add(_networkOf(room));
    }
    // SMS earns its place in the rail the same way: by there being threads on
    // it. A phone where the role was declined has none and is offered none.
    if (_sms?.chats.isNotEmpty ?? false) seen.add(ChatNetwork.sms);
    // A bridge Weft has no network for is not one network but as many as
    // there are such bridges; the rail lists them by name from the chats.
    seen.remove(ChatNetwork.unknown);
    return ChatNetwork.values.where(seen.contains).toList(growable: false);
  }

  @override
  Stream<List<Chat>> watchChats() async* {
    yield _chats;
    yield* _chatsController.stream;
  }

  @override
  Chat? chatForRoom(String roomId) =>
      _chatByRoomId[roomId] ?? _chatForMergedId(roomId);

  /// The rooms of merged chats that are listed under another id by now, by
  /// the id they had: verdicts from another device can put them in another
  /// contact while a chat is open. Kept over a restart.
  late final Map<String, List<String>> _formerRooms = switch (_settings) {
    final settings? => SeparatedChats(settings).former,
    null => {},
  };

  /// The chat [id] stands for when no merged chat is listed under it: the
  /// contact was put together with another, or came apart.
  ///
  /// A chat that is open must never turn into the one that was taken out of
  /// it. So while nobody has said who of them that is, it stands for none.
  Chat? _chatForMergedId(String id) {
    if (!id.startsWith(_mergedPrefix)) return null;
    if (_chatById[id] case final chat?) return chat;
    final holders = _graph.handlesInContact(id.substring(_mergedPrefix.length));
    final rooms = _formerRooms[id];
    if (rooms == null) {
      // From before the rooms were kept. Whoever has the id of the contact now
      // need not be who had it then.
      final chats = {for (final other in holders) ?_chatByRoomId[other.roomId]};
      if (chats.length != 1) return null;
      final ids = {for (final other in holders) other.id};
      final doubt = _graph.decisions.any((decision) {
        if (decision.verdict != MergeVerdict.rejected) return false;
        final here = decision.pair.split('|').where(ids.contains).toSet();
        if (here.isEmpty) return false;
        final said = _saidOf(decision);
        return said == null || !said.unsure && here.any(said.who.contains);
      });
      return doubt ? null : chats.single;
    }

    final word = _wordOn(rooms);
    if (word.open.isNotEmpty) return null;
    bool stays(String room) => !word.gone.contains(room);
    final left = {for (final room in rooms) ?_chatByRoomId[room]}
      ..removeAll([for (final room in word.gone) ?_chatByRoomId[room]]);
    // Nobody can say who it was, and one of them is not here any more.
    if (word.unsure &&
        rooms.any((room) => stays(room) && _chatByRoomId[room] == null)) {
      return null;
    }
    if (left.length == 1) return left.single;
    if (!word.unsure) return null;
    return holders
            .map((other) => _chatByRoomId[other.roomId])
            .nonNulls
            .firstOrNull ??
        left.firstOrNull ??
        rooms.map((room) => _chatByRoomId[room]).nonNulls.firstOrNull;
  }

  /// What is known of those who were in one merged chat with [rooms]: the
  /// rooms of who left, the pairs that came apart without anybody saying who
  /// that was, and whether the user could not say. Somebody whose chat is not
  /// here any more counts as well.
  ({Set<String> gone, Set<String> open, bool unsure}) _wordOn(
    List<String> rooms,
  ) {
    final roomOf = {
      for (final handle in _graph.handles)
        if (handle.roomId case final room? when rooms.contains(room))
          handle.id: room,
    };
    final gone = <String>{};
    final silent = <String>{};
    var unsure = false;
    for (final decision in _graph.decisions) {
      if (decision.verdict != MergeVerdict.rejected) continue;
      final [a, b] = decision.pair.split('|');
      final (roomA, roomB) = (roomOf[a], roomOf[b]);
      if (roomA == null || roomB == null) continue;
      final chat = _chatByRoomId[roomA];
      if (chat != null && chat == _chatByRoomId[roomB]) continue;
      switch (_saidOf(decision)) {
        case null:
          silent.add(decision.pair);
        case (:final who, unsure: false):
          gone.addAll(who.map((id) => roomOf[id]).nonNulls);
        case _:
          unsure = true;
      }
    }
    return (
      gone: gone,
      // One word about somebody who left is enough for all they were with.
      open: {
        for (final pair in silent)
          if (!pair.split('|').any((id) => gone.contains(roomOf[id]))) pair,
      },
      unsure: unsure,
    );
  }

  @override
  void sayWhoStays(String mergedId, Set<String> rooms) {
    final settings = _settings;
    final former = _formerRooms[mergedId];
    if (settings == null || former == null) return;
    final stays = {
      for (final handle in _graph.handles)
        if (rooms.contains(handle.roomId)) handle.id,
    };
    final chats = SeparatedChats(settings);
    chats.own = {
      ...chats.own,
      for (final pair in _wordOn(former).open)
        pair: pair.split('|').toSet().difference(stays),
    };
    _separationsDirty = true;
    _rebuild();
  }

  /// Who left when the pair of [decision] came apart; see
  /// [SeparatedChats.saidOf].
  ({Set<String> who, bool unsure})? _saidOf(MergeDecision decision) {
    final said = switch (_settings) {
      final settings? => SeparatedChats(settings).saidOf(decision.pair),
      null => null,
    };
    if (said != null) return said;
    if (_leftHere[decision.pair] case final who?) {
      return (who: {who}, unsure: false);
    }
    if (decision.source != MergeDecisionSource.auto) return null;
    final who = {
      for (final id in decision.pair.split('|'))
        if (_graph.handleFor(id) case final handle?
            when !_mayStayMerged(handle))
          id,
    };
    return (who: who, unsure: who.length != 1);
  }

  /// Who was separated by hand on this run, by pair.
  final Map<String, String> _leftHere = {};

  @override
  bool get receivingFirstSync =>
      _client.isLogged() && _client.prevBatch == null;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    final existing = _timelines[chatId];
    if (existing != null) return existing;

    final chat = _chatById[chatId];
    if (chat == null) {
      throw ArgumentError.value(chatId, 'chatId', 'Unknown chat');
    }

    // Opened concurrently: a merged chat spans several rooms, and opening them
    // one after another would make a three-network conversation three times
    // slower to appear.
    final opened = await Future.wait([
      for (final source in chat.sources) _tryOpenTimeline(source),
    ]);

    final sources = opened.whereType<TimelineSource>().toList();
    if (sources.isEmpty) {
      throw StateError('Chat $chatId has no reachable rooms');
    }

    final merged = MergedTimeline(sources: sources);
    _timelines[chatId] = merged;
    _sources[chatId] = sources;
    return merged;
  }

  /// [_openTimeline], or null when it fails: the other rooms of a merged chat
  /// still open, and [_followRooms] tries this one again.
  Future<TimelineSource?> _tryOpenTimeline(ChatSource source) async {
    try {
      return await _openTimeline(source);
    } on Object catch (error) {
      // The kind only: the text of a database error quotes room ids.
      debugPrint(
        'weft: a ${source.network.id} room did not open: ${error.runtimeType}',
      );
      return null;
    }
  }

  /// When [_followRooms] last tried a room, by room id, and those it is on.
  final Map<String, DateTime> _roomTriedAt = {};
  final Set<String> _roomsOpening = {};
  static const Duration _roomRetryAfter = Duration(seconds: 5);

  /// Keeps open merged timelines on the rooms their chat has now: one that
  /// arrived, or could not be opened before, joins in, and one that is gone
  /// leaves. The rest keep the history they have loaded.
  void _followRooms() {
    for (final chatId in _timelines.keys.toList()) {
      final chat = _chatById[chatId];
      final open = _sources[chatId];
      if (chat == null || open == null || !chat.isMerged) continue;
      final wanted = {for (final s in chat.sources) s.roomId};
      if (open.any((s) => !wanted.contains(s.roomId))) {
        _setSources(chatId, [
          for (final s in open)
            if (wanted.contains(s.roomId)) s,
        ]);
      }
      final now = DateTime.now();
      for (final source in chat.sources) {
        final id = source.roomId;
        final tried = _roomTriedAt[id];
        if (open.any((s) => s.roomId == id) ||
            _roomsOpening.contains(id) ||
            (tried != null && now.difference(tried) < _roomRetryAfter)) {
          continue;
        }
        _roomTriedAt[id] = now;
        _roomsOpening.add(id);
        unawaited(_joinIn(chatId, source));
      }
    }
  }

  Future<void> _joinIn(String chatId, ChatSource source) async {
    final opened = await _tryOpenTimeline(source);
    _roomsOpening.remove(source.roomId);
    if (opened == null) return;
    final open = _sources[chatId];
    final wanted = _chatById[chatId]?.roomIds.contains(source.roomId) ?? false;
    if (open == null ||
        !wanted ||
        _chatsController.isClosed ||
        open.any((s) => s.roomId == source.roomId)) {
      _closeSource(opened);
      return;
    }
    _setSources(chatId, [...open, opened]);
    // A new list, or nobody is told: an equal one is no news.
    _chatsController.add(_chats = List.of(_chats));
  }

  /// Makes [sources] the timeline of [chatId], and has open screens take it.
  void _setSources(String chatId, List<TimelineSource> sources) {
    for (final old in _sources[chatId] ?? const <TimelineSource>[]) {
      if (!sources.contains(old)) _closeSource(old);
    }
    if (sources.isEmpty) {
      _sources.remove(chatId);
      _timelines.remove(chatId);
    } else {
      _sources[chatId] = sources;
      _timelines[chatId] = MergedTimeline(sources: sources);
    }
    _timelineEpoch++;
  }

  void _closeSource(TimelineSource source) {
    switch (source) {
      case MatrixTimelineSource():
        source.dispose();
      default:
        // An SMS leg holds no subscription of its own; the repository that
        // built it drops its cache so a reopen re-reads the provider.
        _sms?.closeTimeline(source.roomId);
    }
  }

  Future<TimelineSource?> _openTimeline(ChatSource source) async {
    // An SMS leg is opened from the provider, not the homeserver, and is
    // otherwise an ordinary source: the watermark rule interleaves it with a
    // WhatsApp leg exactly as it interleaves two bridged ones.
    if (source.network == ChatNetwork.sms) {
      return _sms?.openTimeline(source.roomId);
    }

    final room = _client.getRoomById(source.roomId);
    if (room == null) return null;

    return MatrixTimelineSource(
      timeline: await room.getTimeline(),
      network: source.network,
      ownUserId: _client.userID,
      resolveSender: _identityOf,
      people: personFor,
      peopleRevision: () => _peopleRevision,
      // What a retention sweep has already deleted here. Read at open rather
      // than per event: the homeserver still holds these, so a backfill would
      // otherwise walk them straight back into a conversation the user was
      // told erases itself.
      purgedEventIds: _retention?.purgedIn(source.roomId) ?? const {},
    );
  }

  /// The person behind a sender id, for reaction dedupe.
  ///
  /// Recorded merge decisions only: `_graph` answers from handles the user has
  /// actually merged, and an unknown ghost stays itself. The heuristics next
  /// door in `networkFromUserId` guess a network from the shape of a localpart,
  /// which is fine for deciding a glyph and disqualifying here — collapsing two
  /// people who merely look alike does not show a bad suggestion, it deletes
  /// one of their reactions from the tally.
  String _identityOf(String senderId) =>
      _graph.contactIdForUser(senderId) ?? senderId;

  /// The merged contacts by contact id, as of the last rebuild.
  Map<String, KnownPerson> _people = const {};
  int _peopleRevision = 0;

  /// The nicknames and pictures the user gave their chats.
  ChatNicknames _nicknames;

  void setNicknames(ChatNicknames nicknames) {
    if (nicknames == _nicknames) return;
    _nicknames = nicknames;
    _scheduleRebuild();
  }

  /// Null for the user themselves: their accounts are "You", or what the
  /// group calls them.
  @override
  KnownPerson? personFor(String userId) {
    if (_people.isEmpty || userId == _client.userID) return null;
    return _people[_graph.contactIdForUser(userId)];
  }

  @override
  int get peopleRevision => _peopleRevision;

  @override
  Map<String, KnownPerson> get people => {
    for (final handle in _graph.handles)
      handle.matrixUserId: ?personFor(handle.matrixUserId),
  };

  /// Works out what each merged contact is called, before any message is
  /// mapped: the name and picture their own chat gets in [_applyMerges], under
  /// the user's nickname for it.
  void _refreshPeople(List<UnifiedContact> merged) {
    final own = _client.userID;
    final ownContact = own == null ? null : _graph.contactIdForUser(own);
    final next = <String, KnownPerson>{};
    for (final contact in merged) {
      if (contact.id == ownContact) continue;
      final nickname = _nicknames.ofRooms([
        _mergedChatId(contact),
        ...contact.roomIds,
      ]);
      next[contact.id] = KnownPerson(
        contactId: contact.id,
        name: nickname.name ?? _nameOf(contact),
        avatarUrl:
            nickname.photo ?? contact.avatarUrl ?? _roomPictureOf(contact),
      );
    }
    if (mapEquals(next, _people)) return;
    _people = next;
    _peopleRevision++;
  }

  static const String _mergedPrefix = 'merged:';

  static String _mergedChatId(UnifiedContact contact) =>
      '$_mergedPrefix${contact.id}';

  /// The address book's name for a merged contact, or the best of the names
  /// their accounts have.
  String _nameOf(UnifiedContact contact) =>
      _contactNameForPhones([
        for (final handle in contact.handles) handle.phoneE164,
      ]) ??
      contact.displayName;

  /// A bridge may put the contact's picture on the chat instead of on them.
  String? _roomPictureOf(UnifiedContact contact) {
    for (final id in contact.roomIds) {
      final room = _client.getRoomById(id);
      if (room == null) continue;
      if (_avatarFor(room) case final picture?) return picture;
    }
    return null;
  }

  /// [message], filed before now, with its sender called what the user calls
  /// them.
  WeftMessage _called(WeftMessage message) {
    final name = personFor(message.senderId)?.name;
    return name == null || name == message.senderName
        ? message
        : message.copyWith(senderName: name);
  }

  /// Whether [senderId] is the user: their account, or a bridge handle merged
  /// into it — the same reading the reaction bar uses for "yours".
  bool isOwnSender(String senderId) {
    final own = _client.userID;
    if (own == null) return false;
    return senderId == own || _identityOf(senderId) == _identityOf(own);
  }

  /// Keeps [_ownReactions] up to date with one timeline event from sync: a
  /// reaction of the user's is recorded, a redaction of one forgets it.
  ///
  /// The user's own means the same as in the reaction bar — their account, or
  /// a handle merged into it — which covers what a double-puppeting bridge
  /// relays from the phone.
  Future<void> _noteOwnReaction(sdk.Event event) async {
    final roomId = event.roomId;
    if (roomId == null) return;
    if (event.type == sdk.EventTypes.Redaction) {
      final redacts = event.redacts ?? event.content['redacts'];
      if (redacts is String && _ownReactions.redact(roomId, redacts)) {
        _ownReactionsChanged();
      }
      return;
    }
    final own = _client.userID;
    if (own == null) return;
    final target = ownReactionTarget(
      type: event.type,
      eventId: event.eventId,
      senderId: event.senderId,
      content: event.content,
      isOwn: (sender) =>
          sender == own || _identityOf(sender) == _identityOf(own),
    );
    if (target == null) return;
    final room = event.room;
    final last = room.lastEvent;
    final targetAt = last?.eventId == target
        ? last!.originServerTs
        : (await _client.database.getEventById(target, room))?.originServerTs;
    // A message this device never stored is older than anything a reaction
    // could still answer.
    if (targetAt == null) return;
    if (_ownReactions.record(roomId, event.eventId, targetAt)) {
      _ownReactionsChanged();
    }
  }

  void _ownReactionsChanged() {
    if (_closed) return;
    _settings?.setJson(WeftSettings.notifyOwnReactions, _ownReactions.toJson());
    _scheduleRebuild();
  }

  /// Releases an open chat's timelines when the user navigates away.
  void closeTimeline(String chatId) {
    (_sources.remove(chatId) ?? const <TimelineSource>[]).forEach(_closeSource);
    _timelines.remove(chatId);
  }

  @override
  Future<void> send(
    String chatId,
    String body, {
    ChatNetwork? via,
    OutgoingLinkPreview? linkPreview,
  }) => _send(
    chatId,
    body,
    _sendSource(chatId, via: via),
    linkPreview: linkPreview,
  );

  @override
  Future<void> sendNext(
    String chatId,
    String body, {
    String? id,
    String? after,
    SendTaken? onTaken,
    ChatNetwork? via,
  }) async {
    if (after != null) await _waitForSend(after);
    var source = _sendSource(chatId, via: via);
    if (id != null) source = await _sourceKnowing(chatId, id) ?? source;
    await _send(chatId, body, source, id: id, after: after, onTaken: onTaken);
  }

  @override
  Future<bool?> knowsSend(String chatId, String id) async {
    if (_chatById[chatId] == null) return null;
    return await _sourceKnowing(chatId, id) != null;
  }

  Future<void> _send(
    String chatId,
    String body,
    ChatSource source, {
    OutgoingLinkPreview? linkPreview,
    String? id,
    String? after,
    SendTaken? onTaken,
  }) async {
    if (source.network == ChatNetwork.sms) {
      await _requireSms().send(source.roomId, body);
      onTaken?.call(rest: '');
      return;
    }
    final room = _roomFor(source);
    final pieces = _piecesFor(source.network, body);
    final carrier = previewPieceIndex(pieces, linkPreview);
    var taken = 0;
    var before = after;
    for (final (i, piece) in pieces.indexed) {
      // Nothing can be written down here any more, so the caller has to know.
      final given = i == 0 || id == null ? id : '$id.$i';
      ClientClosedException closed(String unsent, String? id) =>
          ClientClosedException(unsent: unsent, after: before, id: id);
      final unsent = body.substring(taken).trimLeft();
      if (_closes) throw closed(unsent, given);
      taken = body.indexOf(piece, taken) + piece.length;
      final txid = given ?? _client.generateUniqueTransactionId();
      final rest = body.substring(taken).trimLeft();
      var told = onTaken == null || given == null;
      void tell() {
        if (told) return;
        told = true;
        onTaken!(rest: rest, restId: rest.isEmpty ? null : '$id.${i + 1}');
      }

      final taking = told
          ? null
          : takenBy(_client).where((id) => id == txid).listen((_) => tell());
      bool written;
      try {
        written = given != null && await _takenOver(room, given);
        if (!written) {
          // Not past one that still waits: it goes out behind it.
          final behind =
              before != null &&
              _sendQueue.failureOf(before) == SendFailure.offline;
          written = await _unlessClosed(
            _trackSend(
              room.id,
              (txid) => _sendPiece(
                room,
                piece,
                txid: txid,
                linkPreview: i == carrier ? linkPreview : null,
              ),
              txid: txid,
              behind: behind,
            ),
          );
          if (behind && _reachable) unawaited(_resendQueued());
        }
      } on sdk.EventTooLarge {
        rethrow;
      } on sdk.MatrixException {
        rethrow;
      } on Object {
        if (!_closes) rethrow;
        written = false;
      } finally {
        await taking?.cancel();
      }
      // What the database has is in the queue too, and the next client's to
      // send. The rest is not.
      if (!written && !hasTaken(_client, txid)) throw closed(unsent, txid);
      tell();
      before = txid;
    }
  }

  /// Whether the message [id], begun by another client, is here already. It
  /// is in the queue then, unless it is out.
  Future<bool> _takenOver(sdk.Room room, String id) async {
    final known = await _knownSend(room, id);
    if (known == null) return false;
    if (!known.status.isSent && _sendQueue.failureOf(id) == null) {
      _recordSend(id, room.id, SendFailure.offline);
    }
    if (_reachable) unawaited(_resendQueued());
    return true;
  }

  /// [sending], but not much longer than the client is open: the SDK may
  /// never come back from a send whose database closed. False when it did not
  /// finish.
  Future<bool> _unlessClosed(Future<void> sending) async {
    final done = Completer<bool>();
    void finish({required bool sent}) {
      if (!done.isCompleted) done.complete(sent);
    }

    Timer? leaving;
    void leave() => leaving ??= Timer(
      const Duration(seconds: 2),
      () => finish(sent: false),
    );
    final closing = closingOf(_client).listen((_) => leave());
    if (isClosing(_client)) leave();
    unawaited(
      sending.then(
        (_) => finish(sent: true),
        onError: (Object error, StackTrace stack) {
          if (!done.isCompleted) done.completeError(error, stack);
        },
      ),
    );
    try {
      return await done.future;
    } finally {
      leaving?.cancel();
      await closing.cancel();
    }
  }

  /// The leg of [chatId] that has the message sent as [id].
  Future<ChatSource?> _sourceKnowing(String chatId, String id) async {
    ChatSource? source;
    for (final leg in _chatById[chatId]?.sources ?? const <ChatSource>[]) {
      if (leg.network == ChatNetwork.sms) continue;
      final room = _client.getRoomById(leg.roomId);
      if (room != null && await _knownSend(room, id) != null) source = leg;
    }
    return source;
  }

  @override
  Future<bool> sendOnce(
    String chatId,
    String body, {
    required String id,
  }) async {
    var source = _sendSource(chatId);
    if (source.network == ChatNetwork.sms) {
      throw StateError('An SMS cannot be told from its repetition');
    }
    // The user may have switched the chat to another network since: what
    // started on one of them stays there.
    source = await _sourceKnowing(chatId, id) ?? source;
    final room = _roomFor(source);
    var sent = true;
    for (final (i, piece) in _piecesFor(source.network, body).indexed) {
      final txid = i == 0 ? id : '$id.$i';
      final known = await _knownSend(room, txid);
      if (known != null) {
        if (known.status.isSent) continue;
        if (known.status.isSending &&
            !room.sendingQueueEventsByTxId.contains(txid)) {
          // Left by a run that was stopped: nobody is sending it.
          known.status = sdk.EventStatus.error;
          final eventId = await _trackSend(
            room.id,
            (_) => known.sendAgain(txid: txid),
            txid: txid,
          );
          if (eventId != null) continue;
        }
        sent = false;
        continue;
      }
      try {
        final eventId = await _trackSend(
          room.id,
          (txid) => _sendPiece(room, piece, txid: txid),
          txid: txid,
        );
        if (eventId == null) sent = false;
      } on Object {
        if (await _knownSend(room, txid) == null) {
          _forgetSend(txid);
          rethrow;
        }
        sent = false;
      }
    }
    return sent;
  }

  /// The [sendBefore]s under way, by id.
  final Map<String, Future<bool?>> _timely = {};

  @override
  Future<bool?> sendBefore(
    String chatId,
    String body, {
    required String id,
    required DateTime until,
  }) => _timely[id] ??=
      _answerUnlessClosed(
        _sendBefore(chatId, body, id: id, until: until),
      ).whenComplete(() {
        // Not returned: it would wait for itself.
        unawaited(_timely.remove(id));
      });

  /// What [work] says, or null when the repository was closed and the answer
  /// is no: then nobody has listened to the end.
  Future<bool?> _answerUnlessClosed(Future<bool> work) async {
    try {
      final out = await work;
      return out || !_disposed ? out : null;
    } on Object {
      if (_disposed) return null;
      rethrow;
    }
  }

  Future<bool> _sendBefore(
    String chatId,
    String body, {
    required String id,
    required DateTime until,
  }) async {
    final source = _sendSource(chatId);
    if (source.network == ChatNetwork.sms) {
      return DateTime.now().isBefore(until) &&
          await _requireSms().sendConfirmed(source.roomId, body);
    }
    final room = _roomFor(source);
    for (final (i, piece) in _piecesFor(source.network, body).indexed) {
      final txid = i == 0 ? id : '$id.$i';
      String? eventId;
      try {
        // Not through [_trackSend]: what it writes down is sent again at any
        // later time.
        eventId = await sendUntil(
          _client,
          txid,
          until,
          () => _sendPiece(room, piece, txid: txid),
        );
      } on Object catch (error) {
        debugPrint('weft: timely send failed (${error.runtimeType})');
      }
      if (eventId == null) {
        await _awaitAnswer(room, txid);
        if (_disposed || !await _takeBack(room, txid)) return false;
      }
    }
    return true;
  }

  @override
  Future<bool?> settleSend(
    String chatId,
    String body, {
    required String id,
    required DateTime since,
  }) =>
      _timely[id] ??
      _answerUnlessClosed(_settleSend(chatId, body, id: id, since: since));

  Future<bool> _settleSend(
    String chatId,
    String body, {
    required String id,
    required DateTime since,
  }) async {
    var out = false;
    for (final leg in _chatById[chatId]?.sources ?? const <ChatSource>[]) {
      if (leg.network == ChatNetwork.sms) {
        // An SMS has no name to find it by.
        out =
            await _requireSms().sentLately(leg.roomId, body, since: since) ||
            out;
        continue;
      }
      final room = _client.getRoomById(leg.roomId);
      final known = room == null ? null : await _knownSend(room, id);
      if (room == null || known == null) continue;
      if (!known.status.isSent) {
        // It may have arrived without the answer: the next sync says so.
        try {
          await _client.firstSyncReceived?.timeout(const Duration(seconds: 8));
        } on Object {
          // Without a connection it cannot be known.
        }
        if (_disposed) return out;
      }
      var all = true;
      for (final i in _piecesFor(leg.network, body).indexed.map((p) => p.$1)) {
        if (!await _takeBack(room, i == 0 ? id : '$id.$i')) all = false;
      }
      out = out || all;
    }
    return out;
  }

  /// How long [sendBefore] waits for a sync to say whether a message without
  /// an answer arrived: longer than one the server has nothing to tell in.
  @visibleForTesting
  static Duration answerPatience = const Duration(seconds: 75);

  /// Waits until the message sent as [txid] is known to be out, or a sync
  /// asked for from now on came back without it. The server may have taken it
  /// and only the answer got lost.
  Future<void> _awaitAnswer(sdk.Room room, String txid) async {
    if ((await _knownSend(room, txid))?.status.isSent ?? false) return;
    var asked = false;
    final over = Completer<void>();
    // Not [sdk.Client.onSync]: what came is not in the database then.
    final syncs = _client.onSyncStatus.stream.listen((update) async {
      switch (update.status) {
        case sdk.SyncStatus.waitingForResponse:
          asked = true;
        case sdk.SyncStatus.error:
          asked = false;
        case sdk.SyncStatus.finished:
          final last = asked;
          final out = (await _knownSend(room, txid))?.status.isSent ?? false;
          if ((out || last) && !over.isCompleted) over.complete();
        case _:
      }
    });
    try {
      await over.future.timeout(answerPatience, onTimeout: () {});
    } finally {
      await syncs.cancel();
    }
  }

  /// Removes the message sent as [txid] unless it is out, which is the
  /// answer.
  Future<bool> _takeBack(sdk.Room room, String txid) async {
    try {
      final known = await _knownSend(room, txid);
      if (known == null) return false;
      if (known.status.isSent) return true;
      await known.cancelSend();
      _scheduleRebuild();
    } on Object catch (error) {
      debugPrint('weft: could not take a send back (${error.runtimeType})');
    }
    return false;
  }

  /// The message sent as [txid], in whatever state it is, from this device's
  /// own database.
  Future<sdk.Event?> _knownSend(sdk.Room room, String txid) async {
    final waiting = await _client.database.getEventById(txid, room);
    if (waiting != null) return waiting;
    // Once it is out it is kept under the server's id.
    final recent = await _client.database.getEventList(room, limit: 200);
    for (final event in recent) {
      if (event.transactionId == txid) return event;
    }
    return null;
  }

  @override
  Future<void> markReadUpTo(String roomId, String eventId) async {
    final chat = chatForRoom(roomId);
    if (chat != null && _staysUnreadOnWire(chat)) return;
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('Room $roomId is not here');
    final tellSender =
        _settings?.getBool(WeftSettings.sendReadReceipts, fallback: true) ??
        true;
    await room.setReadMarker(eventId, mRead: eventId, public: tellSender);
  }

  @override
  Future<void> sendFormatted(
    String chatId,
    FormattedText text, {
    ChatNetwork? via,
  }) async {
    final source = _sendSource(chatId, via: via);
    // A network that would cut the message in pieces cannot keep one
    // formatted body across them; the plain send splits it as it always has.
    if (source.network == ChatNetwork.sms ||
        _piecesFor(source.network, text.body).length > 1) {
      await send(chatId, text.body, via: via);
      return;
    }
    final room = _roomFor(source);
    await _trackSend(
      room.id,
      (txid) => room.sendEvent(text.toContent(), txid: txid),
    );
  }

  /// [Room.sendTextEvent], except that a link to a Matrix user becomes a
  /// mention of them: a pill named as the room knows them, and an entry in
  /// `m.mentions`, which is what a bridge turns into the network's own
  /// mention. This is how a message written by an AI tool over MCP — which
  /// can only write text — mentions someone.
  Future<String?> _sendText(
    sdk.Room room,
    String body, {
    String? txid,
    sdk.Event? inReplyTo,
    String? editEventId,
    String? threadRootEventId,
    String? threadLastEventId,
    Map<String, Object?> extra = const {},
  }) async {
    // The plain send, with [extra]'s keys beside the words when there are any.
    Future<String?> plain() => extra.isEmpty
        ? room.sendTextEvent(
            body,
            txid: txid,
            inReplyTo: inReplyTo,
            editEventId: editEventId,
            threadRootEventId: threadRootEventId,
            threadLastEventId: threadLastEventId,
          )
        : sendTextWithContent(
            room,
            body,
            extra,
            txid: txid,
            inReplyTo: inReplyTo,
            editEventId: editEventId,
            threadRootEventId: threadRootEventId,
            threadLastEventId: threadLastEventId,
          );
    // A spoiler has to keep its words out of `body`, which `sendTextEvent`
    // fills with the markdown as typed; so a message with one is built here.
    Future<String?> send(Map<String, Object?> content) => room.sendEvent(
      {...withSpoilerFallback(content), ...extra},
      txid: txid,
      inReplyTo: inReplyTo,
      editEventId: editEventId,
      threadRootEventId: threadRootEventId,
      threadLastEventId: threadLastEventId,
    );
    final spoilered = mayHaveSpoiler(body);
    final ids = linkedUserIds(body);
    if (ids.isEmpty) {
      return spoilered
          ? send(textEventContent(room, body, const {}, inReplyTo: inReplyTo))
          : plain();
    }
    // Members are lazy-loaded; ask for the ones named so the pill carries
    // their name in this room rather than whatever the link was labelled.
    final names = <String, String>{};
    for (final id in ids) {
      final user = await room.requestUser(id, ignoreErrors: true);
      final name = user?.displayName?.trim();
      if (name != null && name.isNotEmpty) names[id] = name;
    }
    final content = mentionTextContent(
      body,
      displayNameFor: (id) => names[id],
      getMention: room.getMention,
      ownUserId: _client.userID,
      replyTo: inReplyTo?.senderId,
      convertLinebreaks: _client.convertLinebreaksInFormatting,
      enableLatex: _client.enableLatexMarkdown,
    );
    if (content == null) {
      return spoilered
          ? send(textEventContent(room, body, const {}, inReplyTo: inReplyTo))
          : plain();
    }
    return send(content);
  }

  @override
  bool sendsEncrypted(String chatId, {ChatNetwork? via}) {
    final source = _sendSource(chatId, via: via);
    if (source.network == ChatNetwork.sms) return false;
    return _client.getRoomById(source.roomId)?.encrypted ?? false;
  }

  /// One text event, with [linkPreview]'s entries under
  /// [bridgeLinkPreviewsKey] when there is a decision to carry.
  ///
  /// Null sends through [_sendText] exactly as before, so a
  /// message nobody decided a preview for is byte-for-byte what it always was.
  Future<String?> _sendPiece(
    sdk.Room room,
    String piece, {
    String? txid,
    OutgoingLinkPreview? linkPreview,
    sdk.Event? inReplyTo,
    String? editEventId,
    String? threadRootEventId,
    String? threadLastEventId,
  }) async {
    final entries = linkPreview == null
        ? null
        : await outgoingLinkPreviewEntries(
            _client,
            linkPreview,
            encrypted: room.encrypted,
          );
    return _sendText(
      room,
      piece,
      txid: txid,
      inReplyTo: inReplyTo,
      editEventId: editEventId,
      threadRootEventId: threadRootEventId,
      threadLastEventId: threadLastEventId,
      extra: entries == null ? const {} : {bridgeLinkPreviewsKey: entries},
    );
  }

  /// [body] as the messages [network] can carry: itself, unless the network
  /// caps a message's length and this one is over it.
  List<String> _piecesFor(ChatNetwork network, String body) {
    final limit = textLimitFor(network);
    return limit == null ? [body] : splitForLimit(body, limit);
  }

  @override
  Future<String?> sendAutoReply(
    String chatId,
    String body, {
    ChatNetwork? via,
  }) async {
    final chat = _chatById[chatId];
    if (chat == null) {
      throw ArgumentError.value(chatId, 'chatId', 'Unknown chat');
    }
    // Beneath the engine's own guard, not instead of it. A machine-written
    // answer to a stranger tells them the handle is live, is read, and is worth
    // trying again — and this is the last place that can still be refused.
    if (chat.isPendingRequest) {
      throw StateError('Auto-reply refuses to answer a pending request');
    }

    // Which legs were unread *before* the send. Recorded rather than assumed,
    // because auto-reply must not invent a badge: a conversation the user has
    // open and caught up on stays caught up. `_unreadCountFor` is the same
    // function the inbox row reads, so this cannot disagree with what is on
    // screen.
    final unreadBefore = <String, bool>{};
    for (final source in chat.sources) {
      if (source.network == ChatNetwork.sms) continue;
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      unreadBefore[room.id] = _unreadCountFor(room, room.lastEvent) > 0;
    }

    final target = _sendSource(chatId, via: via);
    String? eventId;
    if (target.network == ChatNetwork.sms) {
      // No custom keys on a text message, and none needed: `_ingest` leaves an
      // existing thread's unread count alone for an outgoing message, so the
      // SMS leg keeps its badge without anything being re-asserted.
      await _requireSms().send(target.roomId, body);
    } else {
      eventId = await _roomFor(target).sendEvent({
        'msgtype': sdk.MessageTypes.Text,
        'body': body,
        kAutoReplyKey: true,
      });
    }

    await _restoreUnread(unreadBefore);
    _scheduleRebuild();
    return eventId;
  }

  /// Puts back the unread flag on every leg that had one before an auto-reply.
  ///
  /// This is the crux of the feature, and it is not about receipts. Nothing in
  /// [sendAutoReply] writes one — the problem is that `isReadLocally` treats
  /// *the user's own newest event* as proof they have read the room, which is
  /// right for a message they typed and wrong for one their model sent. The
  /// MSC2867 flag is checked before that clause in [_unreadCountFor], so
  /// setting it is what survives the send.
  ///
  /// It is also the multi-device half. `markUnread` writes room account data,
  /// which syncs, so a reply sent from the phone leaves the laptop's badge
  /// standing too — a purely local variable could not do that.
  ///
  /// Per leg and non-fatal: one room refusing the flag must not abandon the
  /// others, and a failure here is a badge that cleared, not a message lost.
  Future<void> _restoreUnread(Map<String, bool> unreadBefore) async {
    for (final entry in unreadBefore.entries) {
      if (!entry.value) continue;
      final room = _client.getRoomById(entry.key);
      if (room == null) continue;
      // The optimistic marker from an earlier visit would zero the badge back
      // out on the next rebuild. `markUnread` does the same for the same
      // reason.
      _readUpTo.remove(room.id);
      if (room.markedUnread) continue;
      try {
        await room.markUnread(true);
      } on Object catch (error) {
        debugPrint('weft: auto-reply could not keep ${room.id} unread: $error');
      }
    }
  }

  @override
  Future<void> sendCalendarInvite(
    String chatId, {
    required String title,
    required DateTime start,
    DateTime? end,
    ChatNetwork? via,
  }) async {
    final target = _sendSource(chatId, via: via);
    final when = start.toUtc();
    final until = (end ?? start.add(const Duration(hours: 1))).toUtc();
    final readable = bridgedCalendarInviteLine(title, start, end: until);
    if (target.network == ChatNetwork.sms) {
      // A text message has no room for more, and the line says it all.
      await _requireSms().send(target.roomId, readable);
      return;
    }
    final room = _roomFor(target);
    final calendarBlock = {
      'uid': _newInviteUid(),
      'title': title,
      'start': when.toIso8601String(),
      'end': until.toIso8601String(),
    };

    final route = calendarFileRouteOf(target.network);
    final file = route == CalendarFileRoute.captioned
        ? await _calendarFiles.fileContent(
            room,
            calendarBlock,
            caption: readable,
          )
        : null;
    final eventId = await room.sendEvent({
      // Without a file, the text: the custom key carries everything a Sennit
      // peer needs and the body carries it for everyone else.
      ...file ?? {'msgtype': sdk.MessageTypes.Text, 'body': readable},
      kCalendarInviteKey: calendarBlock,
    });
    if (route == CalendarFileRoute.after && eventId != null) {
      await _calendarFiles.sendCompanion(room, eventId, calendarBlock);
    }
  }

  /// A uid that says nothing: it travels in the file other people get.
  static String _newInviteUid() {
    final random = math.Random.secure();
    final hex = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return 'weft-$hex@weft.bostrot.com';
  }

  late final CalendarFileSender _calendarFiles = CalendarFileSender(
    _client,
    _transport.preparePayload,
  );

  @override
  Future<void> respondCalendarInvite(
    String roomId,
    String inviteEventId, {
    required CalendarReply reply,
    DateTime? proposedStart,
    String? bridgedText,
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('That conversation is gone');
    await room.sendEvent({
      'm.relates_to': {
        'rel_type': sdk.RelationshipTypes.reference,
        'event_id': inviteEventId,
      },
      'response': switch (reply) {
        CalendarReply.accepted => 'accept',
        CalendarReply.declined => 'decline',
        CalendarReply.reschedule => 'reschedule',
      },
      if (proposedStart != null)
        'proposed_start': proposedStart.toUtc().toIso8601String(),
    }, type: kCalendarResponseType);

    // Answering an invite that arrived through a bridge: the custom response
    // event above never crosses back over, so the other side would see
    // nothing at all. Say it in words too — that's the only channel the
    // bridge carries.
    final inviteEvent = await room.getEventById(inviteEventId);
    if (inviteEvent != null &&
        inviteEvent.content[kCalendarInviteKey] is! Map) {
      if (bridgedText != null) {
        await room.sendTextEvent(bridgedText);
        return;
      }
      final line = switch (reply) {
        CalendarReply.accepted => '✅ Accepted: ${inviteEvent.text}',
        CalendarReply.declined => '❌ Declined: ${inviteEvent.text}',
        CalendarReply.reschedule =>
          proposedStart == null
              ? '🔄 Asking for another time: ${inviteEvent.text}'
              : '🔄 Proposing ${bridgedCalendarTime(proposedStart)} '
                    'instead: ${inviteEvent.text}',
      };
      await room.sendTextEvent(line);
    }
  }

  @override
  Future<void> editCalendarInvite(
    String roomId,
    String inviteEventId, {
    required String title,
    required DateTime start,
    DateTime? end,
    bool cancelled = false,
    String? bridgedText,
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('That conversation is gone');

    final original = await room.getEventById(inviteEventId);
    final oldBlock = original?.content[kCalendarInviteKey];
    final when = start.toUtc();
    final until = (end ?? start.add(const Duration(hours: 1))).toUtc();
    final calendarBlock = {
      // The uid survives the move — it is the same appointment at a new time,
      // which is what lets a device calendar update instead of duplicating.
      'uid': oldBlock is Map
          ? (oldBlock['uid'] ?? 'weft-$inviteEventId')
          : 'weft-$inviteEventId',
      'title': title,
      'start': when.toIso8601String(),
      'end': until.toIso8601String(),
      if (cancelled) 'cancelled': true,
    };
    final line = bridgedCalendarInviteLine(title, start, end: until);
    // A cancellation keeps the line, led by its mark, so a Sennit across a
    // bridge still knows which invitation it was.
    final readable = !cancelled
        ? line
        : bridgedText ?? '$kBridgedCancelledMark Cancelled: $line';

    // The updated file takes the old one's place in a calendar when it has
    // the same uid and a higher SEQUENCE. The seconds since the invitation
    // went out only ever grow, on whichever device the user changes it.
    final network = _networkOf(room);
    final hasUid = oldBlock is Map && oldBlock['uid'] is String;
    final sequence = original == null
        ? 1
        : math.max(
            1,
            clock.now().difference(original.originServerTs).inSeconds,
          );
    // Matrix clients replace the file with the message. A bridge edits the
    // words only, so on a network the new file is a message of its own.
    final file =
        hasUid &&
            network == ChatNetwork.matrix &&
            original?.content['msgtype'] == sdk.MessageTypes.File
        ? await _calendarFiles.fileContent(
            room,
            calendarBlock,
            caption: readable,
            sequence: sequence,
          )
        : null;

    // A standard m.replace: Weft peers re-read the block from the newest
    // version, everyone else — bridges included — shows an edited message.
    await room.sendEvent({
      'msgtype': sdk.MessageTypes.Text,
      'body': '* $readable',
      kCalendarInviteKey: calendarBlock,
      'm.new_content': {
        ...file ?? {'msgtype': sdk.MessageTypes.Text, 'body': readable},
        kCalendarInviteKey: calendarBlock,
      },
      'm.relates_to': {
        'rel_type': sdk.RelationshipTypes.edit,
        'event_id': inviteEventId,
      },
    });
    final route = calendarFileRouteOf(network);
    if (hasUid &&
        network != ChatNetwork.matrix &&
        route != CalendarFileRoute.none) {
      await _calendarFiles.sendCompanion(
        room,
        inviteEventId,
        calendarBlock,
        // Says what changed where the network no longer lets a message be
        // edited.
        caption: route == CalendarFileRoute.captioned ? readable : null,
        sequence: sequence,
      );
    }
  }

  @override
  Stream<CalendarInvite> watchCalendarInvites() => _session
      .client
      .onTimelineEvent
      .stream
      .map(calendarInviteUpdateFrom)
      .where((invite) => invite != null)
      .cast<CalendarInvite>();

  @override
  Future<String?> createDirectChat(String matrixUserId) async {
    final roomId = await _client.startDirectChat(matrixUserId.trim());
    // The room reached the inbox before `m.direct` named it.
    _peerCache.remove(roomId);
    _rebuild();
    return chatForRoom(roomId)?.id ?? roomId;
  }

  @override
  Future<String> openNoteToSelf({required String name}) async {
    final roomId = await _notes.open(name: name);
    _rebuild();
    return chatForRoom(roomId)?.id ?? roomId;
  }

  @override
  Future<List<String>> ownNames() async {
    final own = _client.userID;
    if (own == null) return const [];
    String? name;
    try {
      name = (await _client.getProfileFromUserId(own)).displayName;
    } on Object catch (error) {
      debugPrint('weft: own name unknown: ${error.runtimeType}');
    }
    return [?name, own.split(':').first.replaceFirst('@', '')];
  }

  @override
  Chat? chatForRoomLink(String roomIdOrAlias) {
    final id = roomIdOrAlias.trim();
    if (id.startsWith('!')) return chatForRoom(id);
    for (final room in _client.rooms) {
      if (room.membership != sdk.Membership.join) continue;
      if (room.canonicalAlias == id || _altAliases(room).contains(id)) {
        return chatForRoom(room.id);
      }
    }
    return null;
  }

  static List<String> _altAliases(sdk.Room room) {
    final alt = room
        .getState(sdk.EventTypes.RoomCanonicalAlias)
        ?.content
        .tryGetList<String>('alt_aliases');
    return alt ?? const [];
  }

  @override
  Future<String> joinRoom(
    String roomIdOrAlias, {
    List<String> via = const [],
  }) async {
    final id = roomIdOrAlias.trim();
    // A room id names no server; without a hint, the one in its id is the
    // likeliest to be in the room.
    final servers = [
      ...via,
      if (via.isEmpty && id.contains(':')) id.substring(id.indexOf(':') + 1),
    ];
    final roomId = await _client.joinRoom(
      id,
      via: servers.isEmpty ? null : servers,
    );
    if (_client.getRoomById(roomId)?.membership != sdk.Membership.join) {
      await _client
          .waitForRoomInSync(roomId, join: true)
          .timeout(const Duration(seconds: 30));
    }
    _rebuild();
    return chatForRoom(roomId)?.id ?? roomId;
  }

  @override
  Future<String?> createGroupChat(
    String name,
    List<String> inviteMatrixIds,
  ) async {
    final roomId = await _client.createGroupChat(
      groupName: name,
      invite: inviteMatrixIds,
      preset: sdk.CreateRoomPreset.privateChat,
      enableEncryption: true,
    );
    _rebuild();
    return chatForRoom(roomId)?.id ?? roomId;
  }

  @override
  Future<bool> startBridgeChat(ChatNetwork network, String identifier) async {
    for (final chatId in serviceChatIds) {
      final room = _client.getRoomById(chatId);
      if (room == null) continue;
      final bot = _bridgeBotOf(room);
      if (bot == null || networkFromBridgeBotId(bot) != network) continue;
      // bridgev2's own verb; the portal room arrives by sync once the bridge
      // has resolved the identifier.
      await room.sendTextEvent('start-chat ${identifier.trim()}');
      return true;
    }
    return false;
  }

  @override
  List<String> typingIn(String chatId) {
    final chat = _chatById[chatId];
    if (chat == null) return const [];
    // By person: a merged contact types with one account and is relayed under
    // another.
    final names = <String, String>{};
    for (final source in chat.sources) {
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      for (final user in room.typingUsers) {
        if (user.id == _client.userID) continue;
        // The bridge bot "typing" is plumbing, not a person composing.
        if (networkFromBridgeBotId(user.id) != ChatNetwork.unknown &&
            _botCache[room.id] == user.id) {
          continue;
        }
        names[_identityOf(user.id)] = memberName(
          user,
          source.network,
          personFor,
        );
      }
    }
    return names.values.toList();
  }

  /// Each room's member list as last fetched, so reopening a group's info
  /// does not ask for a few thousand member events again.
  final Map<String, List<ChatMember>> _members = {};

  @override
  Future<List<ChatMember>> membersOf(
    String chatId, {
    bool refresh = false,
  }) async {
    final chat = _chatById[chatId];
    if (chat == null) return const [];
    final members = <ChatMember>[];
    for (final source in chat.sources) {
      if (source.network == ChatNetwork.sms) continue;
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      final cached = refresh ? null : _members[room.id];
      members.addAll(
        _asPeople(
          cached ?? await _fetchMembers(room, source.network, refresh: refresh),
        ),
      );
    }
    return members..sort(ChatMember.compare);
  }

  /// One room's [members] with the merged contacts among them as the user
  /// knows them, each once.
  ///
  /// Folded only by a recorded merge. How many members the network counts
  /// stays on the row: in a bridged group a contact's own Matrix account is
  /// the same member as their stand-in, while two accounts of one kind are two
  /// members, as they are on the network itself.
  List<ChatMember> _asPeople(List<ChatMember> members) {
    if (_people.isEmpty) return members;
    final out = <ChatMember>[];
    final byContact = <String, List<ChatMember>>{};
    for (final member in members) {
      final person = member.isSelf ? null : personFor(member.userId);
      if (person == null) {
        out.add(member);
      } else {
        byContact.putIfAbsent(person.contactId, () => []).add(member);
      }
    }
    for (final MapEntry(key: contactId, value: accounts) in byContact.entries) {
      final person = _people[contactId]!;
      final standIns = accounts.where(
        (m) =>
            m.network != ChatNetwork.matrix &&
            networkFromUserId(m.userId) == m.network,
      );
      final first = standIns.firstOrNull ?? accounts.first;
      out.add(
        ChatMember(
          userId: first.userId,
          roomId: first.roomId,
          network: first.network,
          displayName: person.name,
          avatarUrl:
              person.avatarUrl ??
              accounts.map((m) => m.avatarUrl).nonNulls.firstOrNull,
          isAdmin: accounts.any((m) => m.isAdmin),
          invited: accounts.every((m) => m.invited),
          memberCount: standIns.isEmpty ? accounts.length : standIns.length,
          otherUserIds: [
            for (final account in accounts)
              if (account.userId != first.userId) account.userId,
          ],
        ),
      );
    }
    return out;
  }

  /// The Matrix accounts in a bridged [room] that are there next to their
  /// owner's stand-in, by that stand-in: one member of the group, twice in the
  /// room. Read from the member events at hand, so it can miss one in a group
  /// whose members have not been loaded.
  Map<String, String> _doublesIn(sdk.Room room) {
    final network = _networkOf(room);
    if (network == ChatNetwork.matrix || _people.isEmpty) return const {};
    final states = room.states[sdk.EventTypes.RoomMember];
    if (states == null) return const {};
    final key = (_peopleRevision, states.length);
    if (_doubles[room.id] case (final at, final known) when at == key) {
      return known;
    }
    final standIns = <String, String>{};
    final accounts = <(String, String)>[];
    for (final MapEntry(key: userId, value: event) in states.entries) {
      if (event.content['membership'] != 'join') continue;
      final contactId = personFor(userId)?.contactId;
      if (contactId == null) continue;
      if (networkFromUserId(userId) == network) {
        standIns[contactId] = userId;
      } else {
        accounts.add((userId, contactId));
      }
    }
    final found = {
      for (final (userId, contactId) in accounts) userId: ?standIns[contactId],
    };
    _doubles[room.id] = (key, found);
    return found;
  }

  final Map<String, ((int, int), Map<String, String>)> _doubles = {};

  Future<List<ChatMember>> _fetchMembers(
    sdk.Room room,
    ChatNetwork network, {
    bool refresh = false,
  }) async {
    final List<sdk.User> users;
    try {
      // Kept in memory for a group of everyday size, which is also what lets
      // the timeline name senders whose member events had not synced. A big
      // public room is left to the cache here rather than the SDK's state.
      users = await room.requestParticipants(
        const [sdk.Membership.join, sdk.Membership.invite],
        true,
        (room.summary.mJoinedMemberCount ?? 0) <= 500,
        // A list that looks complete is still asked for again on a refresh:
        // the counts match after one person left and another joined.
        refresh,
      );
    } on Object catch (error) {
      debugPrint('weft: member list of ${room.id} failed: $error');
      return [
        for (final user in room.getParticipants(const [
          sdk.Membership.join,
          sdk.Membership.invite,
        ]))
          ?_memberOf(room, network, user),
      ];
    }
    _lookIntoAccounts(room, users);
    return _members[room.id] = [
      for (final user in users)
        ?_memberOf(room, network, _named[user.id]?.call(room) ?? user),
    ];
  }

  /// [user] as a list shows them, or null for the bridge's bot: plumbing,
  /// not a person in the group.
  ChatMember? _memberOf(sdk.Room room, ChatNetwork network, sdk.User user) {
    final bot = _bridgeBotOf(room);
    if (user.id == bot) return null;
    final self = user.id == _client.userID;
    // A Matrix user in a bridged group is the user's relay or another Matrix
    // account, and is named as one.
    final ghostNetwork = self || networkFromUserId(user.id) == network
        ? network
        : ChatNetwork.matrix;
    return ChatMember(
      userId: user.id,
      roomId: room.id,
      network: network,
      displayName: ghostDisplayName(user, ghostNetwork),
      avatarUrl: _thumbnail(user.avatarUrl?.toString()),
      isAdmin:
          room.getPowerLevelByUserId(user.id).level >=
          sdk.PowerLevel.defaultModeratorLevel,
      isSelf: self,
      invited: user.membership == sdk.Membership.invite,
    );
  }

  // ------------------------------------------- Matrix accounts in a bridge's
  // groups

  /// How many member events of each bridged group have been looked through for
  /// accounts nobody has a name for.
  final Map<String, int> _lookedInto = {};

  /// The accounts already looked for, by group.
  final Map<String, Set<String>> _accountsAsked = {};

  /// Whose stand-in each account replaced, by group.
  final Map<String, Map<String, StandIn>> _swaps = {};
  int _swapLookups = 0;

  /// Accounts whose profile says more than their group's member entry does,
  /// as the member they should have been.
  final Map<String, sdk.User Function(sdk.Room room)> _named = {};
  final Set<String> _namesAsked = {};

  void _lookIntoNewAccounts(sdk.Room room) {
    final states = room.states[sdk.EventTypes.RoomMember];
    if (states == null || _lookedInto[room.id] == states.length) return;
    if (_networkOf(room) == ChatNetwork.matrix) return;
    _lookedInto[room.id] = states.length;
    _lookIntoAccounts(room, [
      for (final id in states.keys) _memberIn(room, id),
    ]);
  }

  sdk.User _memberIn(sdk.Room room, String userId) =>
      room.unsafeGetUserFromMemoryOrFallback(userId);

  /// Finds out who the Matrix accounts among the [users] of a bridged [room]
  /// are, for those that are no merged contact: once their owner connects the
  /// network on the same server, an account is in the group in place of the
  /// stand-in the user knows them by.
  void _lookIntoAccounts(sdk.Room room, List<sdk.User> users) {
    final network = _networkOf(room);
    // Before the first sync is over, a merged contact can look like nobody.
    if (network == ChatNetwork.matrix || receivingFirstSync) return;
    final bot = _bridgeBotOf(room);
    final asked = _accountsAsked.putIfAbsent(room.id, () => {});
    final accounts = <String>{
      for (final user in users)
        if (user.membership == sdk.Membership.join &&
            user.id != bot &&
            user.id != _client.userID &&
            networkFromUserId(user.id) == ChatNetwork.matrix &&
            networkFromBridgeBotId(user.id) == ChatNetwork.unknown &&
            personFor(user.id) == null &&
            asked.add(user.id))
          user.id,
    };
    if (accounts.isEmpty) return;
    for (final user in users) {
      if (accounts.contains(user.id)) _lookUpName(room, user);
    }
    // Only the user's own bridge knows whose account is whose.
    if (bot == null ||
        !network.allowsAutoMerge ||
        !isBridgeAccount(bot, network, ownId: _client.userID) ||
        !_bridgeWroteIn(room, network)) {
      return;
    }

    _swapLookups++;
    _profileLane.add(() async {
      try {
        _swaps[room.id] = {
          ...?_swaps[room.id],
          ...standInSwaps(
            await _memberHistory(room, accounts),
            bot: bot,
            network: network,
          ),
        };
      } on Object catch (error) {
        debugPrint('weft: reading who joined failed: ${error.runtimeType}');
        // Asked again with the next sync.
        asked.removeAll(accounts);
        _lookedInto.remove(room.id);
      } finally {
        // Judged once every group has answered: two groups that disagree
        // about an account say nothing about it.
        if (--_swapLookups == 0) _applySwaps();
      }
    });
  }

  /// [room]'s membership events, newest first, back to before each of
  /// [accounts] was asked to join.
  Future<List<sdk.MatrixEvent>> _memberHistory(
    sdk.Room room,
    Set<String> accounts,
  ) async {
    const pages = 5;
    final events = <sdk.MatrixEvent>[];
    final wanted = {...accounts};
    // Past the last invite by more than one exchange takes: a second account
    // in it would make the first one's stand-in uncertain.
    DateTime? enough;
    String? from;
    for (var page = 0; page < pages; page++) {
      final answer = await _client.getRoomEvents(
        room.id,
        sdk.Direction.b,
        from: from,
        limit: 100,
        filter: jsonEncode({
          'types': [sdk.EventTypes.RoomMember],
        }),
      );
      for (final event in answer.chunk) {
        events.add(event);
        if (event.content['membership'] == 'invite' &&
            wanted.remove(event.stateKey) &&
            wanted.isEmpty) {
          enough = event.originServerTs.subtract(standInExchange);
        }
      }
      from = answer.end;
      if (from == null || answer.chunk.isEmpty) return events;
      if (enough != null && answer.chunk.last.originServerTs.isBefore(enough)) {
        return events;
      }
    }
    // Where the reading stopped may be in the middle of an exchange.
    final last = events.last.originServerTs.add(standInExchange);
    return [
      for (final event in events)
        if (event.originServerTs.isAfter(last)) event,
    ];
  }

  /// Records what the groups said about whose account is whose, as merges
  /// like any other: kept, synced, and undone by separating them.
  void _applySwaps() {
    final standIns = <String, Map<String, (StandIn, ChatNetwork)>>{};
    final accounts = <String, Set<String>>{};
    for (final MapEntry(key: roomId, value: swaps) in _swaps.entries) {
      final room = _client.getRoomById(roomId);
      if (room == null) continue;
      for (final MapEntry(key: account, value: standIn) in swaps.entries) {
        // One stand-in per network: an account can be connected to several.
        (standIns[account] ??= {})[standIn.userId] = (
          standIn,
          _networkOf(room),
        );
        (accounts[standIn.userId] ??= {}).add(account);
      }
    }
    var merged = false;
    for (final MapEntry(key: account, value: found) in standIns.entries) {
      final networks = {for (final (_, network) in found.values) network};
      if (networks.length != found.length) continue;
      for (final (standIn, network) in found.values) {
        if (accounts[standIn.userId]!.length > 1) continue;
        merged |= _join(account, standIn, network);
      }
    }
    if (!merged) return;
    _invalidateTimelines();
    _persistGraph();
    _rebuild();
  }

  /// Joins [account] to the contact [standIn] belongs to, unless the user has
  /// said otherwise. Answers whether that changed anything.
  bool _join(String account, StandIn standIn, ChatNetwork network) {
    if (!isBridgeAccount(
      standIn.userId,
      network,
      ownId: _client.userID,
      bot: false,
    )) {
      return false;
    }
    final has = _graph.contactIdForUser(account);
    final gets = _graph.contactIdForUser(standIn.userId);
    if (has != null && has == gets) return false;
    final mine = {
      account,
      if (has != null)
        for (final handle in _graph.handlesInContact(has)) handle.id,
    };
    final theirs = {
      standIn.userId,
      if (gets != null)
        for (final handle in _graph.handlesInContact(gets)) handle.id,
    };
    // Two merged contacts are the user's own doing.
    if (mine.length > 1 && theirs.length > 1) return false;
    for (final decision in _graph.decisions) {
      if (!decision.isRejectedByUser) continue;
      final ids = decision.pair.split('|');
      if (ids.any(mine.contains) && ids.any(theirs.contains)) return false;
    }
    _knowAccount(account);
    if (_graph.handleFor(standIn.userId) == null) {
      _addHandle(
        NetworkHandle(
          id: standIn.userId,
          network: network,
          remoteId: _remoteIdFor(standIn.userId, network),
          matrixUserId: standIn.userId,
          displayName: switch (standIn.name?.trim()) {
            final name? when name.isNotEmpty => stripNetworkTag(name),
            _ => null,
          },
          avatarUrl: _thumbnail(standIn.avatarUrl),
          phoneE164: _phoneOf(standIn.userId, network),
        ),
      );
    }
    _graph.merge(standIn.userId, account, source: MergeDecisionSource.bridge);
    return true;
  }

  /// Puts [userId], known only from a group, into the identity graph so it can
  /// be part of a contact.
  void _knowAccount(String userId) {
    if (_graph.handleFor(userId) != null || !_isMatrixId(userId)) return;
    for (final room in _client.rooms) {
      final member = room.getState(sdk.EventTypes.RoomMember, userId);
      if (member == null) continue;
      final user = _memberIn(room, userId);
      _addHandle(
        _accountHandle(
          userId,
          name: user.displayName,
          avatarUrl: _thumbnail(user.avatarUrl?.toString()),
        ),
      );
      return;
    }
    _addHandle(_accountHandle(userId));
  }

  static bool _isMatrixId(String id) => id.startsWith('@') && id.contains(':');

  static NetworkHandle _accountHandle(
    String userId, {
    String? name,
    String? avatarUrl,
  }) {
    final network = networkFromUserId(userId);
    return NetworkHandle(
      id: userId,
      network: network,
      remoteId: _remoteIdFor(userId, network),
      matrixUserId: userId,
      displayName: name == null ? null : stripNetworkTag(name),
      avatarUrl: avatarUrl,
    );
  }

  void _addHandle(NetworkHandle handle) {
    _graph.upsertHandle(handle);
    _persistHandle(handle);
  }

  /// Asks for the profile of a member whose entry in the group has no name but
  /// the account's own, and names them after it.
  void _lookUpName(sdk.Room room, sdk.User user) {
    final name = user.displayName?.trim() ?? '';
    if (name.isNotEmpty && !isAccountName(user.id, name)) return;
    if (_named[user.id] case final named?) {
      _rename(room, named);
      return;
    }
    if (!_namesAsked.add(user.id)) return;
    _profileLane.add(() async {
      final sdk.CachedProfileInformation profile;
      try {
        profile = await _client.getUserProfile(user.id);
      } on Object catch (error) {
        debugPrint('weft: profile fetch failed: ${error.runtimeType}');
        _namesAsked.remove(user.id);
        return;
      }
      final better = profile.displayname?.trim() ?? '';
      if (better.isEmpty || isAccountName(user.id, better)) return;
      final named = _named[user.id] = (room) => sdk.User(
        user.id,
        membership: sdk.Membership.join.name,
        displayName: better,
        avatarUrl: (user.avatarUrl ?? profile.avatarUrl)?.toString(),
        room: room,
      );
      for (final room in _client.rooms) {
        if (room.getState(sdk.EventTypes.RoomMember, user.id) != null &&
            _networkOf(room) != ChatNetwork.matrix) {
          _rename(room, named);
        }
      }
      _members.clear();
      // Messages already shown carry the old name.
      _peopleRevision++;
      _scheduleRebuild();
    });
  }

  void _rename(sdk.Room room, sdk.User Function(sdk.Room room) named) =>
      room.setState(named(room));

  @override
  Future<void> setTyping(String chatId, {required bool typing}) async {
    // The other half of the receipt rule. A typing notification is a stronger
    // signal than a read receipt — it says a person is at the keyboard, right
    // now, because of your message — and a user drafting a reply to a stranger
    // and thinking better of it would have told them everything.
    final chat = _chatById[chatId];
    if (chat?.isPendingRequest ?? false) return;
    // Nobody is there to see it.
    if (chat?.isNoteToSelf ?? false) return;

    final source = _sendSource(chatId);
    if (source.network == ChatNetwork.sms) return;
    final room = _client.getRoomById(source.roomId);
    // 25s server-side expiry: a lost "stopped" update clears itself.
    await room?.setTyping(typing, timeout: typing ? 25000 : null);
  }

  @override
  ({bool online, DateTime? lastActiveAt})? presenceFor(String chatId) {
    final chat = _chatById[chatId];
    if (chat == null || chat.isGroup) return null;
    final readings = <PresenceReading>[];
    for (final source in chat.sources) {
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      final peerId = _peerOf(room);
      if (peerId == null) continue;
      // The sync-fed cache, synchronously: this runs per app-bar build, and
      // the replacement API is a server round trip per call.
      // ignore: deprecated_member_use
      final cached = _client.presences[peerId];
      if (cached == null) {
        _restorePresence(peerId);
        continue;
      }
      readings.add((
        userId: peerId,
        online: cached.presence == sdk.PresenceType.online,
        currentlyActive: cached.currentlyActive == true,
        lastActiveAt: cached.lastActiveTimestamp,
      ));
    }
    return mergePresence(readings);
  }

  /// Users whose stored presence has been asked for since the app started.
  final Set<String> _presenceRestored = {};

  /// Puts back what the last run knew about [userId]'s presence.
  ///
  /// The SDK empties its presence cache on every start and a sync only sends
  /// presence that has *changed* since the last one — so anyone whose status
  /// was the same as when the app closed stayed blank until they next changed
  /// it. Its database has kept every presence it was sent; this reads it back
  /// once, from disk only, and redraws.
  void _restorePresence(String userId) {
    if (networkFromUserId(userId) != ChatNetwork.matrix) return;
    if (!_presenceRestored.add(userId)) return;
    unawaited(
      _client
          .fetchCurrentPresence(userId, fetchOnlyFromCached: true)
          .then((presence) {
            if (presence.lastActiveTimestamp != null ||
                presence.presence != sdk.PresenceType.offline) {
              _scheduleRebuild();
            }
          })
          .catchError((Object _) {}),
    );
  }

  @override
  List<({String roomId, String userId, String eventId, DateTime at})>
  peerReadUpTo(String chatId) {
    final chat = _chatById[chatId];
    if (chat == null) return const [];

    final bots = <String>{};
    final markers =
        <({String roomId, String userId, String eventId, DateTime at})>[];
    for (final source in chat.sources) {
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      final bot = _bridgeBotOf(room);
      if (bot != null) bots.add(bot);
      // Read with either account, the person has read it, once.
      final doubles = _doublesIn(room);

      // One entry per reader, not one per room. Bridge ghosts' receipts are
      // the real ones: mautrix forwards the remote network's read state as the
      // ghost user reading the room, so a WhatsApp contact's blue tick arrives
      // here as `@whatsapp_49151…` having read the event.
      //
      // The bridge *bot* is skipped. It is a member of every bridged room and
      // its receipt is plumbing rather than a person having looked at
      // anything — counted, it would satisfy a two-person group on its own.
      //
      // A reader whose client keeps threads apart receipts the room's own
      // timeline as the "main" thread rather than unthreaded, and the SDK files
      // that separately. It is the same fact about the same messages — the ones
      // not in a thread, which are the ones a "Seen" line is drawn under in the
      // room — so both count.
      for (final receipts in [
        room.receiptState.global.otherUsers,
        ?room.receiptState.mainThread?.otherUsers,
      ]) {
        for (final entry in receipts.entries) {
          if (entry.key == bot) continue;
          markers.add((
            roomId: source.roomId,
            userId: doubles[entry.key] ?? entry.key,
            eventId: entry.value.eventId,
            at: DateTime.fromMillisecondsSinceEpoch(entry.value.ts),
          ));
        }
      }
    }
    return markers;
  }

  @override
  List<({String roomId, String eventId, DateTime at})> ownReadUpTo(
    String chatId,
  ) {
    final chat = _chatById[chatId];
    if (chat == null) return const [];

    final markers = <({String roomId, String eventId, DateTime at})>[];
    for (final source in chat.sources) {
      final room = _client.getRoomById(source.roomId);
      // `receiptState.global.latestOwnReceipt` is this account's `m.read` in
      // this room, wherever it was last moved from — including from another
      // device, which is the case that makes it worth reading at all.
      final own = room?.receiptState.global.latestOwnReceipt;
      if (own == null) continue;
      markers.add((
        roomId: source.roomId,
        eventId: own.eventId,
        at: DateTime.fromMillisecondsSinceEpoch(own.ts),
      ));
    }
    return markers;
  }

  @override
  List<RoomRead> readPoints(String chatId) => [
    for (final source in _chatById[chatId]?.sources ?? const <ChatSource>[])
      if (source.network == ChatNetwork.sms)
        // The phone keeps a count and no place.
        RoomRead(
          source.roomId,
          waiting:
              _sms?.chats
                  .where((leg) => leg.id == source.roomId)
                  .firstOrNull
                  ?.unreadCount ??
              0,
        )
      else if (_client.getRoomById(source.roomId) case final room?)
        _roomRead(room),
  ];

  RoomRead _roomRead(sdk.Room room) {
    EventPoint? point(String? eventId, [DateTime? at]) =>
        eventId == null || eventId.isEmpty
        ? null
        : (eventId: eventId, at: _threads.eventAt(room.id, eventId) ?? at);

    final state = room.receiptState;
    final global = state.global.latestOwnReceipt;
    final main = state.mainThread?.latestOwnReceipt;
    return RoomRead(
      room.id,
      unreadFrom: point(markedUnreadFrom(room)),
      readTo: [
        ?point(global?.eventId, _receiptAt(room, global)),
        ?point(main?.eventId, _receiptAt(room, main)),
        // Ahead of the receipts until the server has echoed this session's.
        ?point(_readUpTo[room.id]),
      ],
      // The server's own number rather than the badge's, which says one for
      // any room marked unread by hand.
      waiting: room.markedUnread || !_isReadLocally(room, room.lastEvent)
          ? room.notificationCount
          : 0,
    );
  }

  /// The address book the user opted into; see [setDeviceContacts].
  ContactBook _contacts = ContactBook.empty;

  @override
  void setDeviceContacts(ContactBook contacts) {
    // SMS titles come from the same book, and an SMS repository told about it
    // rebuilds whether or not anything here changed.
    _sms?.setContacts(contacts);
    if (identical(contacts, _contacts)) return;
    final isSame =
        contacts == _contacts && contacts.isComplete == _contacts.isComplete;
    if (isSame && (contacts.isEmpty || !contacts.isComplete)) return;
    // The stored copy no longer knows which numbers are one entry's: the book
    // just read is not given up for it.
    if (_contacts.isComplete &&
        !contacts.isComplete &&
        !contacts.isEmpty &&
        contacts.namesLike(_contacts)) {
      return;
    }
    _contacts = contacts;
    // Also when all names are the same: which numbers are one entry's decides
    // what merges by itself.
    _handlesDirty = true;
    _scheduleRebuild();
    if (!isSame) _contactChanges.value++;
  }

  final ValueNotifier<int> _contactChanges = ValueNotifier(0);
  bool _disposed = false;

  @override
  Listenable get contactChanges => _contactChanges;

  @override
  ContactBirthday? contactBirthdayFor(Chat chat) {
    if (chat.isGroup || !_contacts.hasBirthdays) return null;
    final person = _reachedAt(chat);
    // Not by the name either: it may be the contact's, given for the number.
    if (person == null) return null;
    final found = _contacts.birthdayOf(
      phones: person.phones,
      accounts: person.accounts,
      name: chat.title,
    );
    if (found == null || !found.certain) _askForNumbers(person.unknown);
    return found;
  }

  @override
  ContactIdentity whoIs(Chat chat, {YearlyDate? birthday}) {
    final person = _reachedAt(chat);
    if (person == null) return _contacts.whoIs(name: chat.title);
    // Without contacts nothing is asked: numbers are not needed then.
    if (!_contacts.isEmpty) _askForNumbers(person.unknown);
    return _contacts.whoIs(
      phones: person.phones,
      accounts: person.accounts,
      name: chat.title,
      birthday: birthday,
    );
  }

  @override
  bool get numbersAwaited =>
      !_contacts.isEmpty &&
      _numbersOpen.any((id) => _graph.handleFor(id)?.phoneE164 == null);

  /// The numbers and accounts of the person [chat] is with, over all its
  /// networks, and where a number is still to be asked for. Null when one
  /// of its rooms only claims to be a bridge's.
  ({
    Set<String> phones,
    Set<String> accounts,
    Map<String, (sdk.Room, ChatNetwork)> unknown,
  })?
  _reachedAt(Chat chat) {
    final phones = <String>{};
    final accounts = <String>{};
    final unknown = <String, (sdk.Room, ChatNetwork)>{};
    for (final source in chat.sources) {
      if (source.network == ChatNetwork.sms) {
        phones.addAll(_sms?.numbersOfRoom(source.roomId) ?? const []);
        continue;
      }
      // Nobody is found in the address book by a Matrix account.
      if (source.network == ChatNetwork.matrix) continue;
      final room = _client.getRoomById(source.roomId);
      final peerId = room == null ? null : _peerOf(room);
      if (room == null || peerId == null) continue;
      if (!isBridgedChatWith(room, peerId, source.network)) {
        // Somebody posing as a contact may have been merged with them by the
        // number, and what is sent may go to either.
        return null;
      }
      final phone = _graph.handleFor(peerId)?.phoneE164 ?? _numbers[peerId];
      if (phone != null) {
        phones.add(phone);
      } else if (const {
        ChatNetwork.signal,
        ChatNetwork.telegram,
      }.contains(source.network)) {
        unknown[peerId] = (room, source.network);
      }
      accounts.add(
        contactAccount(source.network.id, _remoteIdFor(peerId, source.network)),
      );
    }
    return (phones: phones, accounts: accounts, unknown: unknown);
  }

  void _askForNumbers(Map<String, (sdk.Room, ChatNetwork)> unknown) {
    for (final MapEntry(key: peerId, value: (room, network))
        in unknown.entries) {
      _askForNumber(peerId, room, network);
    }
  }

  /// The numbers of people whose account id is none, as their bridge gave
  /// them on this run. Kept from the identity graph: there a number merges
  /// chats and names them.
  final Map<String, String> _numbers = {};
  final Set<String> _numbersAsked = {};

  /// Whose number nobody has answered about yet, neither with one nor that
  /// there is none.
  final Set<String> _numbersOpen = {};

  /// How long after a number was found others are waited for, and for how
  /// long at most: a start finds hundreds, and each word of it has every
  /// greeting planned again.
  static const Duration _numbersRest = Duration(seconds: 1);
  static const Duration _numbersPatience = Duration(seconds: 10);
  Timer? _numbersTimer;
  Stopwatch? _numbersWaiting;

  void _tellNumbers() {
    final waiting = _numbersWaiting ??= Stopwatch()..start();
    final left = _numbersPatience - waiting.elapsed;
    _numbersTimer?.cancel();
    _numbersTimer = Timer(
      left < _numbersRest
          ? (left.isNegative ? Duration.zero : left)
          : _numbersRest,
      () {
        _numbersWaiting = null;
        _contactChanges.value++;
      },
    );
  }

  /// Asks once per run for the number of [peerId], whose network gives
  /// accounts ids of their own: the bridge writes it into the profile and,
  /// for Signal, into the topic of [room]. The profile is kept up to date and
  /// goes first.
  void _askForNumber(String peerId, sdk.Room room, ChatNetwork network) {
    if (!_numbersAsked.add(peerId)) return;
    _numbersOpen.add(peerId);
    _profileLane.add(() async {
      String? phone;
      var answered = true;
      try {
        try {
          phone = _statedPhone(await _client.getUserProfile(peerId));
        } on sdk.MatrixException {
          // No profile, but perhaps a topic.
        }
        if (phone == null && network == ChatNetwork.signal) {
          // The topic is not among the state kept in memory.
          await room.postLoad();
          phone = signalPhoneOf(room);
        }
      } on Object catch (error) {
        debugPrint('weft: number lookup failed: ${error.runtimeType}');
        if (error is! sdk.MatrixException) {
          // Without a connection nobody has answered yet.
          answered = false;
          Timer(
            const Duration(seconds: 45),
            () => _numbersAsked.remove(peerId),
          );
        }
      }
      if (_disposed) return;
      if (answered) _numbersOpen.remove(peerId);
      if (phone != null) _numbers[peerId] = phone;
      if (phone != null || _numbersOpen.isEmpty) _tellNumbers();
    });
  }

  /// Who the address book says [peerId] is in [room]: by the number of a chat
  /// the bridge filed, or for somebody the user merged by hand by the numbers
  /// of that contact.
  DeviceContact? _contactIn(sdk.Room room, String peerId) {
    if (_contacts.isEmpty) return null;
    final handle = _graph.handleFor(peerId);
    if (handle == null) return null;
    if (_isFiled(room, peerId)) return _contacts.lookup(handle.phoneE164);
    if (handle.roomId != room.id ||
        room.membership == sdk.Membership.invite ||
        !_mergedByHand.contains(handle.id)) {
      return null;
    }
    return _contacts.lookupAny([
      for (final other in _graph.handlesInContact(
        _graph.contactIdOf(handle.id)!,
      ))
        other.phoneE164,
    ]);
  }

  /// The address-book name for any of [phones], or null.
  ///
  /// The matching rules are [ContactBook]'s, so an SMS thread and a bridged
  /// chat with the same person resolve to the same name.
  String? _contactNameForPhones(Iterable<String?> phones) =>
      _contacts.lookupAny(phones)?.name;

  @override
  Future<void> createPoll(
    String chatId, {
    required String question,
    required List<String> options,
    ChatNetwork? via,
    bool multipleChoice = false,
    bool undisclosed = false,
  }) async {
    final target = _sendSource(chatId, via: via);
    if (target.network == ChatNetwork.sms) {
      throw StateError('SMS cannot carry a poll');
    }
    final room = _roomFor(target);
    // The unstable type: it is the only one the mautrix bridges act on.
    await _queueIfHeld(
      room,
      (txid) => room.sendEvent(
        pollStartContent(
          question: question,
          options: options,
          multipleChoice: multipleChoice,
          undisclosed: undisclosed,
        ),
        type: kPollStartUnstable,
        txid: txid,
      ),
    );
  }

  @override
  Future<PollSupport> pollSupport(String roomId) async {
    final room = _client.getRoomById(roomId);
    if (room == null) return const PollSupport.unavailable();
    final network = _networkOf(room);
    if (network == ChatNetwork.sms) return const PollSupport.unavailable();
    return pollSupportFromFeatures(
      [
        for (final state
            in room.states[roomFeaturesStateType]?.values ??
                const <sdk.Event>[])
          state.content,
      ],
      bridged:
          network != ChatNetwork.matrix ||
          room.states.containsKey('m.bridge') ||
          room.states.containsKey('uk.half-shot.bridge'),
    );
  }

  @override
  Future<void> votePoll(
    String roomId,
    String startEventId,
    Set<String> answerIds,
  ) async {
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('That poll\'s room is gone');
    await _queueIfHeld(
      room,
      (txid) => room.sendEvent(
        pollResponseContent(startEventId, answerIds),
        type: kPollResponseUnstable,
        txid: txid,
      ),
    );
  }

  @override
  Future<void> endPoll(
    String roomId,
    String startEventId, {
    String fallback = '',
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('That poll\'s room is gone');
    await _queueIfHeld(
      room,
      (txid) => room.sendEvent(
        pollEndContent(startEventId, fallback),
        type: kPollEndUnstable,
        txid: txid,
      ),
    );
  }

  @override
  Future<void> sendLocation(
    String chatId, {
    required double latitude,
    required double longitude,
    ChatNetwork? via,
  }) async {
    final target = _sendSource(chatId, via: via);
    if (target.network == ChatNetwork.sms) {
      throw StateError('SMS cannot carry a location message');
    }
    final geoUri = 'geo:$latitude,$longitude';
    final room = _roomFor(target);
    await _queueIfHeld(
      room,
      (txid) => room.sendEvent({
        'msgtype': sdk.MessageTypes.Location,
        'body': 'Location: $geoUri',
        'geo_uri': geoUri,
      }, txid: txid),
    );
  }

  @override
  Future<void> sendReply(
    String chatId,
    String body, {
    required String replyToEventId,
    ChatNetwork? via,
    OutgoingLinkPreview? linkPreview,
  }) async {
    final target = await _findEvent(chatId, replyToEventId);
    if (target == null) {
      // The target has scrolled out of every loaded timeline and the server no
      // longer serves it — a redacted event in a room with limited history, or
      // a leg the account has left. Sending a plain message is better than
      // losing what the user typed, and the composer has already shown them the
      // quote they were answering. Routed through [send] rather than straight
      // at a room, so a chat whose only leg is SMS — where no event can carry
      // an `m.in_reply_to` at all — still delivers what was typed.
      await send(chatId, body, via: via, linkPreview: linkPreview);
      return;
    }
    if (!replyQuotesOn(target.room.id, _sendSource(chatId, via: via), via)) {
      // The user picked another leg while replying. Their pick wins, and a
      // quote of an event that room has never seen is a dangling reference,
      // so what they typed goes out there plain.
      await send(chatId, body, via: via, linkPreview: linkPreview);
      return;
    }
    // `inReplyTo` is what puts the `m.in_reply_to` block *and* the quoted
    // fallback into the event, so every client that does not render rich
    // replies still shows what this answers.
    // Only the first piece of a long reply quotes; the rest follow it.
    final pieces = _piecesFor(_networkOf(target.room), body);
    final carrier = previewPieceIndex(pieces, linkPreview);
    for (final (i, piece) in pieces.indexed) {
      await _trackSend(
        target.room.id,
        (txid) => _sendPiece(
          target.room,
          piece,
          inReplyTo: i == 0 ? target.event : null,
          txid: txid,
          linkPreview: i == carrier ? linkPreview : null,
        ),
      );
    }
  }

  @override
  Future<void> sendStoryReply(
    String chatId,
    String body, {
    required WeftMessage story,
  }) async {
    final source = _sendSource(chatId, via: story.network);
    if (source.network != story.network || !storyReplyQuotes(story.network)) {
      await send(chatId, body, via: story.network);
      return;
    }
    // A reply to an event in the broadcast room, sent into the DM. bridgev2
    // finds the target by event id alone and mautrix-whatsapp sends it as a
    // WhatsApp quote. [bridgeQuoteKey] hands the bridge the quoted text, which
    // it would otherwise try to fetch from the DM, where the story is not.
    // What the user calls people is not the other side's to know.
    final quote = replyPreviewText(story.copyWith(mentionNames: const {}));
    final author = _client
        .getRoomById(story.roomId)
        ?.unsafeGetUserFromMemoryOrFallback(story.senderId);
    final room = _roomFor(source);
    final pieces = _piecesFor(source.network, body);
    await _trackSend(
      room.id,
      (txid) => room.sendEvent({
        'msgtype': sdk.MessageTypes.Text,
        'body': pieces.first,
        'm.relates_to': {
          'm.in_reply_to': {
            'event_id': story.eventId,
            bridgeCrossRoomIdKey: story.roomId,
            bridgeQuoteKey: {'msgtype': sdk.MessageTypes.Text, 'body': quote},
          },
        },
        kStoryReplyKey: {
          'room_id': story.roomId,
          'sender_id': story.senderId,
          if (author != null)
            'sender_name': ghostDisplayName(author, story.network),
          'kind': story.kind.name,
          'body': quote,
        },
      }, txid: txid),
    );
    for (final piece in pieces.skip(1)) {
      await _trackSend(
        room.id,
        (txid) => room.sendTextEvent(piece, txid: txid),
      );
    }
  }

  @override
  Future<void> sendThreadReply(
    String chatId,
    String body, {
    required String threadRootId,
    String? replyToEventId,
    String? threadLatestEventId,
    OutgoingLinkPreview? linkPreview,
  }) async {
    final root = await _findEvent(chatId, threadRootId);
    if (root == null) {
      throw StateError(
        'Cannot reply in thread $threadRootId: it is not in $chatId',
      );
    }

    // Passed apart, because `is_falling_back` is the difference and the SDK
    // derives it from which of the two is given. An explicit `inReplyTo` marks
    // the relation as a real reply — the user picked a message in the thread and
    // answered it. `threadLastEventId` marks it as the spec's *fallback*, which
    // is what a plain message typed into a thread is: it points at the newest
    // event so a client with no thread support renders the exchange as a chain,
    // while a client that does render threads knows to ignore the quote.
    //
    // Getting this backwards shows every thread message quoting the one before
    // it, in a view where they are already one under the other.
    final explicit = replyToEventId == null
        ? null
        : await _findEvent(chatId, replyToEventId);

    // Every piece of a long message stays in the thread, each the fallback
    // reply to the one before it; only the first answers [replyToEventId].
    var latest = threadLatestEventId ?? threadRootId;
    var answering = explicit?.event;
    final pieces = _piecesFor(_networkOf(root.room), body);
    final carrier = previewPieceIndex(pieces, linkPreview);
    for (final (i, piece) in pieces.indexed) {
      final threadLast = latest;
      final inReplyTo = answering;
      latest =
          await _trackSend(
            root.room.id,
            (txid) => _sendPiece(
              root.room,
              piece,
              threadRootEventId: threadRootId,
              threadLastEventId: threadLast,
              inReplyTo: inReplyTo,
              txid: txid,
              linkPreview: i == carrier ? linkPreview : null,
            ),
          ) ??
          latest;
      answering = null;
    }
  }

  @override
  Future<ChatRequestState?> answerChatRequest(
    String chatId,
    ChatRequestAction action,
  ) async {
    final chat = _chatById[chatId];
    final current = chat?.request;
    if (chat == null || !isPendingRequest(current)) return current;

    final next = applyChatRequestAction(current!, action);
    // Recorded before the awaits, not after. The buttons disappear on the next
    // rebuild, and a rebuild can land while a `leave` is still on the wire —
    // leaving the row back in the requests section with its buttons live, which
    // reads as the tap having done nothing.
    for (final source in chat.sources) {
      _answeredRequests[source.roomId] = next;
    }
    if (next == ChatRequestState.accepted) {
      _rememberAccepted([for (final source in chat.sources) source.roomId]);
    }
    _rebuild();

    // Per leg: a merged request is one conversation to the user and several
    // rooms underneath, and accepting it has to answer all of them or the
    // unanswered legs come straight back as a second request.
    final open = {for (final source in chat.sources) source.roomId};
    try {
      for (final source in chat.sources) {
        final plan = planChatRequest(action: action, network: source.network);
        final room = _client.getRoomById(source.roomId);
        if (room == null) continue;

        // Deliberately no `markRead` anywhere in this method, and no
        // `setTyping`. The whole promise of holding a stranger's message is
        // that they learn nothing — not that it was delivered, not that it was
        // opened, and not that it was refused.
        if (plan.ignoreSender) {
          final peer = _peerOf(room);
          if (peer != null) {
            // Not the SDK's `ignoreUser`: that one also clears the whole local
            // cache and syncs every room again from nothing.
            await _block([_legFor(room, peer)]).catchError((Object error) {
              debugPrint('weft: could not ignore a user: $error');
            });
          }
        }
        // Only an invitation is joined. A bridged stranger's room already is,
        // and asking again is a round trip that can only fail.
        if (plan.join && room.membership != sdk.Membership.join) {
          await room.join();
        }
        // And where the account's other devices can see it: a joined room
        // does not say who joined it, the user or a bridge.
        if (next == ChatRequestState.accepted) await _publishAccepted();
        if (plan.leave) {
          await room.leave();
        }
        open.remove(source.roomId);
      }
    } on Object {
      // Not answered after all, as every other device can see: it is a
      // request again, to be tried once more.
      open.forEach(_answeredRequests.remove);
      _rebuild();
      rethrow;
    }

    _rebuild();
    return next;
  }

  // ---------------------------------------------------------------- blocking

  final _blockedController = StreamController<List<BlockedPerson>>.broadcast();
  List<BlockedPerson> _blocked = const [];

  @override
  List<BlockedPerson> get blocked => _blocked;

  @override
  Stream<List<BlockedPerson>> watchBlocked() async* {
    yield _blocked;
    yield* _blockedController.stream;
  }

  /// Who is on the account's ignore list, as the homeserver applies it.
  Set<String> _ignoredUsers() =>
      ignoredUsersOf(_client.accountData[kIgnoredUsersType]?.content);

  Map<String, BlockedPerson> _blockedRecords() =>
      blockedRecordsOf(_client.accountData[kBlockedRecordsType]?.content);

  /// Whether [room] is a conversation with someone in [ignored], or an
  /// invitation from them — which the homeserver stops delivering from the
  /// block on, but which the cache still holds from before it.
  bool _isWithBlocked(sdk.Room room, Set<String> ignored) {
    final peer = _peerOf(room);
    if (peer != null && ignored.contains(peer)) return true;
    if (room.membership != sdk.Membership.invite) return false;
    final userId = _client.userID;
    final inviter = userId == null
        ? null
        : room.getState(sdk.EventTypes.RoomMember, userId)?.senderId;
    return inviter != null && ignored.contains(inviter);
  }

  void _refreshBlocked(Set<String> ignored) {
    final records = _blockedRecords();
    final next = [
      for (final person in blockedPeople(
        ignored: ignored,
        records: records,
        networkOf: networkFromUserId,
      ))
        _resolveBlocked(person),
    ];
    if (listEquals(next, _blocked)) return;
    _blocked = next;
    if (!_blockedController.isClosed) _blockedController.add(next);
  }

  /// A remembered block with its picture ready to fetch and, for someone
  /// another client blocked, whatever name the profile cache has.
  BlockedPerson _resolveBlocked(BlockedPerson person) {
    final profile = _profiles[person.userId];
    final avatar =
        _thumbnail(person.avatarUrl) ??
        _thumbnail(profile?.avatarUrl?.toString());
    if (person.name != null || profile?.displayName == null) {
      return avatar == null ? person : person.copyWith(avatarUrl: avatar);
    }
    return BlockedPerson(
      userId: person.userId,
      network: person.network,
      name: stripNetworkTag(profile!.displayName!),
      avatarUrl: avatar,
      roomId: person.roomId,
      blockedOnNetwork: person.blockedOnNetwork,
    );
  }

  /// Whether the bridge behind [room] says it has [room]'s other side
  /// blocked on the network — [bridgeUserBlockedKey] in its bridge info.
  bool _bridgeSaysBlocked(sdk.Room room) {
    for (final type in bridgeStateEventTypes) {
      for (final event in room.states[type]?.values ?? const <sdk.Event>[]) {
        if (event.content[bridgeUserBlockedKey] == true) return true;
      }
    }
    return false;
  }

  BlockLeg _legFor(sdk.Room room, String peer) {
    final network = _networkOf(room);
    return BlockLeg(
      userId: peer,
      network: network,
      name: _peerDisplayName(room, peer) ?? _titleFor(room),
      roomId: room.id,
      canBlockOnNetwork:
          network != ChatNetwork.matrix &&
          canBlockOnNetworkFromFeatures([
            for (final state
                in room.states[roomFeaturesStateType]?.values ??
                    const <sdk.Event>[])
              state.content,
          ]),
    );
  }

  @override
  Future<BlockTarget?> blockTarget(String chatId) async {
    final chat = _chatById[chatId];
    if (chat == null || chat.isGroup) return null;
    final legs = <BlockLeg>[];
    String? latest;
    for (final source in chat.sources) {
      // SMS has no ignore list to put a number on.
      if (source.network == ChatNetwork.sms) continue;
      final room = _client.getRoomById(source.roomId);
      if (room == null || _isServiceChat(room)) continue;
      final peer = _peerOf(room);
      if (peer == null || legs.any((l) => l.userId == peer)) continue;
      final leg = _legFor(room, peer);
      legs.add(leg);
      final last = room.lastEvent;
      if (leg.network == ChatNetwork.matrix &&
          latest == null &&
          last != null &&
          last.senderId == peer &&
          !last.eventId.startsWith(r'$local') &&
          last.status.isSent) {
        latest = last.eventId;
      }
    }
    if (legs.isEmpty) return null;
    return BlockTarget(
      chatId: chatId,
      name: chat.title,
      legs: legs,
      canReport: legs.any((l) => l.network == ChatNetwork.matrix),
      latestEventId: latest,
    );
  }

  @override
  Future<BlockOutcome> block(BlockTarget target, BlockOptions options) async {
    final blockedOn = <ChatNetwork>[];
    final refused = <ChatNetwork>[];

    // On the network first, while the conversation is still joined: the
    // bridge's answer arrives in it, and a left room hears nothing.
    final remote = <String>{};
    if (options.blockOnNetwork) {
      for (final leg in target.legs) {
        final room = leg.roomId == null
            ? null
            : _client.getRoomById(leg.roomId!);
        if (!leg.canBlockOnNetwork || room == null) continue;
        if (await _setBlockedOnNetwork(room, block: true)) {
          blockedOn.add(leg.network);
          remote.add(leg.userId);
        } else {
          refused.add(leg.network);
        }
      }
    }

    var reported = false;
    var reportFailed = false;
    final reason = options.report;
    if (reason != null && target.canReport) {
      reported = await _report(target, reason);
      reportFailed = !reported;
    }

    await _block(target.legs, blockedOnNetwork: remote);

    if (options.leave) {
      final userIds = {for (final leg in target.legs) leg.userId};
      for (final room in [..._client.rooms]) {
        if (!_isWithBlocked(room, userIds)) continue;
        await room.leave().catchError((Object error) {
          debugPrint('weft: could not leave ${room.id}: $error');
        });
      }
    }
    _rebuild();
    return BlockOutcome(
      blockedOnNetwork: blockedOn,
      networkRefused: refused,
      reported: reported,
      reportFailed: reportFailed,
    );
  }

  /// Puts [legs] on the ignore list and remembers who they were. The ignore
  /// list must take them — that is the block — so its failure is thrown; the
  /// record is best effort.
  ///
  /// One write for all of them: each write replaces the whole list, and the
  /// local copy a second write would start from is only as new as the last
  /// sync.
  Future<void> _block(
    List<BlockLeg> legs, {
    Set<String> blockedOnNetwork = const {},
  }) async {
    await _putAccountData(
      kIgnoredUsersType,
      ignoredUsersContent(
        await _newestIgnored(),
        add: [for (final leg in legs) leg.userId],
      ),
    );
    var records = _client.accountData[kBlockedRecordsType]?.content;
    for (final leg in legs) {
      final room = leg.roomId == null ? null : _client.getRoomById(leg.roomId!);
      final avatar =
          room?.unsafeGetUserFromMemoryOrFallback(leg.userId).avatarUrl ??
          _profiles[leg.userId]?.avatarUrl;
      records = blockedRecordsWith(
        records,
        BlockedPerson(
          userId: leg.userId,
          network: leg.network,
          name: leg.name,
          avatarUrl: avatar?.toString(),
          roomId: leg.roomId,
          blockedOnNetwork: blockedOnNetwork.contains(leg.userId),
        ),
      );
    }
    await _putAccountData(kBlockedRecordsType, records ?? const {}).catchError((
      Object error,
    ) {
      debugPrint('weft: could not remember block: $error');
    });
  }

  /// The ignore list as the homeserver has it now, or as this device last did
  /// where it does not say: written back whole, a copy from before another
  /// device blocked or unblocked someone would undo that.
  Future<Map<String, Object?>?> _newestIgnored() async {
    try {
      return await _client.getAccountData(_client.userID!, kIgnoredUsersType);
    } on Object {
      return _client.accountData[kIgnoredUsersType]?.content;
    }
  }

  /// Writes account data, and this device's copy of it at once.
  ///
  /// The SDK takes the new content in with the next sync; until then a rebuild
  /// would read the list from before, and the chat just blocked would still
  /// be in the inbox.
  Future<void> _putAccountData(
    String type,
    Map<String, Object?> content,
  ) async {
    final userId = _client.userID;
    if (userId == null) throw StateError('Not signed in');
    await _client.setAccountData(userId, type, content);
    _client.accountData[type] = sdk.BasicEvent(type: type, content: content);
  }

  /// Asks the bridge behind [room] to block or unblock its other side on the
  /// network, and whether it confirmed.
  ///
  /// Confirmed is the bridge's success status, or its bridge info flipping
  /// [bridgeUserBlockedKey] — a bridge configured without status events
  /// still says it there. Silence is not taken for yes.
  Future<bool> _setBlockedOnNetwork(
    sdk.Room room, {
    required bool block,
  }) async {
    // A flip, not a state: a bridge info that never carried the flag reads
    // as "not blocked", and must not confirm an unblock nobody performed.
    final before = _bridgeSaysBlocked(room);
    try {
      final sent = await _sendAwaitingBridge(
        room,
        () => room.sendEvent(
          blockUserContent(block: block),
          type: kBlockUserEventType,
        ),
        window: _blockVerdictWindow,
        settled: () {
          final now = _bridgeSaysBlocked(room);
          return now != before && now == block;
        },
      );
      return sent.eventId != null && sent.status['status'] == 'SUCCESS';
    } on Object catch (error) {
      debugPrint('weft: network block in ${room.id} failed: $error');
      return false;
    }
  }

  /// How long a network block waits for the bridge: a round trip to the
  /// other network, with the user watching a spinner.
  static const _blockVerdictWindow = Duration(seconds: 15);

  /// Reports [target] to the homeserver's admins: each Matrix account, and
  /// their latest message as the evidence. True when any of it was taken.
  Future<bool> _report(BlockTarget target, ReportReason reason) async {
    var any = false;
    for (final leg in target.legs) {
      if (leg.network != ChatNetwork.matrix) continue;
      try {
        await _client.request(
          sdk.RequestType.POST,
          reportUserPath(leg.userId),
          data: reportUserBody(reason),
        );
        any = true;
      } on Object catch (error) {
        // A homeserver that predates user reports answers 404; the event
        // report below still reaches the admins.
        debugPrint('weft: user report not taken: $error');
      }
      final latest = target.latestEventId;
      final roomId = leg.roomId;
      if (latest == null || roomId == null) continue;
      try {
        await _client.request(
          sdk.RequestType.POST,
          reportEventPath(roomId, latest),
          data: reportEventBody(reason),
        );
        any = true;
      } on Object catch (error) {
        debugPrint('weft: event report for $latest not taken: $error');
      }
    }
    return any;
  }

  @override
  Future<bool> unblock(String userId) async {
    final record = _blockedRecords()[userId];
    var undone = true;
    if (record != null && record.blockedOnNetwork) {
      final roomId = record.roomId;
      final room = roomId == null ? null : _client.getRoomById(roomId);
      undone =
          room != null &&
          room.membership == sdk.Membership.join &&
          await _setBlockedOnNetwork(room, block: false);
    }
    await _putAccountData(
      kIgnoredUsersType,
      ignoredUsersContent(await _newestIgnored(), remove: [userId]),
    );
    await _putAccountData(
      kBlockedRecordsType,
      blockedRecordsWithout(_client.accountData[kBlockedRecordsType]?.content, [
        userId,
      ]),
    ).catchError((Object error) {
      debugPrint('weft: could not forget a block: $error');
    });
    _rebuild();
    return undone;
  }

  @override
  Future<void> react(String chatId, String eventId, String key) async {
    final target = await _findEvent(chatId, eventId);
    if (target == null) {
      throw StateError('Cannot react to $eventId: it is not in $chatId');
    }
    final room = target.room;
    // Only a bridge has anyone to refuse a reaction; a plain Matrix room took
    // it the moment the homeserver did.
    final network = _networkOf(room);
    if (network == ChatNetwork.matrix) {
      await _queueIfHeld(
        room,
        (txid) => room.sendReaction(eventId, key, txid: txid),
      );
      return;
    }

    final sent = await _sendAwaitingBridge(
      room,
      () => _queueIfHeld(
        room,
        (txid) => room.sendReaction(eventId, key, txid: txid),
      ),
      // No answer is the usual answer: most bridges only speak up when
      // something went wrong, and many not even then.
      window: _bridgeVerdictWindow,
    );
    final reactionId = sent.eventId;
    final status = sent.status;
    if (reactionId == null) return;
    final outcome = status['status'];
    if (outcome != 'FAIL' && outcome != 'RETRIABLE') return;
    try {
      await room.redactEvent(reactionId);
    } on Object catch (error) {
      debugPrint('weft: could not take back refused reaction: $error');
    }
    throw ReactionRejectedException(
      network,
      reason: (status['message'] ?? status['reason'])?.toString(),
    );
  }

  /// Sends an event through [send] and waits up to [window] for the bridge's
  /// verdict on it; an empty map when none came.
  ///
  /// Bridges report what the other side made of an event in a
  /// [bridgeSendStatusType] that references it. Listening starts
  /// before the send, because a quick bridge answers before the send has
  /// returned the id to compare against. [settled] can end the wait early on
  /// some other sign that the event landed.
  Future<({String? eventId, Map<String, Object?> status})> _sendAwaitingBridge(
    sdk.Room room,
    Future<String?> Function() send, {
    required Duration window,
    bool Function()? settled,
  }) async {
    String? sentId;
    final early = <String, Map<String, Object?>>{};
    final verdict = Completer<Map<String, Object?>>();
    final statuses = _session.client.onTimelineEvent.stream
        .where((e) => e.roomId == room.id && e.type == bridgeSendStatusType)
        .listen((e) {
          final relates = e.content['m.relates_to'];
          final about = relates is Map ? relates['event_id'] : null;
          if (about is! String || e.content['status'] == 'PENDING') return;
          if (about == sentId) {
            if (!verdict.isCompleted) verdict.complete(e.content);
          } else {
            early[about] = e.content;
          }
        });
    final sync = settled == null
        ? null
        : _session.client.onSync.stream.listen((_) {
            if (settled() && !verdict.isCompleted) {
              verdict.complete(const {'status': 'SUCCESS'});
            }
          });
    try {
      sentId = await send();
      if (sentId == null) {
        return (eventId: null, status: const <String, Object?>{});
      }
      final status =
          early[sentId] ??
          await verdict.future.timeout(window, onTimeout: () => const {});
      return (eventId: sentId, status: status);
    } finally {
      await statuses.cancel();
      await sync?.cancel();
    }
  }

  /// How long a reaction waits for a bridge to object. Long enough for a
  /// bridge round trip to the other network; nothing on screen waits on it.
  static const _bridgeVerdictWindow = Duration(seconds: 8);

  @override
  Future<void> unreact(String chatId, String reactionEventId) async {
    final annotation = await _findEvent(chatId, reactionEventId);
    if (annotation == null) {
      throw StateError('Cannot remove reaction $reactionEventId in $chatId');
    }
    await annotation.room.redactEvent(reactionEventId);
  }

  @override
  Future<void> editMessage(
    String chatId,
    String eventId,
    String newBody, {
    OutgoingLinkPreview? linkPreview,
  }) async {
    final target = await _findEvent(chatId, eventId);
    if (target == null) {
      throw StateError('Cannot edit $eventId: it is not in $chatId');
    }
    // The preview goes into `m.new_content` with the words, which is where a
    // bridge reads an edit from.
    await _queueIfHeld(
      target.room,
      (txid) => _sendPiece(
        target.room,
        newBody,
        txid: txid,
        editEventId: eventId,
        linkPreview: linkPreview,
      ),
    );
  }

  @override
  Future<void> redact(String chatId, String eventId) async {
    final target = await _findEvent(chatId, eventId);
    if (target == null) {
      throw StateError('Cannot delete $eventId: it is not in $chatId');
    }
    // Edits are separate events carrying the same words; redacting only the
    // original would leave every version of a deleted message readable to
    // anyone who looks at the relations.
    final files = target.event.content[kCalendarInviteKey] is Map
        ? await _calendarFiles.companionsOf(target.room, eventId)
        : const <String>[];
    await target.room.redactEvent(eventId, redactAllEdits: true);
    for (final file in files) {
      await target.room.redactEvent(file);
    }
  }

  @override
  Future<void> forgetLocally(String roomId, String eventId) async {
    // The SDK's own store, not Sennit's: this is the copy the timeline is read
    // from, and the one a re-open would otherwise redraw the message out of.
    // Sennit's record of the message — the search index — is dropped by the
    // sweeper, which is also what writes the tombstone that keeps a backfill
    // from bringing it back.
    await _client.database.removeEvent(eventId, roomId);
    _invalidateTimelines();
    _scheduleRebuild();
  }

  /// Finds which of [chatId]'s rooms holds [eventId], and the event itself.
  ///
  /// The counterpart to [_sendSource], and deliberately not a variation of it:
  /// sending picks a leg, whereas reacting to, editing, redacting or replying
  /// to an existing event has no choice at all — the event lives in exactly one
  /// room, and that is the only room the relation can be sent to. A merged chat
  /// is where this stops being pedantry: the default send network is whichever
  /// leg last spoke, and reacting to a message on the *other* leg through it
  /// produces an annotation the homeserver stores and nobody can see.
  ///
  /// Returns null rather than throwing when nothing holds the event, so each
  /// caller decides: a reply degrades to a plain message, the rest refuse.
  ///
  /// Not `Room.getEventById`, which files whatever the server answers under the
  /// room it asked about. Some homeservers serve any event the account may see
  /// from any room's `/event` endpoint, so asking the newest leg first found a
  /// WhatsApp message "in" the Mattermost room, and the reply quoting it went
  /// out on Mattermost. [findEventInLegs] has the rule.
  Future<({sdk.Room room, sdk.Event event})?> _findEvent(
    String chatId,
    String eventId,
  ) async {
    final rooms = {for (final room in _roomsOf(chatId)) room.id: room};
    final found = await findEventInLegs<sdk.Event>(
      rooms.keys.toList(growable: false),
      stored: (roomId) =>
          _client.database.getEventById(eventId, rooms[roomId]!),
      fetched: (roomId) async {
        final served = await _client.getOneRoomEvent(roomId, eventId);
        final event = sdk.Event.fromMatrixEvent(served, rooms[roomId]!);
        final encryption = _client.encryption;
        final decrypted =
            event.type == sdk.EventTypes.Encrypted &&
                _client.encryptionEnabled &&
                encryption != null
            ? await encryption.decryptRoomEvent(event)
            : event;
        return (roomId: served.roomId, event: decrypted);
      },
    );
    if (found == null) return null;
    return (room: rooms[found.roomId]!, event: found.event);
  }

  /// The room an outgoing message or attachment for [chatId] goes to.
  ///
  /// Distinct from [_roomsOf], which fans out to *every* room of a merged chat:
  /// muting or archiving applies to the whole conversation, whereas sending
  /// picks exactly one leg. Throws rather than returning null because a send
  /// with nowhere to go must surface to the composer, not fail silently.
  ///
  /// Split from [_roomFor] because the chosen leg is not always a room: an SMS
  /// leg resolves to a thread in the system provider and has no homeserver to
  /// look it up on.
  ChatSource _sendSource(String chatId, {ChatNetwork? via}) {
    final chat = _chatById[chatId];
    if (chat == null) {
      throw ArgumentError.value(chatId, 'chatId', 'Unknown chat');
    }
    return sendSourceFor(chat, via: via);
  }

  sdk.Room _roomFor(ChatSource source) {
    final room = _client.getRoomById(source.roomId);
    if (room == null) {
      throw StateError('Room ${source.roomId} is no longer available');
    }
    return room;
  }

  /// The SMS source, or a refusal the composer can show.
  ///
  /// Reached only when a chat carries an SMS leg, which cannot happen without
  /// one — but the role can be handed to another app while a chat is open, and
  /// "SMS is not available on this device" is a better answer than a null
  /// dereference under the send button.
  SmsChatRepository _requireSms() {
    final sms = _sms;
    if (sms == null) throw StateError('SMS is not available on this device');
    return sms;
  }

  @override
  Future<void> setSendNetwork(String chatId, ChatNetwork network) async {
    _sendNetworks[chatId] = network;
    _store?.setSendNetwork(chatId, network);
    _rebuild();
  }

  @override
  Future<void> mergeHandles(String handleIdA, String handleIdB) async {
    _knowAccount(handleIdA);
    _knowAccount(handleIdB);
    final apart = {
      for (final a in _pairsWith(handleIdA))
        for (final b in _pairsWith(handleIdB))
          if (a.id != b.id) pairKey(a.id, b.id),
    };
    _graph.merge(handleIdA, handleIdB);
    _mergesChanged();
    _leftHere.removeWhere((pair, _) => apart.contains(pair));
    final settings = _settings;
    if (settings == null) return;
    final chats = SeparatedChats(settings);
    if (!apart.any((pair) => chats.saidOf(pair) != null)) return;
    chats.forget(apart);
    // Together again by the user's word: what was held back may go.
    _onRestored?.call({
      for (final handle in _pairsWith(handleIdA)) ?handle.roomId,
    });
  }

  List<NetworkHandle> _pairsWith(String handleId) =>
      switch (_graph.contactIdOf(handleId)) {
        final contact? => _graph.handlesInContact(contact),
        null => const [],
      };

  Set<String> _pairsOf(String handleId) => {
    for (final other in _pairsWith(handleId))
      if (other.id != handleId) pairKey(handleId, other.id),
  };

  /// Takes a merge back: both go on with what they have. Whoever takes
  /// somebody out of a contact needs [separateByHand].
  @override
  Future<void> unmergeHandle(String handleId) async {
    final pairs = _pairsOf(handleId);
    for (final pair in pairs) {
      _leftHere[pair] = handleId;
    }
    if (_settings case final settings?) {
      final chats = SeparatedChats(settings)..forget(pairs);
      // The other devices have to know whose chat an open one goes on as.
      for (final pair in pairs) {
        chats.setLeftBy(pair, {handleId, SeparatedChats.undone});
      }
      chats.done = {...chats.done, ...pairs};
    }
    _graph.unmerge(handleId);
    _mergesChanged();
  }

  @override
  Future<NameMergeUndo?> separateByHand(
    String handleId,
    List<MergeDecision> verdicts,
  ) async {
    final pairs = _pairsOf(handleId);
    for (final pair in pairs) {
      _leftHere[pair] = handleId;
    }
    if (_settings case final settings?) {
      final chats = SeparatedChats(settings)..forget(pairs);
      chats.own = {
        ...chats.own,
        for (final pair in pairs) pair: {handleId},
      };
    }
    _graph.unmerge(handleId);
    final undo = _undo = NameMergeUndo(verdicts, pairs: pairs);
    _separationsDirty = true;
    _mergesChanged();
    return undo;
  }

  /// A merge or unmerge changes which rooms a conversation is *made of*, and
  /// a cached [MergedTimeline] built before it keeps the old set — which is
  /// exactly how a freshly widened merge showed only one leg's history until
  /// the app restarted. Everything cached is dropped and [timelineEpoch]
  /// moves, so open chat views rebuild their timeline on the next sync tick.
  void _invalidateTimelines() {
    _timelines.clear();
    _sources.clear();
    _timelineEpoch++;
    // Who an account belongs to moved, whatever the people are called.
    _peopleRevision++;
  }

  @override
  int get timelineEpoch => _timelineEpoch;
  int _timelineEpoch = 0;

  @override
  Future<void> rejectSuggestion(String handleIdA, String handleIdB) async {
    _graph.reject(handleIdA, handleIdB);
    _persistGraph();
  }

  void _persistGraph() {
    final store = _store;
    if (store == null) return;
    store.saveDecisions([
      for (final d in _graph.decisions)
        (
          pair: d.pair,
          verdict: d.verdict.name,
          source: d.source.name,
          decidedAt: d.decidedAt,
        ),
    ]);
    store.saveAssignments({
      for (final h in _graph.handles)
        if (_graph.contactIdOf(h.id) != null) h.id: _graph.contactIdOf(h.id)!,
    });
  }

  @override
  Future<void> setArchived(String chatId, {required bool archived}) async {
    final rooms = _roomsOf(chatId).toList();
    // One moment for every leg, so what is already unread on one network does
    // not bring the chat back the second it was put away.
    final order = archiveOrderFor(_newestInChat(_chatById[chatId], rooms));
    for (final room in rooms) {
      _archivePending[room.id] = (
        before: _archiveTag(room),
        archived: archived,
      );
    }
    _rebuild();
    for (final room in rooms) {
      try {
        // Matrix has no "archive"; m.lowpriority is the standard equivalent
        // and syncs to the user's other clients rather than being a
        // local-only flag.
        if (archived) {
          await room.addTag(sdk.TagType.lowPriority, order: order);
        } else {
          await room.removeTag(sdk.TagType.lowPriority);
        }
      } on Object {
        for (final room in rooms) {
          _archivePending.remove(room.id);
        }
        _scheduleRebuild();
        rethrow;
      }
    }
    _scheduleRebuild();
  }

  /// Archiving and unarchiving written but not yet back from the server, by
  /// room, with the tag as it was before: once that has moved, the server's
  /// word counts again, whatever it is.
  final Map<String, ({(bool, double?) before, bool archived})> _archivePending =
      {};

  (bool, double?) _archiveTag(sdk.Room room) {
    final tag = room.tags[sdk.TagType.lowPriority];
    return (tag != null, tag?.order);
  }

  bool _isArchived(sdk.Room room) {
    if (room.membership == sdk.Membership.leave) return true;
    var server = _archiveTag(room);
    // The WhatsApp bridge gives the status broadcast this tag to keep it low
    // in other apps' lists. Only Sennit's own mark says it was archived.
    if (server.$1 &&
        archivedAtFrom(server.$2, now: clock.now()) == null &&
        isStatusBroadcastRoom(room)) {
      server = (false, server.$2);
    }
    final pending = _archivePending[room.id];
    if (pending == null) return server.$1;
    if (pending.before != server || pending.archived == server.$1) {
      _archivePending.remove(room.id);
      return server.$1;
    }
    return pending.archived;
  }

  /// The time of the newest thing [rooms] and [chat] hold, or now for a chat
  /// nothing is known of.
  DateTime _newestInChat(Chat? chat, Iterable<sdk.Room> rooms) {
    var newest = chat?.lastActivityAt;
    void take(DateTime? at) {
      if (at != null && (newest == null || at.isAfter(newest!))) newest = at;
    }

    for (final room in rooms) {
      take(room.lastEvent?.originServerTs);
      take(_activity[room.id]?.message?.at);
      take(_activity[room.id]?.reaction?.at);
    }
    return newest ?? clock.now();
  }

  late final ArchiveMoved _moved = ArchiveMoved.read(
    _settings,
    userId: _client.userID,
    resumed: _session.resumed,
  );
  Timer? _movedTimer;
  bool _movedSettled = false;

  /// The rooms whose archive tag was read for the first time by this version,
  /// so that they left the inbox; see [ArchiveMoved]. Empty until the first
  /// syncs have told the final number, and whether another device already
  /// closed the note about it.
  Set<String> get movedToArchive =>
      _movedSettled ? _moved.rooms : const <String>{};

  void _noteMoved({required bool synced}) {
    final now = clock.now();
    final more = _moved.update(
      {
        for (final room in _client.rooms)
          if (room.membership == sdk.Membership.join &&
              _archiveTag(room).$1 &&
              archivedAtFrom(_archiveTag(room).$2, now: now) == null &&
              _isArchived(room))
            room.id,
      },
      now: now,
      synced: synced,
    );
    if (!synced || _movedSettled || _moved.rooms.isEmpty) return;
    if (_movedTimer != null && !more) return;
    _movedTimer?.cancel();
    _movedTimer = Timer(archiveNoteDelay, () {
      _movedSettled = true;
      _scheduleRebuild();
    });
  }

  bool _archiveChecking = false;
  bool _archiveCheckAgain = false;
  bool _archiveChecked = false;

  /// When a refused unarchive may be tried again, by room.
  final Map<String, DateTime> _archiveRetryAt = {};

  /// Brings archived chats somebody wrote in back to the inbox; see
  /// [archiveOrderFor].
  ///
  /// Run once a sync has been applied in full, never in the middle of one: a
  /// device that was off gets the message, the receipt for it and a newer
  /// archive tag in the same response, and must weigh all three.
  Future<void> _checkArchive() async {
    if (_archiveChecking) {
      _archiveCheckAgain = true;
      return;
    }
    _archiveChecking = true;
    _archiveChecked = true;
    try {
      do {
        _archiveCheckAgain = false;
        // The sync's events reach the activity log in the same turn.
        await Future<void>.delayed(Duration.zero);
        if (_chatsController.isClosed) return;
        await _returnArchived();
      } while (_archiveCheckAgain);
    } on Object catch (error) {
      debugPrint('weft: checking the archive failed: $error');
    } finally {
      _archiveChecking = false;
    }
  }

  Future<void> _returnArchived() async {
    _noteMoved(synced: true);
    final archived = [
      for (final room in _client.rooms)
        if (room.membership == sdk.Membership.join &&
            _archiveTag(room).$1 &&
            _isArchived(room))
          room,
    ];
    final weighed = {for (final room in archived) room.id: _archiveTag(room)};
    final seen = ArchiveSeen.read(_settings)
      ..retainOnly({for (final room in archived) room.id});
    if (archived.isEmpty) return seen.write();

    // A mute can come down in the sync that brought the message.
    _mutedRoomIds = null;
    final keep = _settings?.getBool(WeftSettings.keepArchived) ?? false;
    final policy = NotificationPolicy.fromJson(
      _settings?.getJson(WeftSettings.notifyPolicy),
    );
    final labels = LabelSchedules.fromJson(
      labels: _settings?.getJson(WeftSettings.chatLabels),
      schedules: _settings?.getJson(WeftSettings.labelSchedules),
    );
    final now = clock.now();
    final since = <String, DateTime>{};
    final back = <sdk.Room>{};
    for (final room in archived) {
      final chat = _chatByRoomId[room.id];
      final from = _laterOf(
        seen[room.id],
        archivedAtFrom(_archiveTag(room).$2, now: now),
      );
      if (from == null) {
        // Archived elsewhere: what it holds now is what was put away.
        final newest = _newestInChat(chat, [room]);
        seen.note(room.id, newest);
        since[room.id] = newest;
        continue;
      }
      since[room.id] = from;
      final newest = _activity[room.id]?.message?.at;
      if (newest == null || !newest.isAfter(from)) continue;
      if (keep ||
          _isServiceChat(room) ||
          _isStatusRoom(room.id) ||
          _isMuted(room) ||
          (chat != null &&
              _policyMutes(policy, labels, chat, _networkOf(room), now))) {
        seen.note(room.id, newest);
        continue;
      }
      final verdict = await _bringsBack(room, from, policy);
      if (verdict == true) {
        back.add(room);
      } else if (verdict == false) {
        seen.note(room.id, newest);
      }
    }
    for (final (rooms, at, returns) in _smsNews(
      archived,
      since,
      policy,
      labels,
      now,
    )) {
      if (returns && !keep) {
        back.addAll(rooms);
      } else {
        for (final room in rooms) {
          seen.note(room.id, at);
        }
      }
    }
    if (_closed) return;
    seen.write();
    await Future.wait([
      for (final room in back)
        // Unless it was archived again while its messages were being read.
        if (_archiveTag(room) == weighed[room.id] &&
            !_archivePending.containsKey(room.id))
          _takeOutOfArchive(room),
    ]);
  }

  DateTime? _laterOf(DateTime? a, DateTime? b) {
    if (a == null || b == null) return a ?? b;
    return a.isAfter(b) ? a : b;
  }

  /// Whether [chat] is muted for [network], a mention or not: by
  /// [notificationsOffBy], the rule its notifications are held to.
  ///
  /// The push rule is left to the caller, who reads it fresh: [_chats] is from
  /// before the sync that may have brought it together with the message.
  bool _policyMutes(
    NotificationPolicy policy,
    LabelSchedules labels,
    Chat chat,
    ChatNetwork network,
    DateTime now,
  ) =>
      notificationsOffBy(
        chat: chat.copyWith(muted: false),
        source: null,
        network: network,
        policy: policy,
        now: now,
        labels: labels,
        mentioned: true,
      ) !=
      null;

  bool _wantsMention(NotificationPolicy policy, String chatId) =>
      policy.overrideFor(chatId).mentionsOnly ?? policy.mentionsOnly;

  /// Whether [room] holds an unread message from somebody else that is newer
  /// than [from] — a mention, where the chat is set to those. Null when that
  /// cannot be told yet: the message is not stored or not decrypted.
  ///
  /// Every message since, not only the newest: a mention is easily followed
  /// by ten messages that are none, above all while the app was closed.
  Future<bool?> _bringsBack(
    sdk.Room room,
    DateTime from,
    NotificationPolicy policy,
  ) async {
    final stored = await _client.database.getEventList(
      room,
      limit: _activityScanDepth,
    );
    final marked = _activity[room.id]?.message?.event;
    final events = {
      for (final event in stored) event.eventId: event,
      ?marked?.eventId: ?marked,
    };
    final mentionsOnly = _wantsMention(
      policy,
      _chatByRoomId[room.id]?.id ?? room.id,
    );
    final network = _networkOf(room);
    var known = false;
    var unreadable = false;
    for (final event in events.values) {
      if (!event.originServerTs.isAfter(from) ||
          roomActivityOf(event) != RoomActivityKind.message) {
        continue;
      }
      known = true;
      if (event.redacted ||
          isOwnSender(event.senderId) ||
          bridgeBotNetworkOf(event.senderId) != null ||
          _isEventRead(room, event)) {
        continue;
      }
      final message = mapEvent(
        event,
        network: network,
        ownUserId: _client.userID,
      );
      if (message == null || message.isNetworkNotice) continue;
      // Calls and the like: something happened, nobody wrote.
      if (message.kind == MessageKind.event && message.calendarInvite == null) {
        continue;
      }
      if (!mentionsOnly || _namesUser(room, message)) return true;
      if (message.undecryptable) unreadable = true;
    }
    // More came in than this device was given: the server's own count of
    // unread mentions speaks for the ones in between.
    if (mentionsOnly &&
        room.highlightCount > 0 &&
        stored.every((e) => e.originServerTs.isAfter(from))) {
      return true;
    }
    return known && !unreadable ? false : null;
  }

  /// Whether the user has read [event], here or on another device.
  bool _isEventRead(sdk.Room room, sdk.Event event) {
    final root = threadRootEventId(event.content);
    final receipts = room.receiptState;
    return [
      receipts.global.latestOwnReceipt,
      receipts.mainThread?.latestOwnReceipt,
      if (root != null) receipts.byThread[root]?.latestOwnReceipt,
    ].any(
      (own) => isReadLocally(
        lastEventId: event.eventId,
        lastEventSenderId: event.senderId,
        lastEventTs: event.originServerTs.millisecondsSinceEpoch,
        ownUserId: _client.userID,
        readUpToEventId: _readUpTo[room.id],
        receiptEventId: own?.eventId,
        receiptTs: own?.ts,
      ),
    );
  }

  /// New messages in the SMS threads of archived people: the person's
  /// archived rooms, the message's time, and whether it brings them back. An
  /// SMS thread has no archive of its own, but the merged row comes back with
  /// any of its legs.
  Iterable<(List<sdk.Room>, DateTime, bool)> _smsNews(
    List<sdk.Room> archived,
    Map<String, DateTime> since,
    NotificationPolicy policy,
    LabelSchedules labels,
    DateTime now,
  ) sync* {
    for (final leg in _sms?.chats ?? const <Chat>[]) {
      final last = leg.lastMessage;
      final chat = _chatByRoomId[leg.id];
      if (last == null || last.isOwn || leg.unreadCount == 0) continue;
      if (chat == null || !chat.archived) continue;
      final rooms = archived.where((r) => chat.roomIds.contains(r.id)).toList();
      if (rooms.isEmpty ||
          rooms.any((r) => !last.timestamp.isAfter(since[r.id]!))) {
        continue;
      }
      final quiet =
          leg.muted ||
          _policyMutes(policy, labels, chat, ChatNetwork.sms, now) ||
          (_wantsMention(policy, chat.id) && !_namesUser(rooms.first, last));
      yield (rooms, last.timestamp, !quiet);
    }
  }

  /// Takes the tag off. Once: the row is out of the archive from here on, and
  /// the next pass skips it.
  Future<void> _takeOutOfArchive(sdk.Room room) async {
    final now = clock.now();
    final retryAt = _archiveRetryAt[room.id];
    if (retryAt != null && now.isBefore(retryAt)) return;
    _archivePending[room.id] = (before: _archiveTag(room), archived: false);
    _scheduleRebuild();
    try {
      await room.removeTag(sdk.TagType.lowPriority);
      _archiveRetryAt.remove(room.id);
    } on Object catch (error) {
      _archivePending.remove(room.id);
      _archiveRetryAt[room.id] = now.add(const Duration(minutes: 1));
      _scheduleRebuild();
      debugPrint('weft: could not unarchive ${room.id}: $error');
    }
  }

  @override
  bool canPin(String chatId) => _roomsOf(chatId).isNotEmpty;

  @override
  Future<void> setPinned(
    String chatId, {
    required bool pinned,
    double? order,
  }) async {
    final rooms = _roomsOf(chatId).toList();
    for (final room in rooms) {
      _pinPending[room.id] = (pinned, pinned ? order : null);
    }
    _rebuild();
    for (final room in rooms) {
      try {
        // m.favourite is the standard pin, so other clients show it too.
        if (pinned) {
          await room.addTag(sdk.TagType.favourite, order: order);
        } else {
          await room.removeTag(sdk.TagType.favourite);
        }
      } on Object catch (error) {
        _pinPending.remove(room.id);
        debugPrint('weft: could not change the pin of ${room.id}: $error');
      }
    }
    _scheduleRebuild();
  }

  @override
  Future<void> setPinOrders(Map<String, double> orders) async {
    final writes = <(sdk.Room, double)>[];
    for (final MapEntry(key: chatId, value: order) in orders.entries) {
      for (final room in _roomsOf(chatId)) {
        if (!room.isFavourite && _pinPending[room.id]?.$1 != true) continue;
        _pinPending[room.id] = (true, order);
        writes.add((room, order));
      }
    }
    if (writes.isEmpty) return;
    _rebuild();
    for (final (room, order) in writes) {
      try {
        await room.addTag(sdk.TagType.favourite, order: order);
      } on Object catch (error) {
        _pinPending.remove(room.id);
        debugPrint('weft: could not order the pin of ${room.id}: $error');
      }
    }
    _scheduleRebuild();
  }

  /// Pins and orders written but not yet back from the server, by room, so
  /// a moved pin stays where it was dropped until the sync confirms it.
  final Map<String, (bool, double?)> _pinPending = {};

  /// Whether [room] is pinned, and its order among the pins. A room the
  /// user has left is not pinned, whatever its tag still says.
  (bool, double?) _pinOf(sdk.Room room) {
    if (room.membership == sdk.Membership.leave) return (false, null);
    final tag = room.tags[sdk.TagType.favourite];
    final server = (tag != null, tag?.order);
    final pending = _pinPending[room.id];
    if (pending == null) return server;
    if (pending == server) {
      _pinPending.remove(room.id);
      return server;
    }
    return pending;
  }

  @override
  Future<void> setMuted(String chatId, {required bool muted}) async {
    final rooms = _roomsOf(chatId).toList();
    for (final room in rooms) {
      await setRoomPushMuted(room, muted: muted);
    }
    _rebuild();
    for (final room in rooms) {
      unawaited(_relayMute(room, muted: muted));
    }
  }

  /// Answers the command prefix of the bridge for a network; see
  /// [BridgeCommandPrefixLookup].
  final BridgeCommandPrefixLookup? _commandPrefixFor;

  /// Carries a mute made in Sennit to the network, so the chat is muted on
  /// the phone app too and the bridge does not undo it at its next sync.
  ///
  /// Only where the bridge can do it and has told us its command prefix; a
  /// chat on any other network keeps the mute on Matrix alone. Best effort:
  /// the mute in Sennit already holds whatever happens here.
  Future<void> _relayMute(sdk.Room room, {required bool muted}) async {
    final lookup = _commandPrefixFor;
    if (lookup == null) return;
    final network = networkForRoom(room);
    if (!kMuteRelayNetworks.contains(network)) return;
    if (_isServiceChat(room)) return;
    try {
      final prefix = await lookup(network);
      if (prefix == null) return;
      await room.sendEvent(bridgeMuteCommand(prefix, muted: muted));
    } on Object catch (error) {
      debugPrint('weft: could not carry the mute of ${room.id} over: $error');
    }
  }

  @override
  Future<void> deleteChat(String chatId) async {
    for (final room in _roomsOf(chatId)) {
      await room.leave();
      await room.forget();
    }
    closeTimeline(chatId);
    _rebuild();
  }

  // ------------------------------------------------------------ group photo

  /// The rooms behind [chatId] whose picture the local user may change.
  List<sdk.Room> _photoRooms(String chatId) {
    final chat = _chatById[chatId];
    if (chat == null || !chat.isGroup) return const [];
    return [
      for (final room in _roomsOf(chatId))
        if (_networkOf(room) != ChatNetwork.sms &&
            !_isServiceChat(room) &&
            room.canChangeStateEvent(kRoomAvatarType) &&
            !groupPhotoRefusedByFeatures([
              for (final state
                  in room.states[roomFeaturesStateType]?.values ??
                      const <sdk.Event>[])
                state.content,
            ]))
          room,
    ];
  }

  @override
  bool canChangeGroupPhoto(String chatId) => _photoRooms(chatId).isNotEmpty;

  @override
  Future<void> setGroupPhoto(String chatId, Uint8List? png) async {
    final rooms = _photoRooms(chatId);
    if (rooms.isEmpty) {
      throw StateError('No room behind $chatId takes a new picture');
    }
    final url = png == null
        ? null
        : await _client.uploadContent(
            png,
            filename: 'group-photo.png',
            contentType: 'image/png',
          );
    final content = roomAvatarContent(url, size: png?.length);
    GroupPhotoRejectedException? refused;
    for (final room in rooms) {
      Future<String?> send() =>
          _client.setRoomStateWithKey(room.id, kRoomAvatarType, '', content);
      final network = _networkOf(room);
      // A plain Matrix room took it the moment the homeserver did.
      if (network == ChatNetwork.matrix) {
        await send();
        continue;
      }
      final status = (await _sendAwaitingBridge(
        room,
        send,
        window: _bridgeVerdictWindow,
      )).status;
      final outcome = status['status'];
      if (outcome == 'FAIL' || outcome == 'RETRIABLE') {
        refused ??= GroupPhotoRejectedException(
          network,
          reason: (status['message'] ?? status['reason'])?.toString(),
        );
      }
    }
    if (refused != null) throw refused;
  }

  Iterable<sdk.Room> _roomsOf(String chatId) {
    final chat = _chatById[chatId];
    if (chat == null) return const [];
    return chat.roomIds.map(_client.getRoomById).whereType<sdk.Room>();
  }

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;
    try {
      final event = await room.getEventById(eventId);
      if (event == null) return null;

      // A thumbnail request for an event that has no thumbnail falls back, in
      // the SDK, to the attachment itself. Whether that is a preview or a
      // waste of megabytes depends on what the file is — see
      // [attachmentServesAsThumbnail], which knows about stickers as well as
      // about films. Nothing is the better answer when it is not: the caller
      // draws a poster instead.
      if (thumbnail &&
          (!event.hasThumbnail || _recoveredMedia.containsKey(eventId)) &&
          !attachmentServesAsThumbnail(
            messageType: event.messageType,
            mimetype: event.attachmentMimetype,
          )) {
        return null;
      }

      final recovered = _recoveredMedia[eventId];
      if (recovered != null) return await _downloadRecovered(recovered);

      final file = await event.downloadAndDecryptAttachment(
        getThumbnail: thumbnail,
      );
      return Uint8List.fromList(file.bytes);
    } on Object catch (error) {
      // Object, not Exception: the SDK throws bare *strings* for several of
      // its refusals ("This event hasn't any attachment or thumbnail."), and
      // an `on Exception` let those sail through as unhandled async errors.
      // A missing or undecryptable attachment renders as a placeholder rather
      // than taking the timeline down — but the reason is worth one log line.
      debugPrint('weft: attachment $eventId failed: $error');
      return null;
    }
  }

  @override
  Future<AttachmentLocation?> attachmentLocation(
    String roomId,
    String eventId,
  ) async {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;

    try {
      final recovered = _recoveredMedia[eventId];
      if (recovered != null) return _plainLocation(recovered);
      final event = await room.getEventById(eventId);
      if (event == null) return null;
      // An encrypted attachment's mxc URI addresses ciphertext. It is still
      // fetched like any other file — to disk, resumably — and the location
      // carries the key to open it once every byte is there.
      final cipher = encryptedAttachmentOf(event.content);
      if (cipher != null) {
        final url = mxcToDownloadUrl(
          _client,
          cipher.mxc,
          authenticatedMedia: _authenticatedMedia,
        );
        final parsed = url == null ? null : Uri.tryParse(url);
        if (parsed == null) return null;
        final native = _client.nativeImplementations;
        return AttachmentLocation(
          url: parsed,
          headers: mediaAuthHeadersFor(_client, parsed) ?? const {},
          decrypt: (ciphertext) async => native.decryptFile(
            sdk.EncryptedFile(
              data: ciphertext,
              k: cipher.key,
              iv: cipher.iv,
              sha256: cipher.sha256,
            ),
          ),
        );
      }
      // In an encrypted room, an event with neither key material nor a plain
      // `url` is one this device could not decrypt; the bytes path says so.
      final mxc = event.content['url'];
      if (mxc is! String) return null;

      return _plainLocation(mxc);
    } on Object catch (error) {
      // Same string-throw hazard as [attachmentBytes].
      debugPrint('weft: attachment location $eventId failed: $error');
      return null;
    }
  }

  AttachmentLocation? _plainLocation(String mxc) {
    final url = mxcToDownloadUrl(
      _client,
      mxc,
      authenticatedMedia: _authenticatedMedia,
    );
    final parsed = url == null ? null : Uri.tryParse(url);
    if (parsed == null) return null;

    // Read per call rather than captured: the SDK refreshes access tokens
    // underneath us, and a saved download that 401s ten minutes into a film
    // is the failure this avoids.
    return AttachmentLocation(
      url: parsed,
      headers: mediaAuthHeadersFor(_client, parsed) ?? const {},
    );
  }

  /// Addresses of attachments the server no longer had, by event id. Kept for
  /// the session only: the bridge remembers them and answers again at once.
  final Map<String, String> _recoveredMedia = {};

  Future<Uint8List?> _downloadRecovered(String mxc) async {
    final location = _plainLocation(mxc);
    if (location == null) return null;
    final response = await _client.httpClient.get(
      location.url,
      headers: location.headers,
    );
    return response.statusCode == 200 ? response.bodyBytes : null;
  }

  @override
  Future<MediaAvailability> probeMedia(String roomId, String eventId) async {
    final location = await attachmentLocation(roomId, eventId);
    if (location == null) return MediaAvailability.unknown;
    try {
      final request = http.Request('GET', location.url)
        ..headers.addAll(location.headers);
      // Long enough for a bridge that has to ask the phone first.
      final response = await _client.httpClient
          .send(request)
          .timeout(const Duration(seconds: 60));
      // Only the status matters; the file itself is fetched when it is shown.
      unawaited(response.stream.listen((_) {}).cancel());
      return switch (response.statusCode) {
        >= 200 && < 300 => MediaAvailability.available,
        404 || 410 => MediaAvailability.missing,
        _ => MediaAvailability.unknown,
      };
    } on Object catch (error) {
      debugPrint('weft: could not look for attachment $eventId: $error');
      return MediaAvailability.unknown;
    }
  }

  @override
  Future<MediaAvailability> useRecoveredMedia(
    String roomId,
    String eventId,
    String mxc,
  ) async {
    _recoveredMedia[eventId] = mxc;
    final found = await probeMedia(roomId, eventId);
    if (found != MediaAvailability.available) _recoveredMedia.remove(eventId);
    return found;
  }

  @override
  Future<MessengerPlace?> messengerPlaceOf(
    String roomId,
    String eventId,
  ) async {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;
    final network = _networkOf(room);
    final portal = portalOf(room, network);
    if (portal == null) return null;
    Map<String, Object?> content = const {};
    try {
      content = (await room.getEventById(eventId))?.content ?? const {};
    } on Object catch (error) {
      // The chat can still be opened without the message.
      debugPrint('weft: could not read message: ${error.runtimeType}');
    }
    final url = content['external_url'];
    final media = content['url'] ?? encryptedAttachmentOf(content)?.mxc;
    return MessengerPlace(
      chatId: portal.chatId,
      spaceId: portal.spaceId,
      phone: portal.group ? null : await _phoneForPlace(room, network),
      messageUrl: url is String ? url : null,
      mediaUri: media is String ? media : null,
    );
  }

  /// The number of the person [room] is a chat with, where [network] opens a
  /// chat by number. Looks in the person's profile on the server if the id
  /// does not say it.
  Future<String?> _phoneForPlace(sdk.Room room, ChatNetwork network) async {
    const byNumber = {
      ChatNetwork.signal,
      ChatNetwork.whatsapp,
      ChatNetwork.telegram,
      ChatNetwork.gmessages,
    };
    if (!byNumber.contains(network)) return null;
    final peerId = _peerOf(room);
    // Only the bridge's stand-ins: anybody else may put any number into their
    // name or profile.
    if (peerId == null ||
        !isBridgeAccount(peerId, network, ownId: _client.userID, bot: false)) {
      return null;
    }
    final known =
        phoneOfPortal(room) ??
        phoneFromRemoteId(network, _remoteIdFor(peerId, network)) ??
        _statedPhones[peerId] ??
        _graph.handleFor(peerId)?.phoneE164;
    if (known != null) return known;
    try {
      final phone = _statedPhone(await _client.getUserProfile(peerId));
      if (phone != null) _statedPhones[peerId] = phone;
      return phone;
    } on Object catch (error) {
      debugPrint('weft: profile fetch failed: ${error.runtimeType}');
      return null;
    }
  }

  // --------------------------------------------------------------- send path

  /// Built on first use, not in the constructor: a session that never sends a
  /// file should not open a transport, and the transport caches a homeserver
  /// probe it would otherwise make for nothing.
  MatrixAttachmentTransport? _transportOverride;
  UploadQueue? _queue;
  StreamSubscription<List<UploadTask>>? _uploadSub;

  /// Thumbnails already uploaded, keyed by their attachment's task id.
  ///
  /// Present with a null value means "tried, no preview" — a video, a photo the
  /// spec suppressed, bytes that would not decode. Retrying the attachment must
  /// not put a second copy of the preview on the media repo.
  final Map<String, MatrixThumbnailUpload?> _thumbnails = {};

  /// A video's shape and length, read from the whole file once it is in
  /// memory for upload, keyed like [_thumbnails]. The plan only ever saw the
  /// header slice, and a phone's recording keeps both at the end.
  final Map<String, ({MediaDimensions? dimensions, int? durationMs})>
  _measured = {};

  /// Rooms with a dispatch loop running, so two queue updates arriving during
  /// one `sendEvent` cannot send the same event twice.
  final Set<String> _dispatching = {};

  /// Uploads whose *event* send failed. See [dispatchableUploads].
  final Set<String> _undispatchable = {};

  MatrixAttachmentTransport get _transport =>
      _transportOverride ??= MatrixAttachmentTransport.forClient(
        _client,
        backgroundUploader: NativeBackgroundUploader.isSupportedHere
            ? NativeBackgroundUploader()
            : null,
      );

  UploadQueue get _uploads {
    final existing = _queue;
    if (existing != null) return existing;

    final queue = UploadQueue(
      transport: _PreUploadedTransport(
        _transport,
        _preUploaded,
        onCancel: _shrinker.cancel,
        answers: _serverAnswers,
      ),
    );
    _uploadSub = queue.updates.listen(_onUploadsChanged);
    return _queue = queue;
  }

  @override
  Future<void> sendAttachment(
    String chatId,
    AttachmentSource source, {
    ChatNetwork? via,
    bool isVoiceNote = false,
    int? durationMs,
    String? caption,
  }) async {
    final target = _sendSource(chatId, via: via);
    // Refused rather than silently rerouted to another leg. Sending an MMS
    // means encoding a PDU, which Android does not expose — the same gap that
    // stops incoming MMS being retrieved — and a photo that quietly went out
    // over WhatsApp instead is worse than one that did not go.
    if (target.network == ChatNetwork.sms) {
      throw StateError('Sennit cannot send MMS attachments yet');
    }
    final room = _roomFor(target);

    // On screen straight away. Scaling a camera photo down and asking the
    // server for its limit take seconds on a phone, and the user used to look
    // at an empty chat for all of them, as if nothing had been sent. This plan
    // is the file as picked; the task's loader swaps in the one it goes as.
    final provisional = planUpload(
      source,
      encrypted: room.encrypted,
      // Unknown here: the limit is checked once the file is ready.
      maxUploadBytes: 0,
      isVoiceNote: isVoiceNote,
      durationMs: durationMs,
      caption: caption,
    );
    if (provisional is UploadRejection) {
      throw AttachmentRejectedException(provisional);
    }

    // Started while the caption was written: the scaled-down copy is already
    // made, and the upload is done or under way. Only for the same room, and
    // never for a voice note, whose plan carries what the recorder knew.
    final prepared = _prepared.remove(source);
    final usable =
        prepared != null &&
        prepared.roomId == room.id &&
        !isVoiceNote &&
        durationMs == null;
    if (prepared != null && !usable) _dropPrepared(prepared);

    // What an earlier run left goes first, and keeps its place.
    await _restored;

    // The id is allocated here rather than by the queue because the payload
    // loader needs it before `enqueue` returns: it is what the thumbnail's own
    // upload is keyed to, and therefore what one `cancel` has to reach. The
    // message goes out under it too, so that it can only go out once.
    final taskId = _client.generateUniqueTransactionId();
    // Written down before anything else: from here on it is not lost.
    final plan = provisional as UploadPlan;
    final file = OutgoingFile(
      id: taskId,
      account: _client.userID ?? '',
      roomId: room.id,
      network: target.network,
      from: source.filename,
      name: source.basename,
      sizeBytes: source.sizeBytes,
      mimeType: plan.mimeType,
      quality: source.quality,
      asFile: source.asFile,
      isVoiceNote: isVoiceNote,
      durationMs: durationMs,
      caption: plan.caption,
      sentAt: clock.now(),
    );
    if (_outbox != null) _asSent[taskId] = file;
    var fits = true;
    try {
      _outbox?.add(file);
    } on Object catch (error) {
      if (!_isFull(error)) rethrow;
      fits = false;
      _unwritten[taskId] = file;
    }
    _enqueueFile(
      taskId,
      source,
      plan: plan,
      roomId: room.id,
      network: target.network,
      prepared: usable ? prepared : null,
      problem: fits ? null : UploadProblem.noSpace,
    );
    // Returns on acceptance, not on arrival: awaiting the bytes here would put
    // a twenty-photo share through the picker one file at a time. But with a
    // copy: whoever picked the file may delete it now.
    if (fits) await _keepFile(taskId, source).then((_) {}, onError: (_) {});
  }

  /// Puts [source] into the upload queue as [taskId].
  ///
  /// One [fromBefore] this run waits for a sync: only then is it known whether
  /// the chat is still there, and what it is. One with a [problem], or
  /// [failed] before, waits for the user.
  void _enqueueFile(
    String taskId,
    AttachmentSource source, {
    required UploadPlan plan,
    required String roomId,
    required ChatNetwork network,
    _PreparedUpload? prepared,
    bool fromBefore = false,
    bool failed = false,
    UploadProblem? problem,
  }) {
    _pickedPaths[taskId] = source.filename;
    _uploads.enqueue(
      plan,
      roomId: roomId,
      id: taskId,
      failed: failed || problem != null,
      problem: problem,
      loadPayload: () => _naming(() async {
        if (_unwritten[taskId] case final file?) {
          _outbox?.add(file);
          _unwritten.remove(taskId);
        }
        if (_outbox?.has(taskId) == false) {
          // Another window had it too, and was faster.
          _dropUpload(taskId, elsewhere: true);
          throw const UploadNotReadyException();
        }
        if (fromBefore && !_synced) throw const UploadNotReadyException();
        if (_outbox?.find(taskId) case final file?
            when file.account != (_client.userID ?? '')) {
          // Nobody was signed in when it was put back, and now somebody else.
          _dropUpload(taskId);
          throw const UploadNotReadyException();
        }
        // Tried again after the device slept for a day, say.
        if (_outbox?.find(taskId)?.isTooOld ?? false) {
          _sayTooOld(1);
          throw const UploadProblemException(UploadProblem.tooOld);
        }
        final room = _client.getRoomById(roomId);
        // [_dropGoneChats] says so.
        if (room == null) throw const UploadNotReadyException();
        final file = await _keepFile(taskId, source);
        final encrypted = await _encryptsFiles(room, taskId);
        _noteBegun(taskId);
        // Got ready before the room was encrypted, or known to be.
        if (_uploads.task(taskId) case final task?
            when _readying.containsKey(taskId) &&
                task.plan.encrypted != encrypted) {
          _releaseSmaller(taskId);
          _thumbnails.remove(taskId);
          _preUploaded.remove(taskId);
        }
        // Once per task: a retry reuses the smaller copy and its plan.
        final ready = await (_readying[taskId] ??=
            _readyUpload(
              file,
              room: room,
              network: network,
              taskId: taskId,
              prepared: prepared,
              isVoiceNote: plan.isVoiceNote,
              durationMs: plan.durationMs,
              caption: plan.caption,
            ).catchError((Object error) {
              _readying.remove(taskId);
              throw error;
            }));
        _uploads.replacePlan(taskId, ready.plan);
        final early = ready.early;
        return early == null
            ? _loadPayload(ready.plan, taskId)
            : _loadPreparedPayload(ready.plan, taskId, early);
      }),
    );
  }

  // ── Attachments that outlive the app ────────────────────────────────────

  /// Done once the files an earlier run left are in the queue.
  Future<void> _restored = Future.value();

  StreamSubscription<WeftSessionState>? _signedOutSub;

  /// Whether a sync has come through in this run.
  bool _synced = false;

  /// Sennit's own copies of the files being sent, by task id.
  final Map<String, Future<AttachmentSource>> _kept = {};

  /// The same by what was picked: one file for ten chats is copied once.
  final Expando<Future<AttachmentSource>> _copies = Expando('kept file');

  /// Done once the copies begun so far are made.
  Future<void> _copying = Future.value();

  final _leftBehind = StreamController<int>();

  /// How many attachments were given up because their chat is gone, each time
  /// that happens. Kept until somebody listens.
  Stream<int> get filesLeftBehind => _leftBehind.stream;

  final _tooOld = StreamController<int>();

  /// How many attachments no longer go out by themselves because they waited
  /// for more than [kOutgoingMaxAge], each time that happens. Kept until
  /// somebody listens.
  Stream<int> get filesTooOld => _tooOld.stream;

  /// Files the disk was too full to write down, by task id.
  final Map<String, OutgoingFile> _unwritten = {};

  /// The files sent in this run as they were written down, by task id.
  final Map<String, OutgoingFile> _asSent = {};

  /// [source] as Sennit's own copy, so that it is there until it is sent,
  /// whatever happens to the one that was picked.
  Future<AttachmentSource> _keepFile(String taskId, AttachmentSource source) =>
      _outbox == null
      ? Future.value(source)
      : _kept[taskId] ??= _keep(taskId, source);

  Future<AttachmentSource> _keep(String taskId, AttachmentSource source) async {
    try {
      final file = await _copyOf(source);
      final path = file.filename;
      if (_uploads.task(taskId) == null) {
        // Given up meanwhile.
        if (!identical(file, source)) _releaseCopy(path);
        return file;
      }
      if (!identical(file, source)) _pickedPaths[taskId] = path;
      final name = await _shrinker.nameOf(path);
      if (name != null) {
        final bytes = await File(path).length();
        if (!_closed) _outbox?.copied(taskId, name, bytes);
      }
      return file;
    } on Object catch (error) {
      if (error is PathNotFoundException || _isFull(error)) {
        // Another try copies again.
        _kept.remove(taskId)?.ignore();
        rethrow;
      }
      // It can still be sent from where it is.
      debugPrint('weft: attachment not copied: ${error.runtimeType}');
      return source;
    }
  }

  Future<AttachmentSource> _copyOf(AttachmentSource source) async {
    final made = _copies[source];
    if (made != null) {
      try {
        final copy = await made;
        // Not one that is being deleted this moment.
        if ((identical(copy, source) || _releasable.contains(copy.filename)) &&
            File(copy.filename).existsSync()) {
          return copy;
        }
      } on Object {
        // Tried again below.
      }
    }
    // One after the other, like the files they are of.
    final before = _copying;
    final done = Completer<void>();
    _copying = done.future;
    return _copies[source] = () async {
      final String path;
      try {
        await before;
        path = await _shrinker.keep(source.filename);
      } finally {
        done.complete();
      }
      if (path == source.filename) return source;
      _releasable.add(path);
      return AttachmentSource(
        filename: path,
        sizeBytes: source.sizeBytes,
        header: source.header,
        declaredMimeType: source.declaredMimeType,
        quality: source.quality,
        asFile: source.asFile,
      );
    }();
  }

  /// Puts back what an earlier run could not finish, in its order.
  Future<void> _restoreFiles() async {
    final outbox = _outbox!;
    unawaited(deleteOldOutgoingMedia());
    try {
      final files = <OutgoingFile>[];
      for (final file in outbox.all) {
        if (file.stopped == OutgoingStop.cancelled) {
          outbox.drop(file.id);
        } else {
          files.add(file);
        }
      }
      await _shrinker.sweep(
        keep: {
          for (final file in files)
            // Picked into the folder, and ended before that was noted.
            ?(file.copy ?? await _shrinker.nameOf(file.from)),
        },
      );
      await _restoreEach(outbox, files);
      // The first sync may have been faster.
      if (_synced && !_disposed) _dropGoneChats();
    } on Object catch (error) {
      debugPrint('weft: attachments not restored: ${error.runtimeType}');
    }
  }

  /// Puts [files] into the queue, and says how many of them are too old now.
  Future<void> _restoreEach(
    AttachmentOutbox outbox,
    List<OutgoingFile> files,
  ) async {
    var old = 0;
    for (final file in files) {
      if (_disposed) return;
      await _restoreFile(outbox, file);
      if (file.stopped == null &&
          _queue?.task(file.id)?.problem == UploadProblem.tooOld) {
        old++;
      }
    }
    _sayTooOld(old);
  }

  void _sayTooOld(int count) {
    if (count > 0 && !_tooOld.isClosed) _tooOld.add(count);
  }

  /// Takes over what another window wrote down since. On Windows and Linux
  /// Sennit can be started twice, and the one that sent it may be gone. While
  /// both are there both send it, under the same transaction id: it arrives
  /// once.
  Future<void> _lookAgain() async {
    final outbox = _outbox;
    if (outbox == null || _lookingAgain) return;
    _lookingAgain = true;
    try {
      await _restored;
      if (_closed) return;
      final files = [
        for (final file in outbox.all)
          if (file.stopped != OutgoingStop.cancelled &&
              _uploads.task(file.id) == null)
            file,
      ];
      if (files.isNotEmpty) await _restoreEach(outbox, files);
    } on Object catch (error) {
      debugPrint('weft: attachments not looked up: ${error.runtimeType}');
    } finally {
      _lookingAgain = false;
    }
  }

  bool _lookingAgain = false;

  /// Leaves the files that waited too long to the user.
  void _giveUpOld() {
    final outbox = _outbox;
    if (outbox == null || _closed) return;
    final idle = {
      for (final task in _queue?.tasks ?? const <UploadTask>[])
        if (!task.isTerminal && !task.state.isActive) task.id,
    };
    if (idle.isEmpty) return;
    var old = 0;
    for (final file in outbox.all) {
      if (idle.contains(file.id) &&
          file.isTooOld &&
          _uploads.giveUp(file.id, UploadProblem.tooOld)) {
        old++;
      }
    }
    _sayTooOld(old);
  }

  Future<void> _restoreFile(AttachmentOutbox outbox, OutgoingFile file) async {
    final own = _client.userID;
    final room = _client.getRoomById(file.roomId);
    // The message is written down already: the send queue has it from here.
    if (own != null && own != file.account ||
        room != null && await _knownSend(room, file.id) != null) {
      if (_disposed) return;
      outbox.drop(file.id);
      if (file.copy case final copy?) {
        _releaseCopy(await _shrinker.pathOf(copy));
      }
      return;
    }
    final copy = file.copy;
    final path = copy == null ? file.from : await _shrinker.pathOf(copy);
    AttachmentSource? source;
    try {
      source = await attachmentSourceForFile(
        XFile(path, mimeType: file.mimeType),
      );
    } on Object {
      // Said below.
    }
    var problem = file.stopped == null && file.isTooOld
        ? UploadProblem.tooOld
        : file.problem;
    if (source == null ||
        source.sizeBytes == 0 ||
        copy != null &&
            file.copyBytes != null &&
            source.sizeBytes != file.copyBytes) {
      // Not there, or not all of it: a power cut can do that.
      problem = UploadProblem.fileGone;
      source = AttachmentSource(
        filename: file.name,
        sizeBytes: file.sizeBytes,
        header: Uint8List(0),
        declaredMimeType: file.mimeType,
      );
    }
    if (_disposed || _uploads.task(file.id) != null) return;
    final plan = planUpload(
      source.sentAs(quality: file.quality, asFile: file.asFile),
      encrypted: room?.encrypted ?? false,
      maxUploadBytes: 0,
      isVoiceNote: file.isVoiceNote,
      durationMs: file.durationMs,
      caption: file.caption,
    );
    if (plan is! UploadPlan) {
      // It was empty when it was sent, which is refused then.
      outbox.drop(file.id);
      return;
    }
    // Nobody but this entry knows a file picked into the folder any more.
    if (copy != null || await _shrinker.nameOf(path) != null) {
      _releasable.add(path);
    }
    _enqueueFile(
      file.id,
      plan.source,
      plan: plan,
      roomId: file.roomId,
      network: file.network,
      fromBefore: true,
      // One that ended the app each time is not tried again by itself.
      failed: file.stopped != null || file.starts >= kOutgoingMaxStarts,
      problem: problem,
    );
    _pickedPaths[file.id] = path;
  }

  /// Runs a loader, with what is wrong on this device in the queue's words.
  Future<T> _naming<T>(Future<T> Function() work) async {
    try {
      return await work();
    } on PathNotFoundException {
      throw const UploadProblemException(UploadProblem.fileGone);
    } on Object catch (error) {
      if (!_isFull(error)) rethrow;
      throw const UploadProblemException(UploadProblem.noSpace);
    }
  }

  /// Whether [error] is a full disk, from the file system or from SQLite.
  static bool _isFull(Object error) => error is FileSystemException
      ? isNoSpace(error.osError)
      : '$error'.contains('database or disk is full');

  /// Writes down which files wait for the user now, and which go on.
  void _noteFiles(List<UploadTask> tasks) {
    final outbox = _outbox;
    if (outbox == null || _closed) return;
    for (final task in tasks) {
      try {
        // This run lived to see the end of it.
        if (_begun.contains(task.id) &&
            !(_uploads.task(task.id)?.state.isActive ?? false)) {
          _begun.remove(task.id);
          outbox.ended(task.id);
        }
        if (_noted[task.id] == task.state) continue;
        _noted[task.id] = task.state;
        final stop = switch (task.state) {
          UploadState.failed => OutgoingStop.failed,
          UploadState.cancelled => OutgoingStop.cancelled,
          // Only the user sets it going again: see [_noteAgain]. Another
          // window may have cancelled it.
          _ => null,
        };
        if (stop != null) outbox.settle(task.id, stop, task.problem);
      } on Object catch (error) {
        // Then it is tried again by itself after a restart.
        debugPrint('weft: attachment not noted: ${error.runtimeType}');
      }
    }
  }

  /// Notes that the app is about to read [taskId], which may end it.
  void _noteBegun(String taskId) {
    if (_closed || _begun.contains(taskId)) return;
    try {
      _outbox?.begun(taskId);
      _begun.add(taskId);
    } on Object catch (error) {
      debugPrint('weft: attachment not noted: ${error.runtimeType}');
    }
  }

  /// The files being read or uploaded, as written down.
  final Set<String> _begun = {};

  /// Notes that the user sends [taskId] again.
  void _noteAgain(String taskId) {
    final outbox = _outbox;
    if (outbox == null || _closed) return;
    _noted.remove(taskId);
    try {
      if (outbox.has(taskId)) {
        outbox.again(taskId);
      } else if (_asSent[taskId] case final file?) {
        // Another start cleared it away. The loader writes it down.
        _unwritten[taskId] = file;
      }
    } on Object catch (error) {
      debugPrint('weft: attachment not noted: ${error.runtimeType}');
    }
    final path = _pickedPaths[taskId];
    // Gone with its entry, perhaps: copied again if the picked one is there.
    if (path != null && !File(path).existsSync()) {
      _kept.remove(taskId)?.ignore();
      _releaseSmaller(taskId);
      _thumbnails.remove(taskId);
      _preUploaded.remove(taskId);
    }
  }

  /// The state each task was last written down in.
  final Map<String, UploadState> _noted = {};

  /// Gives up the files for chats the user is no longer in, and says so: there
  /// is no chat left to show it in.
  void _dropGoneChats() {
    var gone = 0;
    for (final task in _queue?.tasks ?? const <UploadTask>[]) {
      final room = _client.getRoomById(task.roomId);
      if (room != null &&
          room.membership != sdk.Membership.leave &&
          room.membership != sdk.Membership.ban) {
        continue;
      }
      _dropUpload(task.id);
      gone++;
    }
    if (gone > 0 && !_leftBehind.isClosed) _leftBehind.add(gone);
  }

  /// Stops the upload [taskId] and forgets it. One another window sent or
  /// cancelled ([elsewhere]) is only forgotten here: the rest is up to that
  /// window.
  void _dropUpload(String taskId, {bool elsewhere = false}) {
    _uploads.cancel(taskId);
    _forgetUpload(taskId, elsewhere: elsewhere);
  }

  /// Stops and forgets every attachment, for an account that leaves this
  /// device: nothing of it may go out through the next one.
  void _forgetUploads() {
    for (final task in _queue?.tasks ?? const <UploadTask>[]) {
      _dropUpload(task.id);
    }
  }

  /// [encryptsFiles], in the queue's words: no answer and a room that is not
  /// synced leave the file waiting, with nothing uploaded. Not for ever: once
  /// that took too long with a connection, the file has failed.
  Future<bool> _encryptsFiles(sdk.Room room, String taskId) async {
    try {
      final encrypted = await encryptsFiles(room);
      // A plain room was asked about just now. Without a connection an
      // encrypted one has to wait just the same.
      if (encrypted) await _askServer();
      _fileWaits.remove(taskId);
      return encrypted;
    } on sdk.MatrixException catch (error) {
      // An expired token is renewed by the next sync.
      if (error.error == sdk.MatrixError.M_UNKNOWN_TOKEN) {
        throw const UploadNotReadyException();
      }
      throw const AttachmentTransportException(
        'The server had a problem storing this file.',
      );
    } on Object {
      final waited = _fileWaits[taskId] ??= Stopwatch();
      if (_reachable) waited.start();
      final givenUp = _reachable && waited.elapsed >= roomSyncWaitOf(_client);
      // Tried again by hand, it has the whole time again.
      if (givenUp) _fileWaits.remove(taskId);
      throw UploadNotReadyException(givenUp: givenUp);
    }
  }

  /// Throws unless the server answers, whatever it says.
  Future<void> _askServer() async {
    try {
      await _client
          .request(sdk.RequestType.GET, '/client/versions')
          .timeout(const Duration(seconds: 10));
    } on sdk.MatrixException {
      // An answer too.
    }
  }

  Future<bool> _serverAnswers() async {
    try {
      await _askServer();
      return true;
    } on Object {
      return false;
    }
  }

  /// How long files have waited to be prepared, by task id. Stands still
  /// without a connection.
  final Map<String, Stopwatch> _fileWaits = {};

  /// Files got ready for their uploads, by task id. Taken away by a cancel,
  /// which deletes the smaller video this may point at.
  final Map<String, Future<_ReadyUpload>> _readying = {};

  /// Uploads the user sent again another way after they failed: true for
  /// smaller, false for full size. See [resendUpload].
  final Map<String, bool> _resendSmaller = {};

  /// The file as it will go: made smaller, planned against what the server
  /// and the messenger take, and with the upload the preview sheet started,
  /// when one did and it is still good for this plan. Throws
  /// [UploadRejectedException] for a file that cannot go at all, and
  /// [MediaShrinkException] for a video that could not be made smaller.
  Future<_ReadyUpload> _readyUpload(
    AttachmentSource source, {
    required sdk.Room room,
    required ChatNetwork network,
    required String taskId,
    required _PreparedUpload? prepared,
    required bool isVoiceNote,
    required int? durationMs,
    required String? caption,
  }) async {
    final again = _resendSmaller[taskId];
    final early = again == null ? prepared : null;
    final planned = early == null ? null : await early.planned;
    if (prepared != null && planned == null) _dropPrepared(prepared);
    final _MediaRoute route;
    final AttachmentSource ready;
    if (planned != null) {
      route = planned.route;
      ready = planned.source;
    } else {
      // Sent again because it was too large: at the standard quality, which
      // goes as far below it as the limit asks.
      final chosen = again == true
          ? source.sentAs(quality: MediaQuality.standard)
          : source;
      route = await _routeFor(chosen, room, network, isVoiceNote: isVoiceNote);
      ready = await _shrinkForSending(
        chosen,
        route,
        taskId: taskId,
        fullSize: again == false,
      );
    }

    // Every branch of the decision belongs to `weft_attachments`; this
    // supplies only the two things it cannot know — whether the destination
    // room is encrypted, and what is accepted there.
    final decision = planUpload(
      ready,
      encrypted: room.encrypted,
      maxUploadBytes: route.limitBytes ?? 0,
      isVoiceNote: isVoiceNote,
      durationMs: durationMs,
      caption: caption,
    );
    if (decision is UploadRejection) {
      if (planned != null) _dropPrepared(prepared!);
      throw UploadRejectedException(
        decision.reason != UploadRejectionReason.tooLarge
            ? decision
            : UploadRejection(
                reason: decision.reason,
                message: decision.message,
                sizeBytes: decision.sizeBytes,
                limitBytes: decision.limitBytes,
                network: route.limitingNetwork,
                // Only when nothing was tried yet.
                canShrink:
                    again == null &&
                    _keepsMetadata(source) &&
                    _canShrink(source),
              ),
      );
    }
    final plan = decision as UploadPlan;
    final uploaded = planned != null && plan.encrypted == planned.plan.encrypted
        ? prepared!.uploaded
        : null;
    if (planned != null && uploaded == null) _dropPrepared(prepared!);
    return _ReadyUpload(plan: plan, early: uploaded);
  }

  /// What applies to [source] on its way to [room].
  Future<_MediaRoute> _routeFor(
    AttachmentSource source,
    sdk.Room room,
    ChatNetwork network, {
    bool isVoiceNote = false,
  }) async => _MediaRoute(
    network: network,
    quality: _qualityOf(source),
    limit: mediaLimitFor(
      network,
      source.asFile
          ? MessageKind.file
          : messageKindFor(sniffMimeType(source), isVoiceNote: isVoiceNote),
      features: [
        for (final state
            in room.states[roomFeaturesStateType]?.values ??
                const <sdk.Event>[])
          state.content,
      ],
    ),
    maxUploadBytes: await _transport.maxUploadBytes(),
  );

  /// The quality [source] goes at: the one chosen for it, else the setting.
  MediaQuality _qualityOf(AttachmentSource source) =>
      source.quality ??
      MediaQuality.fromId(_settings?.getString(WeftSettings.mediaQuality));

  /// Whether [source] goes out in its own bytes, everything the camera wrote
  /// about it included.
  bool _keepsMetadata(AttachmentSource source) =>
      source.asFile || _qualityOf(source) == MediaQuality.original;

  /// Whether there is a smaller version of [source] to be had.
  bool _canShrink(AttachmentSource source) =>
      isShrinkablePhoto(source) ||
      (shrinksVideos &&
          messageKindFor(sniffMimeType(source)) == MessageKind.video);

  @override
  bool get shrinksVideos => _shrinker.shrinksVideos;

  @override
  Future<MediaForecast> forecastAttachment(
    String chatId,
    AttachmentSource source,
  ) async {
    final target = _sendSource(chatId);
    final route = await _routeFor(source, _roomFor(target), target.network);
    MediaForecast forecast(int sizeBytes, {bool estimated = false}) =>
        MediaForecast(
          sizeBytes: sizeBytes,
          estimated: estimated,
          limitBytes: route.limitBytes,
          network: route.limitingNetwork,
          canShrink:
              _canShrink(source) &&
              (source.asFile || route.quality == MediaQuality.original),
        );

    if (!source.asFile &&
        messageKindFor(sniffMimeType(source)) == MessageKind.video) {
      final plan = await _planVideo(source, route);
      return plan == null
          ? forecast(source.sizeBytes)
          : forecast(
              math.min(plan.estimatedBytes, source.sizeBytes),
              estimated: true,
            );
    }
    final ready = await _shrinkForSending(source, route);
    return forecast(ready.sizeBytes);
  }

  @override
  Future<void> resendUpload(String taskId, {required bool smaller}) async {
    _resendSmaller[taskId] = smaller;
    _retry(taskId);
  }

  @override
  void releaseAttachments(Iterable<AttachmentSource> sources) {
    for (final source in sources) {
      final path = source.filename;
      if (_pickedPaths.containsValue(path)) {
        _releasable.add(path);
      } else {
        unawaited(_shrinker.release(path));
      }
    }
  }

  /// Uploads started from the preview sheet, by the source the user picked.
  ///
  /// Identity, not equality: two picks of the same file are two sends, and
  /// only the object the sheet hands back to [sendAttachment] is this one.
  final Map<AttachmentSource, _PreparedUpload> _prepared = Map.identity();

  /// The `mxc://` URI an upload task should report instead of uploading, by
  /// task id: set by [_loadPreparedPayload], taken by [_PreUploadedTransport].
  final Map<String, String> _preUploaded = {};

  int _nextPreparedId = 0;

  /// Early uploads discarded before they finished, by upload id. Checked
  /// before each step, because the transport forgets a cancellation that
  /// arrives before its upload has begun.
  final Set<String> _droppedPrepared = {};

  @override
  void prepareAttachments(String chatId, List<AttachmentSource> sources) {
    final ChatSource target;
    final sdk.Room room;
    try {
      target = _sendSource(chatId);
      if (target.network == ChatNetwork.sms) return;
      room = _roomFor(target);
    } on Object {
      // Nowhere to send to yet; the send will say so in its own words.
      return;
    }
    for (final source in sources) {
      if (_prepared.containsKey(source)) continue;
      final uploadId = 'prepared-${_nextPreparedId++}';
      final planned = _planPrepared(source, room, target.network);
      _prepared[source] = _PreparedUpload(
        roomId: room.id,
        uploadId: uploadId,
        planned: planned,
        uploaded: _uploadPrepared(planned, uploadId),
      );
    }
  }

  @override
  void discardPreparedAttachments(Iterable<AttachmentSource> sources) {
    for (final source in sources) {
      final prepared = _prepared.remove(source);
      if (prepared != null) _dropPrepared(prepared);
    }
  }

  void _dropPrepared(_PreparedUpload prepared) {
    _droppedPrepared.add(prepared.uploadId);
    _transport
      ..cancel(prepared.uploadId)
      ..cancel(MatrixAttachmentTransport.thumbnailUploadId(prepared.uploadId));
    _thumbnails.remove(prepared.uploadId);
    _measured.remove(prepared.uploadId);
  }

  /// The smaller copy and its plan, without a caption: the caption is
  /// only in the event, never in what is uploaded. Null when the file would
  /// be refused, which the send then reports in the usual way, and for a video
  /// that has to be made smaller first: that is minutes of work for a hot
  /// phone, and it waits until the user has decided.
  Future<_PreparedPlan?> _planPrepared(
    AttachmentSource source,
    sdk.Room room,
    ChatNetwork network,
  ) async {
    try {
      // Not early then: the send waits for it.
      await encryptsFiles(room);
      final route = await _routeFor(source, room, network);
      if (!source.asFile &&
          messageKindFor(sniffMimeType(source)) == MessageKind.video &&
          await _planVideo(source, route) != null) {
        return null;
      }
      final shrunk = await _shrinkForSending(source, route);
      final decision = planUpload(
        shrunk,
        encrypted: room.encrypted,
        maxUploadBytes: route.limitBytes ?? 0,
      );
      if (decision is! UploadPlan) return null;
      return _PreparedPlan(source: shrunk, plan: decision, route: route);
    } on Object catch (error) {
      debugPrint(
        'weft: ${describeFileForLog(source.basename)} could not be prepared: '
        '$error',
      );
      return null;
    }
  }

  /// The early upload itself: preview, payload and file, as an upload task
  /// would do them. Null on any failure, and the send then uploads again.
  Future<_PreparedResult?> _uploadPrepared(
    Future<_PreparedPlan?> planned,
    String uploadId,
  ) async {
    try {
      final ready = await planned;
      if (ready == null || _droppedPrepared.contains(uploadId)) return null;
      final payload = await _loadPayload(ready.plan, uploadId);
      if (_droppedPrepared.contains(uploadId)) return null;
      final uri = await _transport.upload(
        payload.bytes,
        mimeType: ready.plan.mimeType,
        uploadId: uploadId,
      );
      return _PreparedResult(
        uri: uri,
        file: payload.file,
        thumbnail: _thumbnails.remove(uploadId),
        measured: _measured.remove(uploadId),
      );
    } on Object catch (error) {
      debugPrint('weft: early upload $uploadId failed: $error');
      return null;
    } finally {
      _thumbnails.remove(uploadId);
      _measured.remove(uploadId);
      _droppedPrepared.remove(uploadId);
    }
  }

  /// The payload loader of a task whose upload started early: waits for it,
  /// and hands its result to the task. Falls back to the ordinary upload when
  /// the early one failed, and on a retry, which must not reuse a result the
  /// first attempt already took.
  Future<UploadPayload> _loadPreparedPayload(
    UploadPlan plan,
    String taskId,
    Future<_PreparedResult?> early,
  ) async {
    final result = await early;
    if (result == null || result.taken) return _loadPayload(plan, taskId);
    result.taken = true;
    _thumbnails[taskId] = result.thumbnail;
    if (result.measured case final measured?) _measured[taskId] = measured;
    _preUploaded[taskId] = result.uri;
    return UploadPayload(bytes: const <int>[], file: result.file);
  }

  /// [source] as it goes out: at the chosen quality and within what [route]
  /// takes, or [source] itself when it already is, or the original was asked
  /// for.
  ///
  /// [taskId] is the upload a video's progress is shown on. [fullSize] sends
  /// the video at its own size after it could not be made smaller.
  Future<AttachmentSource> _shrinkForSending(
    AttachmentSource source,
    _MediaRoute route, {
    String? taskId,
    bool fullSize = false,
  }) async {
    if (source.asFile) return source;
    return switch (messageKindFor(sniffMimeType(source))) {
      MessageKind.image => _shrinkPhoto(source, route),
      MessageKind.video when !fullSize && taskId != null => _shrinkVideo(
        source,
        route,
        taskId,
      ),
      _ => source,
    };
  }

  /// Photos already made ready, by the source they came from: the preview
  /// sheet asks first, for the size, and the send reuses what it made.
  final Expando<({ShrinkPlan? plan, Future<AttachmentSource> photo})>
  _readyPhotos = Expando('ready photo');

  Future<AttachmentSource> _shrinkPhoto(
    AttachmentSource source,
    _MediaRoute route,
  ) {
    final plan = planShrink(
      source,
      quality: route.quality,
      limit: route.limit,
      maxUploadBytes: route.maxUploadBytes,
    );
    if (plan == null && _keepsMetadata(source)) return Future.value(source);
    final made = _readyPhotos[source];
    if (made != null && made.plan == plan) return made.photo;
    final photo = _makePhoto(source, plan);
    _readyPhotos[source] = (plan: plan, photo: photo);
    return photo;
  }

  /// The photo made smaller, or, when there is nothing to gain by that, in
  /// its own pixels without the location and the rest of its metadata.
  Future<AttachmentSource> _makePhoto(
    AttachmentSource source,
    ShrinkPlan? plan,
  ) async {
    // Nothing in a GIF says where it was made, and it can be large.
    if (plan == null && sniffMimeType(source) == 'image/gif') return source;
    final Uint8List bytes;
    try {
      bytes = await _readBytes(source);
    } on Object {
      // Gone since it was picked. The upload reads it again, and says so.
      return source;
    }
    try {
      if (plan != null) {
        final shrunk = await _shrinker.photo(bytes, plan);
        if (shrunk != null &&
            isWorthShrinking(
              oldBytes: source.sizeBytes,
              newBytes: shrunk.bytes.length,
              plan: plan,
            )) {
          final name = source.basename;
          final dot = name.lastIndexOf('.');
          final stem = dot > 0 ? name.substring(0, dot) : name;
          return _sourceOf(
            shrunk.bytes,
            filename: '$stem.${shrunk.mimeType == 'image/png' ? 'png' : 'jpg'}',
            mimeType: shrunk.mimeType,
          );
        }
      }
    } on Object catch (error) {
      // Its own bytes still go, and are refused later if they are too many.
      debugPrint(
        'weft: ${describeFileForLog(source.basename)} could not be scaled '
        'down: ${error.runtimeType}',
      );
    }
    final clean = await compute(stripImageMetadata, bytes);
    if (listEquals(clean, bytes)) return source;
    return _sourceOf(
      clean,
      filename: source.filename,
      mimeType: source.declaredMimeType,
    );
  }

  /// A source that stands for [bytes] rather than for a file on disk.
  AttachmentSource _sourceOf(
    Uint8List bytes, {
    required String filename,
    required String? mimeType,
  }) {
    final source = AttachmentSource(
      filename: filename,
      sizeBytes: bytes.length,
      header: Uint8List.sublistView(
        bytes,
        0,
        math.min(bytes.length, 64 * 1024),
      ),
      declaredMimeType: mimeType,
    );
    _shrunkBytes[source] = bytes;
    return source;
  }

  /// How to make the video [source] smaller, or null when it goes as it is.
  Future<VideoShrinkPlan?> _planVideo(
    AttachmentSource source,
    _MediaRoute route,
  ) async {
    if (!shrinksVideos || route.quality == MediaQuality.original) return null;
    final info = await _shrinker.videoInfo(source.filename);
    if (info == null) return null;
    return planVideoShrink(
      info,
      sizeBytes: source.sizeBytes,
      quality: route.quality,
      maxBytes: route.limitBytes,
    );
  }

  /// Smaller videos on disk, by the upload they were made for.
  final Map<String, String> _smallerVideos = {};

  Future<AttachmentSource> _shrinkVideo(
    AttachmentSource source,
    _MediaRoute route,
    String taskId,
  ) async {
    final limit = route.limitBytes;
    final wasTooLarge = limit != null && source.sizeBytes > limit;
    var plan = await _planVideo(source, route);
    if (plan == null) return source;
    // An hour does not fit, and finding that out by encoding it takes one.
    if (limit != null && plan.estimatedBytes > limit) return source;
    // Shown from the first moment, before the encoder has said anything.
    _uploads.reportShrinking(taskId, 0);
    var smaller = await _encodeVideo(source, plan, taskId);
    if (limit != null && smaller.sizeBytes > limit) {
      // The encoder overshot. Once more, by as much lower.
      unawaited(_shrinker.release(smaller.filename));
      plan = plan.scaled(limit / smaller.sizeBytes * 0.9);
      smaller = await _encodeVideo(source, plan, taskId);
    }
    if (smaller.sizeBytes >= source.sizeBytes && !wasTooLarge) {
      unawaited(_shrinker.release(smaller.filename));
      return source;
    }
    _smallerVideos[taskId] = smaller.filename;
    return smaller;
  }

  Future<AttachmentSource> _encodeVideo(
    AttachmentSource source,
    VideoShrinkPlan plan,
    String taskId,
  ) async {
    final String path;
    try {
      path = await _shrinker.video(
        source,
        plan,
        id: taskId,
        onProgress: (fraction) => _uploads.reportShrinking(taskId, fraction),
      );
    } on MediaShrinkException catch (error) {
      debugPrint(
        'weft: ${describeFileForLog(source.basename)} could not be made '
        'smaller: $error',
      );
      rethrow;
    }
    if (_uploads.task(taskId)?.isTerminal ?? true) {
      // Cancelled as it finished.
      unawaited(_shrinker.release(path));
      throw const MediaShrinkException('cancelled');
    }
    return attachmentSourceForFile(XFile(path));
  }

  /// Deletes the smaller video made for an upload that is over.
  void _releaseSmaller(String taskId) {
    _readying.remove(taskId);
    final video = _smallerVideos.remove(taskId);
    if (video != null) unawaited(_shrinker.release(video));
  }

  /// The file each upload was asked to send, by task id.
  final Map<String, String> _pickedPaths = {};

  /// Sennit's own copies of picked files, to delete once nothing sends them.
  final Set<String> _releasable = {};

  /// Forgets everything kept for an upload nobody can ask for again.
  void _releaseUpload(String taskId, {bool elsewhere = false}) {
    _fileWaits.remove(taskId);
    _releaseSmaller(taskId);
    _resendSmaller.remove(taskId);
    _kept.remove(taskId)?.ignore();
    _noted.remove(taskId);
    _unwritten.remove(taskId);
    _asSent.remove(taskId);
    _begun.remove(taskId);
    try {
      if (!_closed && !elsewhere) _outbox?.drop(taskId);
    } on Object catch (error) {
      // The next start sees that it was sent, and tries this again.
      debugPrint('weft: attachment not forgotten: ${error.runtimeType}');
    }
    final path = _pickedPaths.remove(taskId);
    if (path != null && _releasable.contains(path)) _releaseCopy(path);
  }

  /// Deletes Sennit's own copy at [path], unless another file still to be sent
  /// is the same one.
  void _releaseCopy(String path) {
    if (_pickedPaths.containsValue(path)) return;
    try {
      final needed =
          !_closed &&
          (_outbox?.all.any((file) {
                final copy = file.copy;
                // The end of the path: the folder moves on an iPhone.
                return copy != null && path.endsWith(copy);
              }) ??
              false);
      if (needed) return;
    } on Object catch (error) {
      // The next start clears it away.
      debugPrint('weft: copy left: ${error.runtimeType}');
      return;
    }
    _releasable.remove(path);
    unawaited(_shrinker.release(path));
  }

  /// Reads the file, uploads its preview once, and encrypts what goes on the
  /// wire. Runs per attempt, inside [UploadState.hashing].
  Future<UploadPayload> _loadPayload(UploadPlan plan, String taskId) async {
    final bytes = _shrunkBytes[plan.source] ?? await _readBytes(plan.source);
    if (plan.kind == MessageKind.video && !_keepsMetadata(plan.source)) {
      // Where it was filmed. The length stays, so the plan still holds.
      blankVideoMetadata(bytes);
    }

    if (plan.kind == MessageKind.video && !_measured.containsKey(taskId)) {
      _measured[taskId] = (
        dimensions: plan.dimensions == null
            ? probeVideoDimensions(bytes)
            : null,
        durationMs: plan.durationMs == null
            ? probeVideoDurationMs(bytes)
            : null,
      );
    }

    if (!_thumbnails.containsKey(taskId)) {
      // Without a picture to scale down there is no preview, and the send
      // goes ahead without one.
      final preview = await previewSourceFor(
        plan,
        fileBytes: bytes,
        poster: _videoPoster,
      );
      _thumbnails[taskId] = preview == null
          ? null
          : await _transport.uploadThumbnail(
              plan,
              sourceBytes: preview,
              uploadId: taskId,
            );
    }

    return _transport.preparePayload(bytes, encrypted: plan.encrypted);
  }

  void _onUploadsChanged(List<UploadTask> tasks) {
    _tellSending();
    _onUploads?.call(tasks);
    _noteFiles(tasks);
    // The inbox row stands on an upload until its event is away; see
    // [_uploadPreviewFor]. Rebuilt when that changes, not on every byte.
    final live = [
      for (final t in tasks)
        if (!t.canRetry) t.id,
    ].join(',');
    _uploadSeenAt.removeWhere((id, _) => !tasks.any((t) => t.id == id));
    if (live != _liveUploads) {
      _liveUploads = live;
      _scheduleRebuild();
    }
    for (final roomId in {for (final task in tasks) task.roomId}) {
      unawaited(_dispatchRoom(roomId));
    }
  }

  /// The messages of uploads that are over, as [_onSending] is told.
  final Map<String, bool?> _fileMessages = {};

  void _tellSending() {
    _onSending?.call(
      messages: Map.of(_fileMessages),
      offline: !_reachable || !_synced,
    );
    // Told once how they ended.
    _fileMessages.removeWhere((_, out) => out != null);
  }

  /// Sends the events for every upload at the head of [roomId]'s queue that has
  /// finished, oldest first, and drops each task once its event is away.
  Future<void> _dispatchRoom(String roomId) async {
    if (!_dispatching.add(roomId)) return;
    try {
      while (true) {
        if (_disposed) return;
        // Kept as they are; [_onSyncStatus] looks again.
        final room = _client.getRoomById(roomId);
        if (room != null && await stillHoldsSends(room)) return;
        final next = dispatchableUploads(
          _uploads.tasksFor(roomId),
          blocked: _undispatchable,
        ).firstOrNull;
        if (next == null) return;
        await _sendUploadedEvent(next);
      }
    } finally {
      _dispatching.remove(roomId);
    }
  }

  Future<void> _sendUploadedEvent(UploadTask task) async {
    final room = _client.getRoomById(task.roomId);
    final uri = task.uri;
    if (room == null) {
      _dropGoneChats();
      return;
    }
    if (uri == null) {
      // A transport reported success without a URI. There is nothing to send
      // and nothing a retry would fix.
      _forgetUpload(task.id);
      return;
    }
    if (room.encrypted && !task.plan.encrypted) {
      // The room was encrypted since. Prepared and uploaded again.
      _uploads.reload(task.id);
      return;
    }

    // The last look before it goes: another window may have cancelled it, or
    // sent it and forgotten it. Or the upload took a day, asleep.
    if (_outbox case final outbox? when !_closed) {
      final file = outbox.find(task.id);
      if (file == null || file.stopped == OutgoingStop.cancelled) {
        _dropUpload(task.id, elsewhere: true);
        return;
      }
      if (file.isTooOld) {
        // The bytes are up: Send only sends the message.
        _undispatchable.add(task.id);
        _uploads.markFailed(task.id, problem: UploadProblem.tooOld);
        _sayTooOld(1);
        return;
      }
    }

    final thumbnail = _thumbnails[task.id];
    final measured = _measured[task.id];
    // Not past what still waits in this chat: it goes out behind it.
    final behind = _sendQueue.dueForRetry.any(
      (waiting) =>
          waiting.$2 == room.id &&
          waiting.$1 != task.id &&
          !_goingOut.contains(waiting.$1),
    );
    Object? failure;
    var written = false;
    try {
      final eventId = await _trackSend(
        room.id,
        (txid) => room.sendEvent(
          task.plan.toEventContent(
            uri: uri,
            file: task.file,
            thumbnailUri: thumbnail?.uri,
            thumbnailFile: thumbnail?.file,
            thumbnailSizeBytes: thumbnail?.sizeBytes,
            thumbnailDimensions: thumbnail?.dimensions,
            measuredDimensions: measured?.dimensions,
            measuredDurationMs: measured?.durationMs,
          ),
          txid: txid,
        ),
        txid: task.id,
        behind: behind,
      );
      written = eventId != null;
    } on Object catch (error) {
      failure = error;
    }
    // Written down, it is a message like any other, whatever became of it: in
    // the chat, sent again by the send queue, and with its own word for a
    // refusal. The task has done its job and would otherwise render as a
    // second bubble, with a second way to send it.
    try {
      written = written || await _knownSend(room, task.id) != null;
    } on Object catch (error) {
      failure ??= error;
    }
    // The next client finds out, from the same two places.
    if (_closes) return;
    if (written) {
      _fileMessages[task.id] = switch (_sendQueue.failures[task.id]) {
        null => true,
        SendFailure.offline => null,
        _ => false,
      };
      _forgetUpload(task.id);
      if (behind && _reachable) unawaited(_resendQueued());
      return;
    }
    // The bytes are on the server; only the event failed. The task keeps its
    // uri and key material, so [retryUpload] re-sends the event without
    // pushing a megabyte a second time, and blocking it here stops the rest
    // of the batch queueing behind a send that will not recover on its own.
    debugPrint(
      'weft: attachment event for ${task.id} failed to send: '
      '${failure.runtimeType}',
    );
    try {
      _forgetSend(task.id);
    } on Object {
      // A full disk. Without the message this says nothing.
    }
    _undispatchable.add(task.id);
    // Failed, with a retry, on screen: left as it was, the bubble said
    // "Sending…" for good.
    _uploads.markFailed(
      task.id,
      problem: failure != null && _isFull(failure)
          ? UploadProblem.noSpace
          : null,
    );
  }

  /// When the inbox first saw each upload, so its preview keeps one time
  /// however often the inbox is rebuilt.
  final Map<String, DateTime> _uploadSeenAt = {};

  /// The uploads on their way at the last update, to rebuild only when they
  /// change.
  String _liveUploads = '';

  /// The newest attachment the user is still sending into [room], as the
  /// inbox preview, or null when there is none.
  ///
  /// An upload has no event until its bytes are on the server, and a long
  /// video can take minutes — or, waiting for the connection, hours. The user
  /// has answered all the same: picked after whatever the room shows, it is
  /// the newest thing in it, and the chat is no longer waiting on them. One
  /// that failed for good is not on its way, and leaves the row as it was.
  WeftMessage? _uploadPreviewFor(sdk.Room room, ChatNetwork network) {
    final own = _client.userID;
    final queue = _queue;
    if (own == null || queue == null) return null;
    UploadTask? task;
    for (final t in queue.tasksFor(room.id)) {
      if (!t.canRetry) task = t;
    }
    if (task == null) return null;
    return uploadEchoMessage(
      task,
      network: network,
      senderId: own,
      timestamp: _uploadSeenAt.putIfAbsent(task.id, clock.now),
    );
  }

  void _forgetUpload(String taskId, {bool elsewhere = false}) {
    _uploads.remove(taskId);
    _releaseUpload(taskId, elsewhere: elsewhere);
    _thumbnails.remove(taskId);
    _measured.remove(taskId);
    _undispatchable.remove(taskId);
  }

  @override
  Stream<List<UploadTask>> watchUploads(String chatId) =>
      watchUploadQueue(_uploads, (tasks) => _uploadsForChat(chatId, tasks));

  /// Resolved per emission rather than once: merging two conversations changes
  /// which rooms a chat id covers, and a share in flight across that change
  /// should follow the chat the user is looking at.
  List<UploadTask> _uploadsForChat(String chatId, List<UploadTask> tasks) {
    final chat = _chatById[chatId];
    // An unmerged chat's id *is* its room id, which is what keeps this working
    // for a chat the inbox has not rebuilt yet.
    final rooms = chat?.roomIds ?? [chatId];
    return [
      for (final task in tasks)
        if (rooms.contains(task.roomId)) task,
    ];
  }

  @override
  Future<void> retryUpload(String taskId) async {
    // An upload whose event send failed has nothing left to upload: re-sending
    // it is the whole retry, and pushing the bytes again would leave an orphan
    // copy on the media repo.
    if (_undispatchable.remove(taskId)) {
      _noteAgain(taskId);
      _uploads.markSent(taskId);
      final task = _uploads.task(taskId);
      if (task != null) await _sendUploadedEvent(task);
      return;
    }
    _fileWaits.remove(taskId);
    _retry(taskId);
  }

  void _retry(String taskId) {
    final before = _uploads.task(taskId);
    if (before == null || !before.canRetry) return;
    _noteAgain(taskId);
    if (_uploads.retry(taskId)) return;
    // Its last try is not over yet. As it was.
    _noteFiles([before]);
  }

  @override
  Future<void> cancelUpload(String taskId) async {
    // One that has already failed or been cancelled is cleared off the chat.
    if (_uploads.cancel(taskId)) {
      _releaseSmaller(taskId);
    } else if (_uploads.remove(taskId)) {
      _releaseUpload(taskId);
    }
    _thumbnails.remove(taskId);
    _measured.remove(taskId);
    _undispatchable.remove(taskId);
  }

  @override
  void indexMessages(
    String chatId,
    List<WeftMessage> messages, {
    String chatTitle = '',
  }) {
    final store = _searchStore;
    if (store == null || messages.isEmpty) return;

    // Fall back to the chat's own title so a search for a person's name finds
    // their conversation even when the caller did not pass one.
    final title = chatTitle.isNotEmpty
        ? chatTitle
        : _chatById[chatId]?.title ?? '';
    // Redacted events carry no text and must not linger in the index.
    for (final m in messages.where((m) => m.redacted)) {
      store.removeMessage(eventId: m.eventId, roomId: m.roomId);
    }
    // One query per room rather than one per message: a merged chat's legs are
    // few and its messages are not.
    final retention = _retention;
    final purged = <String, Set<String>>{};
    Set<String> purgedIn(String roomId) => purged.putIfAbsent(
      roomId,
      () => retention?.purgedIn(roomId) ?? const {},
    );

    store.indexMessages(
      // Emptiness is asked of the projection, not of the raw body: a message
      // whose whole body was a dropped subtree says nothing to a reader and
      // would otherwise be indexed as a blank row.
      //
      // A purged message is filtered here as well as in the timeline mapper,
      // and the belt is worth the braces: the mapper's tombstone set is a
      // snapshot taken when the timeline opened, so a message swept *while*
      // the chat is on screen is still in the list this method was handed.
      // Re-filing it would put a deleted message back into the one place the
      // user would find it again.
      messages.where(
        (m) =>
            !m.redacted &&
            plainTextOf(m).isNotEmpty &&
            !purgedIn(m.roomId).contains(m.eventId),
      ),
      chatId: chatId,
      chatTitle: title,
    );
  }

  @override
  Future<void> retryFailedSend(String roomId, String eventId) async {
    if (isSmsRoomId(roomId)) {
      await _requireSms().retryFailed(roomId, eventId);
      _searchStore?.removeMessage(eventId: eventId, roomId: roomId);
      return;
    }
    final event = await _client.getRoomById(roomId)?.getEventById(eventId);
    if (event == null) return;
    await _trackSend(roomId, (_) => _sendAgain(event), txid: eventId);
    _scheduleRebuild();
  }

  @override
  Future<void> discardFailedSend(String roomId, String eventId) async {
    if (isSmsRoomId(roomId)) {
      await _requireSms().discardFailed(roomId, eventId);
      _searchStore?.removeMessage(eventId: eventId, roomId: roomId);
      return;
    }
    _fileMessages.remove(eventId);
    _forgetSend(eventId);
    final event = await _client.getRoomById(roomId)?.getEventById(eventId);
    if (event == null) return;
    await event.cancelSend();
    _scheduleRebuild();
  }

  // ── Offline send queue ──────────────────────────────────────────────────

  late final SendQueue _sendQueue = SendQueue.fromJson(
    _settings?.getJson(WeftSettings.sendQueue),
  );
  final _sendFailureChanges =
      StreamController<Map<String, SendFailure>>.broadcast();

  /// Whether the last sync reached the homeserver. A send that times out
  /// while this is false was lost to the connection, not refused.
  bool _reachable = true;
  bool _resending = false;

  @override
  Map<String, SendFailure> get sendFailures => _sendQueue.failures;

  @override
  Stream<Map<String, SendFailure>> get sendFailureChanges =>
      _sendFailureChanges.stream;

  void _onSyncStatus(sdk.SyncStatusUpdate update) {
    switch (update.status) {
      case sdk.SyncStatus.error:
        _reachable = false;
        for (final waited in _fileWaits.values) {
          waited.stop();
        }
        _tellSending();
      case sdk.SyncStatus.finished:
        _reachable = true;
        for (final waited in _fileWaits.values) {
          waited.start();
        }
        _synced = true;
        _dropGoneChats();
        _giveUpOld();
        _tellSending();
        unawaited(_lookAgain());
        if (!_sendQueue.isEmpty) unawaited(_resendQueued());
        _queue?.resumeWaiting();
        for (final roomId in {
          for (final task in _queue?.tasks ?? const <UploadTask>[]) task.roomId,
        }) {
          unawaited(_dispatchRoom(roomId));
        }
        // Merging on its own waited for the first sync.
        if (_handlesDirty) _scheduleRebuild();
      default:
        break;
    }
  }

  /// Sends through [send] with a transaction id of its own, and remembers
  /// why it failed if it does.
  ///
  /// Written down as "offline" *before* the send starts and cleared when it
  /// lands, so a message that was still going out when the app was killed is
  /// in the queue at the next launch rather than stuck as a red bubble. The
  /// SDK retries a lost connection on its own for a minute and then gives up
  /// without saying why; whether the last sync reached the server is what
  /// tells a dropped connection from a refusal.
  ///
  /// One that goes [behind] another is only written down.
  Future<String?> _trackSend(
    String roomId,
    Future<String?> Function(String txid) send, {
    String? txid,
    bool behind = false,
  }) async {
    final id = txid ?? _client.generateUniqueTransactionId();
    _recordSend(id, roomId, SendFailure.offline);
    _goingOut.add(id);
    if (behind) holdBack(_client, id);
    try {
      final eventId = await send(id);
      if (eventId != null) {
        _forgetSend(id);
      } else {
        final room = _client.getRoomById(roomId);
        final waits =
            behind || !_reachable || (room != null && holdsSends(room));
        _recordSend(
          id,
          roomId,
          waits ? SendFailure.offline : SendFailure.rejected,
        );
      }
      return eventId;
    } on sdk.EventTooLarge {
      _recordSend(id, roomId, SendFailure.tooLarge);
      rethrow;
    } on sdk.MatrixException catch (error) {
      _recordSend(
        id,
        roomId,
        error.error == sdk.MatrixError.M_FORBIDDEN
            ? SendFailure.notAllowed
            : SendFailure.rejected,
      );
      rethrow;
    } finally {
      _goingOut.remove(id);
      if (behind) release(_client, id);
    }
  }

  @visibleForTesting
  Duration orderWait = const Duration(seconds: 20);

  /// Completes when the message sent as [id] is out, or refused, or after
  /// [orderWait]. At once when nothing waits under that id.
  Future<void> _waitForSend(String id) async {
    bool waits() => _sendQueue.failures[id] == SendFailure.offline;
    if (!waits()) return;
    try {
      await _sendFailureChanges.stream
          .firstWhere((_) => !waits())
          .timeout(orderWait);
    } on Object {
      // Still without a connection, most likely. What comes after joins the
      // queue behind it.
    }
  }

  /// Whether nothing can be written down here any more.
  bool get _closes => isClosing(_client) || _chatsController.isClosed;

  /// The sends [_trackSend] is busy with.
  final _goingOut = <String>{};

  /// Sends through [send], and puts it in the queue if [room] held it back.
  Future<String?> _queueIfHeld(
    sdk.Room room,
    Future<String?> Function(String txid) send,
  ) async {
    final id = _client.generateUniqueTransactionId();
    String? eventId;
    try {
      return eventId = await send(id);
    } finally {
      if (eventId == null && holdsSends(room)) {
        _recordSend(id, room.id, SendFailure.offline);
      }
    }
  }

  /// [sdk.Event.sendAgain], which makes a message of whatever it is given and
  /// wants the file of an attachment that is already uploaded.
  static Future<String?> _sendAgain(sdk.Event event) {
    final content = event.content;
    if (event.type == sdk.EventTypes.Message &&
        content['url'] == null &&
        content['file'] == null) {
      return event.sendAgain();
    }
    return event.room.sendEvent(
      {...content},
      type: event.type,
      txid: event.transactionId ?? event.eventId,
    );
  }

  void _recordSend(String eventId, String roomId, SendFailure failure) {
    if (_sendQueue.record(eventId, roomId, failure)) _sendQueueChanged();
  }

  void _forgetSend(String eventId) {
    if (_sendQueue.clear(eventId)) _sendQueueChanged();
  }

  void _sendQueueChanged() {
    if (_closed) return;
    if (_fileMessages.isNotEmpty) {
      for (final id in [..._fileMessages.keys]) {
        _fileMessages[id] = switch (_sendQueue.failures[id]) {
          null => true,
          SendFailure.offline => null,
          _ => false,
        };
      }
      _tellSending();
    }
    final settings = _settings;
    if (settings != null) {
      if (_sendQueue.isEmpty) {
        settings.remove(WeftSettings.sendQueue);
      } else {
        settings.setJson(WeftSettings.sendQueue, _sendQueue.toJson());
      }
    }
    if (!_sendFailureChanges.isClosed) {
      _sendFailureChanges.add(_sendQueue.failures);
    }
  }

  /// Sends again, oldest first, whatever was waiting for the connection.
  ///
  /// One at a time and in order: a conversation that comes back online
  /// should read the way it was typed.
  Future<void> _resendQueued() async {
    if (_resending) return;
    _resending = true;
    try {
      for (final (eventId, roomId) in _sendQueue.dueForRetry) {
        if (!_reachable) break;
        await _resend(roomId, eventId);
      }
    } finally {
      _resending = false;
    }
  }

  Future<void> _resend(String roomId, String eventId) async {
    // Being sent right now, and perhaps not written down yet.
    if (_goingOut.contains(eventId)) return;
    final room = _client.getRoomById(roomId);
    if (room == null) {
      // Left or forgotten: there is nowhere to send it any more.
      _fileMessages.remove(eventId);
      _forgetSend(eventId);
      return;
    }
    if (await stillHoldsSends(room)) return;
    sdk.Event? event;
    try {
      event = await room.getEventById(eventId);
    } on Object catch (error) {
      debugPrint('weft: queued send $eventId not found: $error');
    }
    if (event == null) {
      _forgetSend(eventId);
      return;
    }
    if (event.status.isSending) {
      // Left by a client that was closed: nobody is sending it.
      event.status = sdk.EventStatus.error;
    }
    if (!event.status.isError) {
      _forgetSend(eventId);
      return;
    }
    try {
      await _trackSend(roomId, (_) => _sendAgain(event!), txid: eventId);
    } on Object catch (error) {
      debugPrint('weft: queued send $eventId failed again: $error');
    }
    _scheduleRebuild();
  }

  @override
  Future<void> markUnread(String chatId) async {
    final chat = _chatById[chatId];
    if (chat == null) return;
    for (final source in chat.sources) {
      if (source.network == ChatNetwork.sms) continue;
      final room = _client.getRoomById(source.roomId);
      if (room == null) continue;
      // The optimistic receipt would zero the badge right back out.
      _readUpTo.remove(room.id);
      _unreadFrom.remove(room.id);
      try {
        await _flagUnread(room);
      } on Object catch (error) {
        debugPrint('weft: ${source.roomId} could not be marked unread: $error');
      }
    }
    _scheduleRebuild();
  }

  /// The fully-read marker goes back to [before] — never the public receipt,
  /// which servers only move forward and bridges relay as read ticks — so
  /// another client draws its "new messages" line where the user asked. The
  /// unread flag is what this app and the inbox go by, and where this app's
  /// line gets its place from; [count] is its badge.
  @override
  Future<void> markUnreadFrom(
    String chatId,
    String roomId,
    String eventId, {
    String? before,
    int count = 1,
  }) async {
    final chat = _chatById[chatId];
    if (chat == null || !chat.sources.any((s) => s.roomId == roomId)) return;
    final room = _client.getRoomById(roomId);
    if (room == null) return;
    _readUpTo.remove(room.id);
    _unreadFrom[room.id] = count < 1 ? 1 : count;
    if (before != null) {
      try {
        await room.setReadMarker(before);
      } on Object catch (error) {
        debugPrint('weft: read marker for $roomId not moved back: $error');
      }
    }
    try {
      await _flagUnread(room, from: eventId);
    } on Object catch (error) {
      debugPrint('weft: $roomId could not be marked unread: $error');
    }
    _scheduleRebuild();
  }

  /// Sets [room]'s unread flag, saying [from] which message if the user chose
  /// one. The flag carries it so that it survives a restart, reaches the
  /// user's other devices, and goes when the flag does.
  Future<void> _flagUnread(sdk.Room room, {String? from}) async {
    // [sdk.Room.markUnread] knows no more than the flag, and leaves one that
    // is set as it is. It also throws for a room that cannot be marked.
    if (room.membership != sdk.Membership.join ||
        from == null && markedUnreadFrom(room) == null) {
      return room.markUnread(true);
    }
    final content = {'unread': true, kMarkedUnreadFromKey: ?from};
    // Here and in the database at once, as the SDK does it too: the request
    // can fail, and a restart must not forget it. Sync brings it again.
    final flag = sdk.BasicEvent(type: kMarkedUnreadType, content: content);
    room.roomAccountData[kMarkedUnreadType] = flag;
    await _client.database.storeRoomAccountData(room.id, flag);
    await _client.setAccountDataPerRoom(
      _client.userID!,
      room.id,
      kMarkedUnreadType,
      content,
    );
  }

  @override
  Future<void> markRead(String chatId) => _markRead(chatId, mainOnly: false);

  @override
  Future<void> markMainTimelineRead(
    String chatId, {
    bool keepFlagged = false,
  }) => _markRead(chatId, mainOnly: true, keepFlagged: keepFlagged);

  /// Marks [chatId] read: all of it, or with [mainOnly] the room's own
  /// timeline and not the threads under it.
  ///
  /// The receipt for [mainOnly] goes on the newest room-level event rather
  /// than on the newest event of all. An unthreaded receipt covers everything
  /// before it, thread replies included, so one on a reply that came in a
  /// second ago would mark every topic read that the user has not opened.
  ///
  /// With [keepFlagged], a leg marked unread by hand stays as it is, receipt
  /// and all.
  Future<void> _markRead(
    String chatId, {
    required bool mainOnly,
    bool keepFlagged = false,
  }) async {
    final chat = _chatById[chatId];
    if (chat == null) return;

    // A request the user has not answered stays unread on the wire, however
    // long they look at it. Reading a stranger's message must tell the stranger
    // nothing — and the private receipt is not enough, because it is the
    // *public* one bridges relay as WhatsApp's blue ticks and `_readUpTo`
    // below is what a later `markRead` would flush. Skipping the whole method
    // is the only version of this that cannot leak by accident.
    //
    // The local badge is not lost by this: the request lives in its own section
    // with its own affordances, and clearing it is what accepting does.
    //
    // Asked of the rooms as they are now, not only of [chat]: that is the
    // inbox as of the last rebuild, and rebuilds are scheduled, not immediate.
    // Someone who answers a request and keeps reading is, for the second or
    // so until the next one, still looking at a row that says "pending" — and
    // the receipt for a conversation they have just spoken in went unsent.
    if (_staysUnreadOnWire(chat)) return;

    // What a read-anchored retention policy counts from. Recorded per *chat*
    // and not per leg, because that is the granularity the user reads at: they
    // opened the conversation, and every message already in it has now been
    // seen whichever network carried it.
    //
    // `now` on both sides rather than the newest event's own timestamp: a
    // bridge that stamps an event with the remote network's clock can put it
    // slightly in the future, and a watermark taken from that would mark
    // messages read before they arrive. Reading the conversation is what
    // happened, and it happened now.
    final readAt = clock.now().toUtc();
    _retention?.recordRead(chatId: chatId, at: readAt, upTo: readAt);

    // A merged chat marks every leg read: the user has seen the conversation,
    // regardless of which network each message arrived on.
    for (final source in chat.sources) {
      if (source.network == ChatNetwork.sms) {
        await _sms?.markRead(source.roomId);
        continue;
      }
      final room = _client.getRoomById(source.roomId);
      final newest = room?.lastEvent;
      if (room == null || newest == null) continue;
      if (keepFlagged && room.markedUnread) continue;
      final target = mainOnly
          ? _mainReceiptTarget(room, newest)
          : newest.eventId;
      // Recorded before the request: the badge clears the moment the user
      // opens the conversation, not a server round trip and a sync later —
      // and a merged chat summing three legs' stale server counts read as
      // "7 unread" for one new message until every receipt landed.
      if (target != null) _readUpTo[room.id] = target;
      _unreadFrom.remove(room.id);
      // Opening is the one thing that clears a deliberate unread flag.
      if (room.markedUnread) {
        try {
          await room.markUnread(false);
        } on Object catch (error) {
          debugPrint('weft: unread flag stuck on ${room.id}: $error');
        }
      }
      // `public: false` sends only the private receipt: this account's other
      // devices still clear the unread badge, but the sender is not told.
      // Bridges relay the public receipt to the remote network as its native
      // read marker, so this switch is exactly WhatsApp's blue-ticks toggle.
      if (target == null) continue;
      final tellSender =
          _settings?.getBool(WeftSettings.sendReadReceipts, fallback: true) ??
          true;
      try {
        await room.setReadMarker(target, mRead: target, public: tellSender);
      } on Object catch (error) {
        // One leg refusing its receipt (a local-echo id, a server hiccup)
        // must not abandon the other legs — which is exactly how a merged
        // chat's count got stuck.
        debugPrint('weft: read receipt for ${room.id} failed: $error');
      }
    }
    _scheduleRebuild();
  }

  /// Whether reading [chat] must tell nobody: a request the user has not
  /// answered stays unread on the wire, however long they look at it.
  ///
  /// Asked of the rooms as they are now, not only of [chat]: that is the
  /// inbox as of the last rebuild, and rebuilds are scheduled, not immediate.
  bool _staysUnreadOnWire(Chat chat) =>
      chat.isPendingRequest &&
      chat.sources.every((source) {
        final room = _client.getRoomById(source.roomId);
        return room == null ||
            _requestStateOf(room) == ChatRequestState.pending;
      });

  /// The event a receipt for [room]'s own timeline goes on: [newest] unless
  /// it is a thread reply in a room that keeps threads apart, and then the
  /// newest room-level event known — or none, when none is or the user's
  /// receipt is already past it.
  ///
  /// None rather than [newest]: the receipt is what says what the user has
  /// seen, and a room opened on a screen that shows nothing new has nothing
  /// new to receipt. A thread's replies are receipted by opening the thread.
  /// And never an older event than the receipt already names: the fully-read
  /// marker would move back with it, and another client would redraw its
  /// "new messages" line over messages already read.
  String? _mainReceiptTarget(sdk.Room room, sdk.Event newest) {
    if (!_keepsThreads(room) || threadRootEventId(newest.content) == null) {
      return newest.eventId;
    }
    final main = _threads.newestMain(room.id);
    if (main == null) return null;
    final read = _receiptAt(room, room.receiptState.global.latestOwnReceipt);
    if (read != null && !read.isBefore(main.at)) return null;
    return main.eventId;
  }

  @override
  Future<void> markThreadRead(
    String chatId,
    String roomId,
    String rootEventId, {
    required String eventId,
  }) async {
    final chat = _chatById[chatId];
    if (chat == null || !chat.sources.any((s) => s.roomId == roomId)) return;
    if (_staysUnreadOnWire(chat)) return;
    final room = _client.getRoomById(roomId);
    if (room == null) return;
    final at =
        _threads.eventAt(roomId, eventId) ??
        _threads.newestReply(roomId, rootEventId)?.timestamp ??
        clock.now();
    final reads = _threadReadAt.putIfAbsent(roomId, () => {});
    reads[rootEventId] = threadReadUpTo(room: reads[rootEventId], thread: at)!;
    _scheduleRebuild();
    // The root is a room-level message, and a receipt naming it with the
    // thread's id is one the spec has no meaning for. A thread with nothing in
    // it yet has nothing to receipt; a local echo has no id the server knows.
    if (eventId == rootEventId || !eventId.startsWith(r'$')) return;
    final tellSender =
        _settings?.getBool(WeftSettings.sendReadReceipts, fallback: true) ??
        true;
    try {
      // Threaded (MSC3771): covers this thread and nothing else, which is the
      // whole point — the forty other topics in the group stay new.
      await _client.postReceipt(
        roomId,
        tellSender ? sdk.ReceiptType.mRead : sdk.ReceiptType.mReadPrivate,
        eventId,
        threadId: rootEventId,
      );
    } on Object catch (error) {
      debugPrint('weft: thread receipt for $roomId failed: $error');
    }
  }

  @override
  List<UnreadThread> unreadThreads() {
    final out = <UnreadThread>[];
    for (final roomId in _threads.roomIds) {
      final chat = _chatByRoomId[roomId];
      final room = _client.getRoomById(roomId);
      if (chat == null || room == null || chat.isPendingRequest) continue;
      final unread = _unreadThreadsIn(room);
      if (unread.isEmpty) continue;
      final mainUnread =
          room.markedUnread || !_isMainReadLocally(room, room.lastEvent);
      final replies = _threads.threadsIn(roomId);
      for (final summary in unread) {
        final readUpTo = _threadReadPoint(room, summary.rootEventId);
        out.add(
          UnreadThread(
            chatId: chat.id,
            chatTitle: chat.title,
            summary: summary,
            root: _threads.rootOf(roomId, summary.rootEventId),
            mentioned: (replies[summary.rootEventId] ?? const []).any(
              (reply) =>
                  !reply.isOwn &&
                  readUpTo != null &&
                  reply.timestamp.isAfter(readUpTo) &&
                  _namesUser(room, reply),
            ),
            mainUnread: mainUnread,
          ),
        );
      }
    }
    return UnreadThread.sorted(out);
  }

  @override
  DateTime? threadReadAt(String chatId, String roomId, String rootEventId) {
    final room = _client.getRoomById(roomId);
    if (room == null) return null;
    return _threadReadPoint(room, rootEventId);
  }

  @override
  int ownReadFingerprint(String chatId) {
    var hash = 0;
    for (final room in _roomsOf(chatId)) {
      final state = room.receiptState;
      hash = Object.hash(
        hash,
        room.id,
        state.global.latestOwnReceipt?.eventId,
        _readUpTo[room.id],
      );
      for (final entry in state.byThread.entries) {
        hash = Object.hash(
          hash,
          entry.key,
          entry.value.latestOwnReceipt?.eventId,
        );
      }
      for (final entry
          in _threadReadAt[room.id]?.entries ??
              const <MapEntry<String, DateTime>>[]) {
        hash = Object.hash(hash, entry.key, entry.value);
      }
    }
    return hash;
  }

  // ----------------------------------------------------------------- threads

  /// Whether [room]'s network has threads at all. Elsewhere a thread reply is
  /// an ordinary message in the flat timeline, read when the room is.
  bool _keepsThreads(sdk.Room room) => networkSupportsThreads(_networkOf(room));

  /// Feeds [event] to the thread log. True when a thread changed.
  bool _noteThreadEvent(sdk.Event event) {
    final room = event.room;
    if (event.status.isSending || event.status.isError) return false;
    if (event.type == sdk.EventTypes.Redaction) {
      final redacts = event.redacts ?? event.content.tryGet<String>('redacts');
      return redacts != null && _threads.forget(room.id, redacts);
    }
    final at = event.originServerTs;
    if (roomActivityOf(event) != RoomActivityKind.message) {
      _threads.noteEvent(room.id, event.eventId, at);
      return false;
    }
    final rootId = threadRootEventId(event.content);
    if (rootId == null || !_keepsThreads(room)) {
      _threads.noteMain(
        room.id,
        eventId: event.eventId,
        senderId: event.senderId,
        at: at,
      );
      return false;
    }
    final reply = mapEvent(
      event,
      network: _networkOf(room),
      ownUserId: _client.userID,
      people: personFor,
    );
    if (reply == null) {
      _threads.noteEvent(room.id, event.eventId, at);
      return false;
    }
    final changed = _threads.noteReply(reply);
    _loadThreadRoot(room, rootId);
    return changed;
  }

  /// Reads the message a thread hangs off back, for the inbox row's words.
  void _loadThreadRoot(sdk.Room room, String rootId) {
    if (_threads.rootOf(room.id, rootId) != null) return;
    if (!_threadRootLookups.add('${room.id}|$rootId')) return;
    unawaited(() async {
      try {
        final event =
            await _client.database.getEventById(rootId, room) ??
            await room.getEventById(rootId);
        if (event == null) return;
        final root = mapEvent(
          event,
          network: _networkOf(room),
          ownUserId: _client.userID,
          people: personFor,
        );
        if (root != null && _threads.noteRoot(root)) _scheduleRebuild();
      } on Object catch (error) {
        debugPrint('weft: reading thread root $rootId failed: $error');
      }
    }());
  }

  /// How far back a room's cached timeline is read for its threads at start.
  static const int _threadScanDepth = 100;

  /// Reads the cached timelines of the rooms an unread thread could be in.
  ///
  /// Only those: a thread with an unread reply makes its room unread on the
  /// server, or leaves the reply as the room's newest event. Every other room
  /// is learnt about from sync, as replies arrive — reading every room's cache
  /// on every start is what the activity log had to stop doing.
  Future<void> _seedThreads() async {
    final rooms = [..._client.rooms];
    _threads.retainOnly({for (final room in rooms) room.id});
    var any = false;
    for (final room in rooms) {
      if (room.isSpace || !_keepsThreads(room)) continue;
      final last = room.lastEvent;
      final waiting =
          room.notificationCount > 0 ||
          room.markedUnread ||
          (last != null && threadRootEventId(last.content) != null);
      if (!waiting) continue;
      final List<sdk.Event> events;
      try {
        events = await _client.database.getEventList(
          room,
          limit: _threadScanDepth,
        );
      } on Object catch (error) {
        debugPrint('weft: reading threads for ${room.id} failed: $error');
        continue;
      }
      for (final event in events) {
        any |= _noteThreadEvent(event);
      }
    }
    if (any) _scheduleRebuild();
  }

  /// When an own receipt's event was sent, or — for an event too old for the
  /// log — when the receipt itself was.
  DateTime? _receiptAt(sdk.Room room, sdk.LatestReceiptStateData? receipt) {
    if (receipt == null) return null;
    return _threads.eventAt(room.id, receipt.eventId) ??
        DateTime.fromMillisecondsSinceEpoch(receipt.ts);
  }

  /// Where the user has read [room] up to, threads included: the unthreaded
  /// receipt, or what this session receipted since.
  DateTime? _roomReadAt(sdk.Room room) {
    final local = _readUpTo[room.id];
    return threadReadUpTo(
      room: _receiptAt(room, room.receiptState.global.latestOwnReceipt),
      thread: local == null ? null : _threads.eventAt(room.id, local),
    );
  }

  /// Where the user has read the thread under [rootId] up to.
  DateTime? _threadReadPoint(sdk.Room room, String rootId) {
    final threaded = threadReadUpTo(
      room: _receiptAt(
        room,
        room.receiptState.byThread[rootId]?.latestOwnReceipt,
      ),
      thread: _threadReadAt[room.id]?[rootId],
    );
    return threadReadUpTo(room: _roomReadAt(room), thread: threaded);
  }

  /// The threads in [room] with replies the user has not read.
  List<ThreadSummary> _unreadThreadsIn(sdk.Room room) {
    if (!_keepsThreads(room)) return const [];
    final threads = _threads.threadsIn(room.id);
    if (threads.isEmpty) return const [];
    final out = <ThreadSummary>[];
    for (final MapEntry(key: rootId, value: replies) in threads.entries) {
      final summary = summariseThread(
        root: _called(
          _threads.rootOf(room.id, rootId) ??
              _rootStandIn(room, rootId, replies.first),
        ),
        replies: [for (final reply in replies) _called(reply)],
        readUpTo: _threadReadPoint(room, rootId),
      );
      if (summary.hasUnread) out.add(summary);
    }
    return out;
  }

  /// What stands for a root not read back yet: its id, and nothing to say.
  /// The row names the thread from the bridge's topic name, if a reply
  /// carries one, and otherwise by the chat it is in.
  WeftMessage _rootStandIn(sdk.Room room, String rootId, WeftMessage reply) =>
      WeftMessage(
        eventId: rootId,
        roomId: room.id,
        network: reply.network,
        senderId: '',
        senderName: '',
        timestamp: reply.timestamp,
        kind: MessageKind.text,
        isOwn: false,
      );

  /// Whether [dispose] is through. What was still reading by then must not
  /// write what it found: the stores are closed right after.
  bool get _closed => _chatsController.isClosed;

  Future<void> dispose() async {
    _disposed = true;
    _movedTimer?.cancel();
    _numbersTimer?.cancel();
    await _syncSub?.cancel();
    await _ownReactionSub?.cancel();
    await _syncStatusSub?.cancel();
    for (final sub in _activitySubs) {
      await sub.cancel();
    }
    _activity.close();
    await _sendFailureChanges.close();
    await _smsSub?.cancel();
    await _uploadSub?.cancel();
    await _signedOutSub?.cancel();
    _profileLane.close();
    _namesPause?.cancel();
    _rebuildDebounce?.cancel();
    // Cancels everything outstanding: an upload with no repository left to send
    // its event would push bytes nobody will ever reference.
    await _queue?.dispose();
    unawaited(_leftBehind.close());
    unawaited(_tooOld.close());
    _smallerVideos.keys.toList().forEach(_releaseSmaller);
    _transportOverride?.dispose();
    for (final chatId in _sources.keys.toList()) {
      closeTimeline(chatId);
    }
    await _chatsController.close();
    await _blockedController.close();
  }

  // ------------------------------------------------------------------ rebuild

  @override
  Set<String> get serviceChatIds => _serviceChatIds;
  Set<String> _serviceChatIds = const {};

  /// A room that exists to *operate* a bridge: the user plus its service bot.
  ///
  /// Scanned over participants rather than resolved through [_peerOf], and
  /// that is the fix for the one that kept showing: mautrix *names* its
  /// management rooms ("Google Messages bridge bot"), and a named room gets
  /// no summary heroes — so a hero-based peer lookup came back empty and the
  /// room passed as a normal chat. The bot suffix alone is not enough — a
  /// person may be called `@robot:...` — so the localpart must also resolve
  /// to a known network the way mautrix bots name themselves.
  ///
  /// A "no" from a room whose members have not loaded yet — nobody in it but
  /// the user, as lazy loading leaves a named room — is not kept: cached, it
  /// kept a bridge bot's room a person's chat for the rest of the run, and
  /// reply reminders asked the user to answer the bot.
  bool _isServiceChat(sdk.Room room) {
    final cached = _serviceCache[room.id];
    if (cached != null) return cached;
    final participants = room.getParticipants();
    final answer = _computeIsServiceChat(participants);
    if (answer || participants.any((p) => p.id != _client.userID)) {
      _serviceCache[room.id] = answer;
    }
    return answer;
  }

  bool _computeIsServiceChat(List<sdk.User> participants) {
    if (participants.length > 3) return false;

    var foundBot = false;
    for (final participant in participants) {
      if (participant.id == _client.userID) continue;
      final localpart = participant.id.split(':').first;
      if (localpart.endsWith('bot') &&
          networkFromBridgeBotId(participant.id) != ChatNetwork.unknown) {
        foundBot = true;
      } else {
        // Someone who is neither the user nor a bridge bot: a real
        // conversation the bot happens to sit in must not vanish.
        return false;
      }
    }
    return foundBot;
  }

  void _rebuild() {
    if (_closed) return;
    _mutedRoomIds = null;
    _refreshIdentityGraph();
    _applyAutoMerges();
    if (_nameMergesDirty) {
      _nameMergesDirty = false;
      _nameMerges = _findNameMerges();
    }
    _mergedByHand = _graph.mergedByUser();
    final merged = [
      for (final contact in _graph.contacts())
        if (contact.isMerged) contact,
    ];
    _mergedContactIds = {
      for (final contact in merged)
        if (contact.roomIds.length > 1) contact.id,
    };
    _refreshPeople(merged);

    final service = <String>{};
    final notes = <String>[];
    final byRoom = <String, Chat>{};
    final pending = <String>{};
    final replied = <String>[];
    final ignored = _ignoredUsers();
    for (final room in _client.rooms) {
      if (room.isSpace) continue;
      if (ignored.isNotEmpty && _isWithBlocked(room, ignored)) continue;
      final chat = byRoom[room.id] = _chatFromRoom(room);
      if (chat.isGroup) _lookIntoNewAccounts(room);
      if (chat.isNoteToSelf) notes.add(room.id);
      if (_isServiceChat(room)) service.add(room.id);
      _noticeAnswer(room);
      if (chat.isPendingRequest) {
        pending.add(room.id);
      } else if (_wasPending.contains(room.id) &&
          room.membership == sdk.Membership.join &&
          _wroteLast(room)) {
        replied.add(room.id);
      }
    }
    // Somebody the user has answered may be merged from here on.
    if (!pending.containsAll(_wasPending)) {
      _handlesDirty = true;
      _scheduleRebuild();
    }
    _wasPending = pending;
    // A reply accepts a request, and lastingly: once they write again, nothing
    // in the room tells another device that it was answered.
    if (replied.isNotEmpty) {
      _rememberAccepted(replied);
      unawaited(_publishAccepted());
    }
    // The answer has landed: were they to ask again, it is a new request.
    _answeredRequests.removeWhere((id, _) => _hasLeft(id));
    _serviceChatIds = service;
    // Into the *same* map, not appended to the result: this is what makes an
    // SMS thread a candidate for [_applyMerges] rather than a row that is only
    // ever shown on its own. A number the user has merged with their WhatsApp
    // handle folds into one conversation from here on.
    for (final chat in _sms?.chats ?? const <Chat>[]) {
      byRoom[chat.id] = chat;
    }

    // A conversation nothing happened to keeps the object it had. The list is
    // still a new list — it is the heartbeat every open screen listens for —
    // but a consumer comparing two inboxes then gets to say "same row" by
    // identity for all but the handful that moved, instead of comparing
    // fifteen fields for each of a few thousand.
    final previous = _chatById;
    final chats = <Chat>[];
    final byId = <String, Chat>{};
    final byRoomId = <String, Chat>{};
    for (final built in _applyMerges(byRoom, merged)) {
      final before = previous[built.id];
      final chat = before != null && before.sameContentAs(built)
          ? before
          : built;
      chats.add(chat);
      byId[chat.id] = chat;
      for (final source in chat.sources) {
        byRoomId.putIfAbsent(source.roomId, () => chat);
      }
    }
    for (final before in previous.values) {
      if (before.isMerged && !byId.containsKey(before.id)) {
        if (setEquals(
          _formerRooms[before.id]?.toSet(),
          before.roomIds.toSet(),
        )) {
          continue;
        }
        _formerRooms[before.id] = before.roomIds;
        if (_settings case final settings?) {
          SeparatedChats(settings).former = _formerRooms;
        }
      }
    }
    _chats = chats;
    _chatById = byId;
    _chatByRoomId = byRoomId;
    _followRooms();
    _tidySeparated();
    if (!_chatsController.isClosed) _chatsController.add(_chats);
    _refreshBlocked(ignored);
    if (notes.length > 1) unawaited(_notes.tidy(notes));
  }

  /// Runs one rebuild now, for a benchmark or a test that cannot wait out the
  /// debounce.
  @visibleForTesting
  void debugRebuild() => _rebuild();

  /// The peer's human name, resolved the same way for titles and handles.
  ///
  /// Member event first, fetched profile second, and always with the bridge's
  /// " (WA)"-style suffix stripped — the merge scorer compares names *exactly*,
  /// and "Joanne (WA)" versus "Joanne" is how two chats with the same person's
  /// name on them never became a suggestion.
  String? _peerDisplayName(sdk.Room room, String peerId) {
    final fromMember = room
        .unsafeGetUserFromMemoryOrFallback(peerId)
        .displayName
        ?.trim();
    if (fromMember != null && fromMember.isNotEmpty) {
      return stripNetworkTag(fromMember);
    }
    final fetched = _profiles[peerId]?.displayName?.trim();
    if (fetched != null && fetched.isNotEmpty) {
      return stripNetworkTag(fetched);
    }
    // Neither the room nor the server has said yet — which, with lazy-loaded
    // members, is every conversation at the start of every run. What the last
    // run learned is still true far more often than not, and using it is what
    // keeps a relaunch from re-asking for, and re-titling, the whole inbox.
    return _remembered(room, peerId).displayName;
  }

  /// The peer's name and picture as the identity store last had them, or
  /// nothing once this run knows better.
  ///
  /// "Knows better" is a fetched profile or a loaded member event, including
  /// one that says the person has no picture: a remembered avatar must not
  /// outlive the contact taking theirs down.
  ({String? displayName, String? avatarUrl}) _remembered(
    sdk.Room room,
    String peerId,
  ) {
    if (_profiles.containsKey(peerId) ||
        room.getState(sdk.EventTypes.RoomMember, peerId) != null) {
      return (displayName: null, avatarUrl: null);
    }
    return rememberedProfile(
      _graph.handleFor(peerId),
      fallbackName: room
          .unsafeGetUserFromMemoryOrFallback(peerId)
          .calcDisplayname(),
    );
  }

  /// Rebuilds handles from direct chats so the scorer can suggest merges.
  ///
  /// Only DMs participate: merging two group rooms is not a "same person"
  /// question, so groups are always left alone. A DM is what [_peerOf] says it
  /// is — bridge portals usually never enter `m.direct`, and skipping them
  /// here is why a WhatsApp chat and an SMS thread with the same person on
  /// them could not be offered as a merge at all.
  /// Set by the handle refresh whenever any handle actually changed; the
  /// scorer only runs then. It walks every pair with a string-similarity
  /// metric — running that on each of the initial sync storm's rebuilds was
  /// most of a thirty-second stutter after launch.
  ///
  /// True to begin with, so the first rebuild of a run always evaluates the
  /// auto-merge once. Before the fingerprints were seeded that was implicit —
  /// every handle looked new at launch — and losing it would mean an
  /// auto-merge the user *switched on while the app was closed* never ran:
  /// the setting had changed, but no handle had, so nothing was dirty and the
  /// fold waited for an unrelated rename.
  bool _handlesDirty = true;

  /// Runs the narrow auto-merge after a handle refresh and persists what it
  /// did, so the fold survives a restart exactly like a tapped merge — and
  /// an unmerge stays sticky, because the graph records the user's verdict
  /// and [IdentityGraph.suggestions] never re-offers a ruled pair.
  void _applyAutoMerges() {
    if (!_handlesDirty) return;
    // With only some of the rooms here, two people who share a name can look
    // like one, and device sync would hand that merge to the other devices.
    if (receivingFirstSync) return;
    _handlesDirty = false;
    _separationsDirty = true;
    _nameMergesDirty = true;
    final separated = _graph.separateAutoMerges(
      keep: (a, b) => _mayStayMerged(a) && _mayStayMerged(b),
      first: (handle) => _filed.contains(handle.id),
    );
    if (separated.isNotEmpty) _noteSeparated(separated);
    final applied = _graph.applyAutoMerges(may: _mayMergeByItself);
    if (applied.isEmpty && separated.isEmpty) return;
    final settings = _settings;
    for (final candidate in applied) {
      if (settings != null) {
        // Were they to come apart again, there is something to tidy up again.
        SeparatedChats(
          settings,
        ).setLeftBy(pairKey(candidate.a.id, candidate.b.id), null);
      }
      _isMoreThanName(candidate.a, candidate.b);
      debugPrint(
        'weft: auto-merged a contact '
        '(${candidate.a.network.id} + ${candidate.b.network.id})',
      );
    }
    _invalidateTimelines();
    _persistGraph();
  }

  /// Whether a pair [MergeCandidate.qualifiesForAutoMerge] accepts is merged
  /// without asking.
  ///
  /// The one place that decides it. Both sides are chats that are what they
  /// say, and nobody still waiting for an answer. And more than a name says
  /// that they are one person, since anybody may have that: one phone number,
  /// or numbers in one entry of the address book. The rest is only suggested.
  bool _mayMergeByItself(MergeCandidate pair) {
    if (!pair.signals.contains(MergeSignal.phoneExact) &&
        !_inOneContact(pair.a, pair.b)) {
      return false;
    }
    // Both, so that what has to be asked about them is asked at once.
    final settled = [_isSettled(pair.a), _isSettled(pair.b)];
    return !settled.contains(false);
  }

  /// The same entry and not only one that looks the same: two people of one
  /// name have two.
  bool _inOneContact(NetworkHandle a, NetworkHandle b) {
    final contact = _contacts.lookup(a.phoneE164);
    return contact != null && identical(contact, _contacts.lookup(b.phoneE164));
  }

  /// Whether more than the name says that a pair merged by itself is one
  /// person, on this device or on one whose address book does.
  bool _isMoreThanName(NetworkHandle a, NetworkHandle b) {
    if (_graph.compare(a, b)?.signals.contains(MergeSignal.phoneExact) ??
        false) {
      return true;
    }
    final settings = _settings;
    final key = '${WeftSettings.oneContactPrefix}${pairKey(a.id, b.id)}';
    final known = settings?.getString(key) != null;
    if (known || !_inOneContact(a, b)) return known;
    settings?.setString(key, '1');
    return true;
  }

  /// The same question without keeping the answer: it is also asked about two
  /// that are not merged.
  @override
  bool isMoreThanName(NetworkHandle a, NetworkHandle b) =>
      _graph.resemblances(a, b).contains(MergeSignal.phoneExact) ||
      _inOneContact(a, b) ||
      _settings?.getString(
            '${WeftSettings.oneContactPrefix}${pairKey(a.id, b.id)}',
          ) !=
          null;

  @override
  NameDoubts doubtsAbout(NetworkHandle chat) {
    final began = _beginningOf(chat);
    return (
      renamedFrom: _renamedFrom(began, chat),
      unanswered: began?.answered == false,
    );
  }

  /// What [handle] was called when the user took up the chat, where they go by
  /// another name now.
  static String? _renamedFrom(AcceptedName? began, NetworkHandle handle) =>
      switch (began?.name) {
        final name?
            when name.trim().isNotEmpty &&
                !isStillCalled(began!, handle.displayName) =>
          name,
        _ => null,
      };

  /// Whether the address book the user opted into is still to be read. Until
  /// then nobody can say that a merge has only the name to go by.
  bool get _awaitsContacts =>
      !_contacts.isComplete &&
      (_settings?.getBool(WeftSettings.useDeviceContactNames) ?? false);

  /// Under what name the user took up the chat with [handle], or null while
  /// the homeserver is being asked.
  AcceptedName? _beginningOf(NetworkHandle handle) {
    if (isPhoneSms(handle)) return (answered: true, name: null);
    final room = _client.getRoomById(handle.roomId ?? '');
    return room?.membership == sdk.Membership.join
        ? _acceptedIn(room!, handle)
        : (answered: null, name: null);
  }

  @override
  NameMerges get nameMerges => _nameMerges;
  NameMerges _nameMerges = (merges: const [], complete: false);
  bool _nameMergesDirty = false;

  NameMerges _findNameMerges() {
    if (_awaitsContacts) return (merges: const [], complete: false);
    bool hasChat(NetworkHandle handle) =>
        isPhoneSms(handle) ||
        _client.getRoomById(handle.roomId ?? '')?.membership ==
            sdk.Membership.join;

    final found = <String, List<MergeDecision>>{};
    for (final decision in _graph.autoMerges) {
      final [a, b] = [
        for (final id in decision.pair.split('|')) _graph.handleFor(id),
      ];
      if (a == null || b == null || !hasChat(a) || !hasChat(b)) continue;
      if (_isMoreThanName(a, b)) continue;
      (found[_graph.contactIdOf(a.id)!] ??= []).add(decision);
    }
    var complete = true;
    final merges = <NameMerge>[];
    for (final MapEntry(key: contactId, value: decisions) in found.entries) {
      final ids = {for (final d in decisions) ...d.pair.split('|')};
      final parts = [
        for (final part in _graph.partsWithout(contactId, {
          for (final d in decisions) d.pair,
        }))
          [
            for (final id in part)
              if (_graph.handleFor(id) case final handle? when hasChat(handle))
                handle,
          ],
      ]..removeWhere((part) => part.isEmpty);
      // The user merged them another way as well: there is nothing to take
      // apart.
      if (parts.length < 2) continue;
      final chats = [for (final part in parts) ...part];
      final renamed = <String, String>{};
      final unanswered = <String>{};
      var known = true;
      for (final handle in chats) {
        final began = _beginningOf(handle);
        // Those the user put there are not in question; what there is to say
        // about them follows.
        if (began == null && ids.contains(handle.id)) known = false;
        if (began?.answered == false) unanswered.add(handle.id);
        if (_renamedFrom(began, handle) case final name?) {
          renamed[handle.id] = name;
        }
      }
      if (!known) {
        complete = false;
        continue;
      }
      merges.add(
        NameMerge(
          contactId: contactId,
          name: chats
              .map((h) => h.displayName ?? '')
              .firstWhere(
                (name) => name.isNotEmpty,
                orElse: () => chats.first.remoteId,
              ),
          parts: parts,
          decisions: decisions,
          renamed: renamed,
          unanswered: unanswered,
        ),
      );
    }
    merges.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return (merges: merges, complete: complete);
  }

  @override
  WeftMessage? lastMessageIn(NetworkHandle chat) {
    final room = _client.getRoomById(chat.roomId ?? '');
    if (room != null) return _chatFromRoom(room).lastMessage;
    return _sms?.chats
        .where((thread) => thread.id == chat.roomId)
        .firstOrNull
        ?.lastMessage;
  }

  final Map<String, Future<String?>> _usernames = {};

  @override
  Future<String?> usernameOf(NetworkHandle chat) {
    final id = chat.matrixUserId;
    if (!isBridgeAccount(id, chat.network, ownId: _client.userID, bot: false)) {
      return Future.value();
    }
    return _usernames[id] ??= _askForUsername(id, chat.network);
  }

  Future<String?> _askForUsername(String userId, ChatNetwork network) {
    final answer = Completer<String?>();
    _profileLane.add(() async {
      try {
        final profile = await _client.getUserProfile(userId);
        final stated = profile.additionalProperties[bridgeIdentifiersKey];
        answer.complete(
          (stated is List ? stated : const <Object?>[])
              .map((id) => usernameFromIdentifier(id, network))
              .nonNulls
              .firstOrNull,
        );
      } on Object catch (error) {
        debugPrint('weft: profile fetch failed: ${error.runtimeType}');
        // Asked again the next time it is wanted.
        _usernames.remove(userId)?.ignore();
        answer.complete(null);
      }
    });
    return answer.future;
  }

  @override
  NameMergeUndo keepNameMerge(NameMerge merge) {
    _graph.confirmMerges([for (final d in merge.decisions) d.pair]);
    _mergesChanged();
    return NameMergeUndo(merge.decisions);
  }

  @override
  NameMergeUndo separateNameMerge(
    NameMerge merge, {
    Set<NetworkHandle> leaving = const {},
  }) {
    final pairs = {for (final d in merge.decisions) d.pair};
    final contactId = _graph.contactIdOf(merge.chats.first.id)!;
    final List<MergeDecision> before;
    final left = <String, Set<String>>{};
    if (leaving.isEmpty) {
      final parts = _graph.partsWithout(contactId, pairs);
      before = _graph.separateMerges(pairs);
      for (final (i, part) in parts.indexed) {
        for (final a in part) {
          for (final b in parts.skip(i + 1).expand((other) => other)) {
            left[pairKey(a, b)] = {a, b, SeparatedChats.unsure};
          }
        }
      }
    } else {
      final taken = _graph.takeOut(
        contactId,
        who: {for (final handle in leaving) handle.id},
        pairs: pairs,
      );
      before = taken.before;
      for (final (gone, stayed) in taken.apart) {
        left[pairKey(gone, stayed)] = {gone};
      }
    }
    if (_settings case final settings?) {
      final chats = SeparatedChats(settings)..forget(left.keys.toSet());
      chats.own = {...chats.own, ...left};
    }
    final undo = _undo = NameMergeUndo(before, pairs: left.keys.toSet());
    _separationsDirty = true;
    _mergesChanged();
    return undo;
  }

  /// The last answer that can be taken back, and what was tidied up for it.
  NameMergeUndo? _undo;

  @override
  void restoreNameMerge(NameMergeUndo answer) {
    _graph.restore(answer.decisions);
    if (identical(answer, _undo)) _undo = null;
    _leftHere.removeWhere((pair, _) => answer.pairs.contains(pair));
    if (_settings case final settings? when answer.pairs.isNotEmpty) {
      SeparatedChats(settings).forget(answer.pairs);
      for (final MapEntry(:key, value: (:before, :after))
          in answer.settings.entries) {
        // Something newer stays.
        if (settings.getString(key) != after) continue;
        before == null ? settings.remove(key) : settings.setString(key, before);
      }
    }
    _mergesChanged();
    if (answer.pairs.isNotEmpty) _onRestored?.call(answer.rooms);
  }

  void _mergesChanged() {
    _nameMergesDirty = true;
    _invalidateTimelines();
    _persistGraph();
    _rebuild();
  }

  bool _isSettled(NetworkHandle handle) {
    if (isPhoneSms(handle)) return true;
    if (!_filed.contains(handle.id)) return false;
    final room = _client.getRoomById(handle.roomId ?? '');
    return room != null &&
        room.membership == sdk.Membership.join &&
        _requestStateOf(room) != ChatRequestState.pending &&
        _keptItsName(room, handle);
  }

  /// Whether the user has taken up the chat with [handle], and under the name
  /// they have now. That it was read says nothing, and a name somebody took on
  /// later is not the one the user said yes to.
  ///
  /// False as long as it is not known; then it is looked up, and merging is
  /// tried again.
  bool _keptItsName(sdk.Room room, NetworkHandle handle) =>
      switch (_acceptedIn(room, handle)) {
        final accepted? => isStillCalled(accepted, handle.displayName),
        null => false,
      };

  /// Under what name the user took up the chat with [handle] in [room], or
  /// null while it is looked up.
  AcceptedName? _acceptedIn(sdk.Room room, NetworkHandle handle) {
    if (_acceptedNameOf(room) case final name?) {
      return (answered: true, name: name);
    }
    if (_acceptedNames[room.id] case final accepted?) return accepted;
    if (!_namesPaused && _namesLookedUp.add(room.id)) {
      _nameLookups++;
      _askedAbout[room.id] = room.lastEvent?.eventId;
      _profileLane.add(() async {
        try {
          // The server has had enough since this one was queued.
          if (_namesPaused) {
            _namesLookedUp.remove(room.id);
            return;
          }
          _acceptedNames[room.id] = await readAcceptedName(
            room,
            handle.matrixUserId,
            ownId: _client.userID!,
            accepted: _isAccepted(room),
            isBot: (id) => _isBridgeBot(id, handle.network),
          );
        } on Object catch (error) {
          debugPrint('weft: reading the first answer: ${error.runtimeType}');
          if (error is sdk.MatrixException &&
              error.error == sdk.MatrixError.M_LIMIT_EXCEEDED) {
            _namesLookedUp.remove(room.id);
            _pauseNames(_retryAfter(error));
            return;
          }
          // It will not say so later either.
          if (error is sdk.MatrixException &&
              const {
                sdk.MatrixError.M_FORBIDDEN,
                sdk.MatrixError.M_NOT_FOUND,
                sdk.MatrixError.M_UNRECOGNIZED,
              }.contains(error.error)) {
            _acceptedNames[room.id] = (answered: null, name: null);
            return;
          }
          // Without a connection nobody has answered yet.
          Timer(const Duration(seconds: 45), () {
            _namesLookedUp.remove(room.id);
            _handlesDirty = true;
          });
        } finally {
          // Once for all of them: a pass compares every pair.
          if (--_nameLookups == 0) {
            _storeFirstNames();
            _handlesDirty = true;
            _scheduleRebuild();
          }
        }
      });
    }
    return null;
  }

  bool _isBridgeBot(String userId, ChatNetwork network) {
    bool isBridges({required bool bot}) =>
        isBridgeAccount(userId, network, ownId: _client.userID, bot: bot);
    return isBridges(bot: true) && !isBridges(bot: false);
  }

  /// Under what name each chat was taken up, by room, as far as anybody had to
  /// know; see [readAcceptedName].
  late final Map<String, AcceptedName> _acceptedNames = {
    for (final MapEntry(:key, :value)
        in (_settings?.getJson(WeftSettings.firstNames) ?? const {}).entries)
      if (value is String) key: (answered: true, name: value),
  };

  /// Keeps the names that were found: what somebody was called at the first
  /// answer does not change, and need not be asked again on every start.
  void _storeFirstNames() {
    final names = {
      for (final MapEntry(:key, :value) in _acceptedNames.entries)
        if (value.answered == true && _client.getRoomById(key) != null)
          key: ?value.name,
    };
    if (names.isNotEmpty) _settings?.setJson(WeftSettings.firstNames, names);
  }

  final Set<String> _namesLookedUp = {};
  int _nameLookups = 0;

  /// The newest message in a room when it was last looked up. That one is not
  /// asked about again, whatever the answer was.
  final Map<String, String?> _askedAbout = {};

  /// Until when the homeserver wants no more of these questions.
  DateTime? _namesPausedUntil;
  Timer? _namesPause;
  bool get _namesPaused => _namesPausedUntil?.isAfter(clock.now()) ?? false;

  static Duration _retryAfter(sdk.MatrixException error) {
    final wait = Duration(milliseconds: error.retryAfterMs ?? 45000);
    // "At once" would be asked again and again.
    const least = Duration(seconds: 1);
    return wait < least ? least : wait;
  }

  void _pauseNames(Duration wait) {
    final until = clock.now().add(wait);
    // Several were on their way at once, and the longest wait counts.
    if (_namesPausedUntil?.isAfter(until) ?? false) return;
    _namesPausedUntil = until;
    _namesPause?.cancel();
    _namesPause = Timer(wait, () {
      _namesPausedUntil = null;
      _handlesDirty = true;
      _scheduleRebuild();
    });
  }

  /// Forgets that nobody has answered in [room], now that somebody has.
  void _noticeAnswer(sdk.Room room) {
    final known = _acceptedNames[room.id];
    if (known == null || known.answered == true) return;
    final last = room.lastEvent;
    final wrote =
        last != null &&
        isOwnAnswer(last, _client.userID) != false &&
        // One that has not been sent is not in the history yet.
        last.status.isSent &&
        last.eventId != _askedAbout[room.id];
    if (!wrote && !_isAccepted(room)) return;
    _acceptedNames.remove(room.id);
    _namesLookedUp.remove(room.id);
    _handlesDirty = true;
    _scheduleRebuild();
  }

  /// Whether a merge nobody asked for may keep [handle]. One without a chat
  /// here has nothing to take apart.
  bool _mayStayMerged(NetworkHandle handle) {
    if (isPhoneSms(handle) || _filed.contains(handle.id)) return true;
    final membership = _client.getRoomById(handle.roomId ?? '')?.membership;
    return membership != sdk.Membership.join &&
        membership != sdk.Membership.invite;
  }

  /// Keeps which chats were taken out of a contact, until the user has read
  /// it; see [SeparatedChats].
  void _noteSeparated(List<(NetworkHandle, NetworkHandle)> pairs) {
    debugPrint('weft: took ${pairs.length} automatic merges apart');
    final settings = _settings;
    if (settings == null) return;
    final chats = SeparatedChats(settings);
    chats.own = {
      ...chats.own,
      for (final (a, b) in pairs)
        pairKey(a.id, b.id): {
          for (final handle in [a, b])
            if (!_mayStayMerged(handle)) handle.id,
        },
    };
    chats.add([
      for (final (a, b) in pairs)
        for (final (chat, from) in [(a, b), (b, a)])
          if (!_mayStayMerged(chat))
            SeparatedChat(
              id: chat.id,
              from: from.id,
              name: chat.displayName ?? chat.remoteId,
            ),
    ]);
  }

  bool _separationsDirty = false;

  /// Hands every chat that was taken out of a contact to [_onSeparated], once
  /// on each device: also one that another device took out, or this one while
  /// nobody could tidy up after it. Those this device took out also go to
  /// [_onSeparatedHere] or [_onSeparatedUnsure], unless another has seen to
  /// them.
  void _tidySeparated() {
    final settings = _settings;
    final report = _onSeparated;
    if (!_separationsDirty || settings == null || report == null) return;
    _separationsDirty = false;
    final chats = SeparatedChats(settings);
    final own = chats.own;
    final apart = {
      for (final decision in _graph.decisions)
        if (decision.verdict == MergeVerdict.rejected &&
            // By hand, only what was merged by itself.
            (decision.source == MergeDecisionSource.auto ||
                own.containsKey(decision.pair) ||
                chats.leftBy(decision.pair) != null))
          decision.pair,
    };
    final wasOpen = _reportOpen(chats);
    final before = chats.done;
    if (apart.isEmpty && before.isEmpty && own.isEmpty) return;

    final done = before.intersection(apart);
    final separated = <String, List<Separation>>{};
    for (final pair in apart.difference(done)) {
      final found = _separationsOf(pair, chats.leftBy(pair) ?? own[pair]);
      // One of the rooms may still be on its way here.
      if (found == null) continue;
      separated[pair] = found;
      done.add(pair);
    }
    _handOver(separated, report);
    // What was meant for one of them alone still goes to them: after a merge
    // that was taken back, and where the user has chosen them since.
    final alone = {
      for (final MapEntry(key: pair, :value) in separated.entries)
        if (wasOpen.contains(pair) ||
            (chats.leftBy(pair)?.contains(SeparatedChats.undone) ?? false))
          for (final chat in value) ...chat.rooms,
    };
    if (alone.isNotEmpty) {
      chats.held = {
        for (final room in chats.held)
          alone.contains(room) ? '${SeparatedChats.onlyMerged}$room' : room,
      };
    }
    if (!setEquals(done, before)) chats.done = done;

    final reportHere = _onSeparatedHere;
    if (own.isEmpty || !_settingsCurrent || reportHere == null) return;
    final here = <String, List<Separation>>{};
    final unsure = <String, List<Separation>>{};
    final waiting = <String, Set<String>>{};
    for (final MapEntry(key: pair, value: left) in own.entries) {
      if (!apart.contains(pair) || chats.leftBy(pair) != null) continue;
      final found = _separationsOf(pair, left);
      if (found == null) {
        waiting[pair] = left;
        continue;
      }
      final who = left.difference(const {SeparatedChats.unsure});
      (who.length < left.length ? unsure : here)[pair] = found;
      chats.setLeftBy(pair, who);
    }
    _handOver(here, reportHere);
    if (_onSeparatedUnsure case final report?) _handOver(unsure, report);
    chats.own = waiting;
  }

  /// Holds back what is scheduled for two that came apart without a word about
  /// who left, and lets go what is the contact's once it has come. Answers the
  /// pairs nobody had said that about before.
  Set<String> _reportOpen(SeparatedChats chats) {
    final before = chats.open;
    final rooms = {
      for (final handle in _graph.handles) handle.id: ?handle.roomId,
    };
    final open = {
      for (final former in _formerRooms.values)
        for (final pair in _wordOn(former).open)
          pair: [for (final id in pair.split('|')) ?rooms[id]],
    };
    final fresh = {...open}..removeWhere((pair, _) => before.containsKey(pair));
    final settled = {...before}
      ..removeWhere((pair, _) => open.containsKey(pair));
    if (fresh.isEmpty && settled.isEmpty) return const {};
    chats
      ..open = open
      ..held = {
        ...chats.held,
        for (final pair in fresh.values)
          for (final room in pair) '${SeparatedChats.onlyMerged}$room',
      }
      ..released = {
        ...chats.released,
        for (final MapEntry(key: pair, :value) in settled.entries)
          for (final room in value)
            if (!(chats.saidOf(pair)?.who.any((id) => rooms[id] == room) ??
                false))
              '${SeparatedChats.notYetDue}$room',
      };
    _onOpen?.call();
    return settled.keys.toSet();
  }

  /// Hands [found], by pair, to [report], and keeps what that changes for
  /// those the user may still take back.
  void _handOver(
    Map<String, List<Separation>> found,
    void Function(List<Separation> separated) report,
  ) {
    final undo = _undo;
    final settings = _settings;
    final undoable = <Separation>[];
    final others = <Separation>[];
    for (final MapEntry(key: pair, :value) in found.entries) {
      (undo != null && undo.pairs.contains(pair) ? undoable : others).addAll(
        value,
      );
    }
    if (others.isNotEmpty) report(others);
    if (undoable.isEmpty || undo == null || settings == null) return;
    final before = settings.all();
    report(undoable);
    undo
      ..note(before, settings.all())
      ..rooms.addAll([for (final chat in undoable) ...chat.rooms]);
  }

  /// Which chats left a contact when [pair] was taken apart: those of [left],
  /// or while no device has said who that is, those that may not be merged.
  /// None when the two are in one contact again another way, and null while
  /// that cannot be told.
  List<Separation>? _separationsOf(String pair, Set<String>? left) {
    final [a, b] = [for (final id in pair.split('|')) _graph.handleFor(id)];
    if (a == null || b == null) return null;
    final contactOfA = _graph.contactIdOf(a.id)!;
    final contactOfB = _graph.contactIdOf(b.id)!;
    if (contactOfA == contactOfB) return const [];
    bool leaves(NetworkHandle handle) =>
        left?.contains(handle.id) ?? !_mayStayMerged(handle);
    final found = [
      if (leaves(a)) _separation(a, contactOfB),
      if (leaves(b)) _separation(b, contactOfA),
    ];
    return found.isEmpty ? null : found;
  }

  Separation _separation(NetworkHandle handle, String contactId) {
    final contact = _graph.handlesInContact(contactId);
    final contactRooms = {for (final other in contact) ?other.roomId};
    final mergedId = '$_mergedPrefix$contactId';
    return (
      rooms: {
        ?handle.roomId,
        for (final room in _client.rooms)
          if (_peerOf(room) == handle.matrixUserId) room.id,
      }.difference(contactRooms),
      contactRooms: contactRooms,
      contactNetworks: {for (final other in contact) other.network},
      mergedId: mergedId,
      onlyChat: _chatById.containsKey(mergedId)
          ? null
          : contactRooms
                .map((id) => _chatByRoomId[id]?.id)
                .nonNulls
                .firstOrNull,
    );
  }

  /// The handles whose chat the bridge on the user's own server filed.
  Set<String> _filed = const {};

  /// The handles the user merged with another by hand.
  Set<String> _mergedByHand = const {};

  /// Asked several times for each chat on every rebuild, so the answer is kept
  /// for as long as the bridge state it was read from is the same.
  bool _isFiled(sdk.Room room, String peerId) {
    final events = [
      for (final type in bridgeStateEventTypes) ...?room.states[type]?.values,
    ];
    if (events.isEmpty) return false;
    final known = _filedBy[room.id];
    if (known != null &&
        known.peerId == peerId &&
        listEquals(known.events, events)) {
      return known.filed;
    }
    final filed = isBridgedChatWith(room, peerId, _networkOf(room));
    _filedBy[room.id] = (peerId: peerId, events: events, filed: filed);
    return filed;
  }

  final Map<
    String,
    ({String peerId, List<sdk.StrippedStateEvent> events, bool filed})
  >
  _filedBy = {};

  /// Whether the user's own bridge to [network] wrote bridge state in [room].
  bool _bridgeWroteIn(sdk.Room room, ChatNetwork network) => [
    for (final type in bridgeStateEventTypes) ...?room.states[type]?.values,
  ].any((event) => writtenByBridge(event, network, room));

  /// Whether [peerId] is in [room], as far as the server has said. A chat that
  /// was accepted counts as one with whoever its invitation named.
  bool _holds(sdk.Room room, String peerId) {
    final heroes = room.summary.mHeroes;
    return heroes == null || heroes.isEmpty || heroes.contains(peerId);
  }

  /// How sure it is that [room] is the chat with [peerId], who may have
  /// several: what the bridge filed, then what they are in, and an open
  /// invitation last.
  int _standingOf(sdk.Room room, String peerId, {required bool filed}) => filed
      ? 3
      : room.membership == sdk.Membership.invite
      ? 0
      : _holds(room, peerId)
      ? 2
      : 1;

  void _refreshIdentityGraph() {
    // One handle per person, whatever number of rooms they are the peer of.
    // A handle names one room, and the last room listed for a peer is the one
    // it has always ended up naming; but written once per room, a peer with an
    // old DM next to the bridge's portal was stored twice a pass — once
    // naming each room — and every pass "changed" it. That marked the handles
    // dirty on every sync, and a dirty pass scores every pair of handles for
    // a merge: on an account with a few hundred contacts, over half a second
    // on the UI thread after each sync, which is what typing ran into.
    final handles = <String, NetworkHandle>{};
    final standing = <String, int>{};
    final filed = <String>{};
    for (final room in _client.rooms) {
      if (room.isSpace) continue;

      final peerId = _peerOf(room);
      if (peerId == null) continue;

      final isFiled = _isFiled(room, peerId);
      final stands = _standingOf(room, peerId, filed: isFiled);
      if (stands < (standing[peerId] ?? 0)) continue;
      standing[peerId] = stands;
      if (isFiled) filed.add(peerId);

      final network = _networkOf(room);
      final peer = room.unsafeGetUserFromMemoryOrFallback(peerId);

      final handle = NetworkHandle(
        id: peerId,
        network: network,
        remoteId: _remoteIdFor(peerId, network),
        matrixUserId: peerId,
        roomId: room.id,
        displayName: _peerDisplayName(room, peerId) ?? peer.calcDisplayname(),
        avatarUrl:
            _thumbnail(peer.avatarUrl?.toString()) ??
            _thumbnail(_profiles[peerId]?.avatarUrl?.toString()) ??
            // Kept rather than blanked while nobody has answered: writing
            // null over a stored picture here made every handle look changed
            // on the first rebuild of a run, and changed again when its
            // profile landed — two SQLite writes and two merge passes per
            // contact, per launch, for a row that ended where it began.
            _remembered(room, peerId).avatarUrl,
        phoneE164: _phoneOf(peerId, network, room: room),
      );
      handles[peerId] = handle;
    }
    if (!setEquals(filed, _filed)) {
      _filed = filed;
      _handlesDirty = true;
    }
    _noteReplacedRooms(handles.values);
    for (final handle in handles.values) {
      _graph.upsertHandle(handle);
      // Written to SQLite only when something actually changed: the graph
      // refresh runs on every (debounced) sync, and re-writing several dozen
      // identical rows each pass was a solid slice of the first minute's
      // scroll jank.
      if (_persistHandle(handle)) _handlesDirty = true;
    }

    // SMS contributes handles in exactly the same shape, which is the whole
    // reason no merge code changed for this network: `MergeScorer` normalises
    // `phoneE164` on both sides and raises `phoneExact` at 0.95, so an SMS
    // thread and a WhatsApp chat for one number become a suggestion in the
    // existing merge screen, with the existing "Same phone number" evidence.
    for (final handle in _sms?.handles ?? const <NetworkHandle>[]) {
      _graph.upsertHandle(handle);
      // Through the same guard as the rooms above, which it was not before: an
      // SMS thread is rewritten on every rebuild, and the rebuilds come every
      // 300ms once the inbox is live.
      _persistHandle(handle);
    }
  }

  @override
  Map<String, String> get replacedRooms => _replacedRooms;

  late Map<String, String> _replacedRooms = Map.unmodifiable({
    for (final MapEntry(:key, :value)
        in (_settings?.getJson(WeftSettings.replacedRooms) ?? const {}).entries)
      if (value is String) key: value,
  });

  /// Notes the rooms that another one took the place of. Asked before the
  /// graph is told of [handles], while it still has the room each of them had.
  void _noteReplacedRooms(Iterable<NetworkHandle> handles) {
    // Until the first sync is over, a room can be missing that is only late.
    if (receivingFirstSync) return;
    final found = <String, String>{};
    for (final handle in handles) {
      final was = _graph.handleFor(handle.id)?.roomId;
      final now = handle.roomId;
      if (was == null || now == null || was == now) continue;
      final old = _client.getRoomById(was);
      // With both there, these are two chats with one person.
      if (old == null ||
          old.membership == sdk.Membership.leave ||
          _successorOf(old) == now) {
        found[was] = now;
      }
    }
    for (final room in _client.rooms) {
      final next = _successorOf(room);
      if (next == null || _replacedRooms[room.id] == next) continue;
      final successor = _client.getRoomById(next);
      if (successor == null || _peerOf(room) != _peerOf(successor)) continue;
      // Both have to say so: anybody can make a room that claims to follow
      // another, and in a chat with one person so can they.
      final before = successor
          .getState(sdk.EventTypes.RoomCreate)
          ?.content
          .tryGetMap<String, Object?>('predecessor')?['room_id'];
      if (before == room.id) found[room.id] = next;
    }
    if (found.entries.every((e) => _replacedRooms[e.key] == e.value)) return;
    final all = {..._replacedRooms, ...found};
    // Straight to the room that is there now, however often it changed.
    String last(String room) {
      final seen = {room};
      var at = room;
      while (all[at] != null && seen.add(all[at]!)) {
        at = all[at]!;
      }
      return at;
    }

    _replacedRooms = Map.unmodifiable({
      for (final room in all.keys)
        if (last(room) != room) room: last(room),
    });
    _settings?.setJson(WeftSettings.replacedRooms, _replacedRooms);
  }

  static String? _successorOf(sdk.Room room) => room
      .getState(sdk.EventTypes.RoomTombstone)
      ?.content
      .tryGet<String>('replacement_room');

  /// The handle as [IdentityStore.upsertHandle] would store it — which is the
  /// handle plus whichever contact the graph currently puts it in.
  NetworkHandle _asPersisted(NetworkHandle handle) =>
      handle.copyWith(unifiedContactId: _graph.contactIdOf(handle.id));

  /// Writes [handle] to the identity store unless the row already says exactly
  /// this, and reports whether it wrote.
  bool _persistHandle(NetworkHandle handle) {
    final persisted = _asPersisted(handle);
    // The handle this run last compared, field for field, before any string
    // is built: the fingerprint below is a JSON encoding of ten values, and
    // on a rebuild where nothing moved it was encoded for every conversation
    // only to equal the one already held. The fingerprint stays the
    // authority on what the database says — this only spares asking it a
    // question whose answer cannot have changed.
    final last = _lastPersisted[handle.id];
    if (last != null && _sameRow(last, persisted)) return false;
    _lastPersisted[handle.id] = persisted;

    final fingerprint = handleFingerprint(persisted);
    if (_handleFingerprints[handle.id] == fingerprint) return false;
    _handleFingerprints[handle.id] = fingerprint;
    _store?.upsertHandle(persisted);
    return true;
  }

  final Map<String, NetworkHandle> _lastPersisted = {};

  /// Whether two handles would be stored as the same row — the fields
  /// [handleFingerprint] covers, compared directly.
  static bool _sameRow(NetworkHandle a, NetworkHandle b) =>
      a.network == b.network &&
      a.remoteId == b.remoteId &&
      a.matrixUserId == b.matrixUserId &&
      a.roomId == b.roomId &&
      a.displayName == b.displayName &&
      a.avatarUrl == b.avatarUrl &&
      a.phoneE164 == b.phoneE164 &&
      a.email == b.email &&
      a.avatarDHash == b.avatarDHash &&
      a.unifiedContactId == b.unifiedContactId;

  /// The phone number of [peerId], or null when nobody says.
  ///
  /// Only for the bridge's chat with them in [room], and without a room only
  /// for the bridge's own stand-in: anybody can give an account elsewhere a
  /// name with a number in it.
  ///
  /// On most networks the account id is no number, however it looks; see
  /// [phoneFromRemoteId]. For somebody whose number WhatsApp hides, it is what
  /// the bridge says it is: in the chat's own id, in their profile or in the
  /// history of [room], and until that is read, what was stored before.
  String? _phoneOf(String peerId, ChatNetwork network, {sdk.Room? room}) {
    if (room == null
        ? !isBridgeAccount(peerId, network, ownId: _client.userID, bot: false)
        : !_isFiled(room, peerId)) {
      return null;
    }
    final remoteId = _remoteIdFor(peerId, network);
    if (!isHiddenPhoneId(network, remoteId)) {
      return phoneFromRemoteId(network, remoteId);
    }
    if (room != null) {
      if (phoneOfPortal(room) case final phone?) return phone;
      _askForPhone(peerId, room);
    }
    return _statedPhones[peerId] ?? _graph.handleFor(peerId)?.phoneE164;
  }

  /// The numbers bridges gave for hidden ids on this run.
  final Map<String, String> _statedPhones = {};
  final Set<String> _phonesAsked = {};

  /// The number a bridge put into somebody's [profile], or null.
  static String? _statedPhone(sdk.ProfileInformation profile) {
    final stated = profile.additionalProperties[bridgeIdentifiersKey];
    if (stated is! List) return null;
    final phones = {for (final id in stated) ?phoneFromIdentifier(id)};
    // Several numbers do not say which one is the messenger's.
    return phones.length == 1 ? phones.single : null;
  }

  /// Asks once per run whose number the hidden id [peerId] stands for, while
  /// there is an address book to find it in.
  void _askForPhone(String peerId, sdk.Room room) {
    if (_contacts.isEmpty || !_phonesAsked.add(peerId)) return;
    _profileLane.add(() async {
      final known = _graph.handleFor(peerId)?.phoneE164;
      var failed = false;
      try {
        final profile = await _client.getUserProfile(peerId);
        if (_statedPhone(profile) case final phone?) {
          _statedPhones[peerId] = phone;
        }
      } on Object catch (error) {
        failed = error is! sdk.MatrixException;
        debugPrint('weft: profile fetch failed: ${error.runtimeType}');
      }
      if (!_statedPhones.containsKey(peerId) && known == null) {
        try {
          final left = await _client.getMembersByRoom(
            room.id,
            membership: sdk.Membership.leave,
          );
          final phone = phoneBeforeHiding(room, peerId, left ?? const []);
          if (phone != null) _statedPhones[peerId] = phone;
        } on Object catch (error) {
          failed |= error is! sdk.MatrixException;
          debugPrint('weft: member history failed: ${error.runtimeType}');
        }
      }
      if (_statedPhones[peerId] case final phone?) {
        if (phone != known) _scheduleRebuild();
      } else if (failed) {
        // Without a connection nobody has answered yet.
        Timer(const Duration(seconds: 45), () => _phonesAsked.remove(peerId));
      }
    });
  }

  /// Bridge ghosts encode the remote identifier in their localpart.
  static String _remoteIdFor(String matrixUserId, ChatNetwork network) =>
      ghostRemoteId(matrixUserId, network);

  String? _thumbnail(String? mxc) {
    if (mxc == null) return null;
    // Remembered per mxc URI. Every conversation's picture is turned into a
    // URL several times on every rebuild — once for the handle, once for the
    // row, once more for a fetched profile — and each turn parses one `Uri`
    // and builds another to arrive at the string it arrived at last time.
    if (_thumbnailsFor != _authenticatedMedia) {
      _thumbnailsFor = _authenticatedMedia;
      _thumbnailUrls.clear();
    }
    return _thumbnailUrls.putIfAbsent(
      mxc,
      () => mxcToThumbnailUrl(
        _client,
        mxc,
        authenticatedMedia: _authenticatedMedia,
      ),
    );
  }

  final Map<String, String?> _thumbnailUrls = {};

  /// Which media endpoint [_thumbnailUrls] was built against; the probe can
  /// change the answer once, early in a run.
  bool? _thumbnailsFor;

  /// Per-room answers that are expensive to compute and effectively never
  /// change for a given room: which network it belongs to, whether it is a
  /// bridge's management room, and which bot serves it. Each involves walking
  /// the member list, and each used to be recomputed for every room on every
  /// rebuild.
  final Map<String, ChatNetwork> _networkCache = {};
  final Map<String, bool> _serviceCache = {};
  final Map<String, String?> _botCache = {};

  ChatNetwork _networkOf(sdk.Room room) =>
      _networkCache[room.id] ??= networkForRoom(room);

  final Map<String, BridgeIdentity?> _unknownBridgeCache = {};

  /// The bridge behind [room] when Weft has no network for it, its picture
  /// ready to fetch.
  BridgeIdentity? _unknownBridgeOf(sdk.Room room) {
    if (_networkOf(room) != ChatNetwork.unknown) return null;
    final bridge = _unknownBridgeCache.containsKey(room.id)
        ? _unknownBridgeCache[room.id]
        : _unknownBridgeCache[room.id] = unknownBridgeOf(room);
    if (bridge == null) return null;
    return BridgeIdentity(
      id: bridge.id,
      name: bridge.name,
      avatarUrl: _thumbnail(bridge.avatarUrl),
    );
  }

  /// The bridge's service bot in [room], from its `m.bridge` state, or null.
  ///
  /// The bot is a member of every portal room it manages, and it poisons any
  /// computation that treats members as people: DM detection, hero-derived
  /// titles, avatars. Reading it from state rather than pattern-matching on
  /// localparts means a bridge with an unconventional bot name still works.
  String? _bridgeBotOf(sdk.Room room) {
    if (_botCache.containsKey(room.id)) return _botCache[room.id];
    return _botCache[room.id] = _computeBridgeBot(room);
  }

  String? _computeBridgeBot(sdk.Room room) {
    for (final type in bridgeStateEventTypes) {
      final states = room.states[type];
      if (states == null) continue;
      for (final event in states.values) {
        final bot = event.content['bridgebot'];
        if (bot is String && bot.isNotEmpty) return bot;
      }
    }
    return null;
  }

  /// The person this room is a conversation *with*, when it is one.
  ///
  /// `m.direct` first — but bridge portal rooms are only in `m.direct` when
  /// the bridge bothered to put them there, and several do not. A two-person
  /// room still names the other side in its summary heroes, so that is the
  /// fallback; without it every bridged DM outside `m.direct` was treated as
  /// a group and never looked up its contact's picture at all.
  ///
  /// The bridge bot does not count as a person: a portal DM has *three*
  /// members — the user, the contact's ghost, and the bot — and counting the
  /// bot made every such DM look like a group.
  /// Cached per room: the peer of a DM never changes, and this walks the
  /// member summary and participants — six times per room per rebuild before
  /// the cache, all of it on the UI thread during the initial sync storm.
  final Map<String, String?> _peerCache = {};

  String? _peerOf(sdk.Room room) {
    // Somebody who was once in it may still be named by its summary.
    if (_notes.isNote(room)) return null;
    if (_peerCache.containsKey(room.id)) return _peerCache[room.id];
    return _peerCache[room.id] = _computePeerOf(room);
  }

  /// Drops the cached answers a sync may have changed.
  ///
  /// The peer of a DM never changes, but whether a room *is* one can: a chat
  /// the user just started reaches the inbox before `m.direct` names it, and
  /// a cached "no peer" from that first look kept it a group — with a member
  /// list instead of a person, and no handle the merge picker could find —
  /// until the app restarted.
  void _forgetStalePeers(sdk.SyncUpdate update) {
    final stale = roomsWithStalePeers(update);
    if (stale == null) {
      _doubles.clear();
      _peerCache.clear();
      _botCache.clear();
      return;
    }
    for (final id in stale) {
      _doubles.remove(id);
      _peerCache.remove(id);
      _botCache.remove(id);
    }
  }

  String? _computePeerOf(sdk.Room room) {
    if (isStatusBroadcastRoom(room)) return null;
    final direct = room.directChatMatrixID;
    if (direct != null) return direct;

    final bot = _bridgeBotOf(room);
    final joined = room.summary.mJoinedMemberCount ?? 0;
    final invited = room.summary.mInvitedMemberCount ?? 0;
    if (joined + invited > (bot == null ? 2 : 3)) return null;

    final ownId = _client.userID;
    for (final hero in room.summary.mHeroes ?? const <String>[]) {
      if (hero != ownId && hero != bot) return hero;
    }
    // Some servers send no heroes at all. The member events the room holds
    // still say who the other person is — joined, or invited and not yet
    // there, as in a chat the user has only just started. Only when the
    // server has counted the members: lazy loading holds just a few of a big
    // group's, and one of them must not pass for the whole room.
    if (room.summary.mJoinedMemberCount == null) return null;
    return peerFromMembers(
      room.states[sdk.EventTypes.RoomMember]?.values.map(
        (event) => (
          userId: event.stateKey ?? '',
          membership: event.content['membership'],
        ),
      ),
      ownId: ownId,
      bot: bot,
    );
  }

  /// What the inbox calls this room.
  ///
  /// The SDK's `getLocalizedDisplayname` names an unnamed room after its
  /// heroes — for a bridged DM that produced "WhatsApp bridge bot, Anna (WA)",
  /// because the bot is a hero too. An explicitly named room keeps its name;
  /// an unnamed conversation is named after the person it is with.
  String _titleFor(sdk.Room room) {
    final peerId = _peerOf(room);
    // The user's own name for this person outranks whatever the network or
    // the room state calls them.
    if (peerId != null) {
      final fromContacts = _contactIn(room, peerId)?.name;
      if (fromContacts != null) return fromContacts;
    }
    if (peerId == null) return room.getLocalizedDisplayname();

    final explicit = room.getState(sdk.EventTypes.RoomName)?.content['name'];
    if (explicit is String && explicit.trim().isNotEmpty) {
      return stripNetworkTag(explicit);
    }

    final resolved = _peerDisplayName(room, peerId);
    if (resolved != null) return resolved;
    // The member event is lazy-loaded and no profile is cached yet; ask once
    // and name the chat after the peer's own identifier meanwhile — a phone
    // number is a worse name than "Anna" but a far better one than
    // "WhatsApp bridge bot, Anna (WA)".
    _ensureProfile(peerId, room: room);
    return stripNetworkTag(_remoteIdFor(peerId, _networkOf(room)));
  }

  /// Room avatar, else the DM partner's member event, else a fetched profile.
  ///
  /// The third step is the one that matters in practice: rooms sync with
  /// lazy-loaded members, so a bridged contact's member event — and with it
  /// their avatar — is usually not in memory at all. No amount of fixing the
  /// URL helps when the source mxc is simply absent.
  @override
  String? avatarUrlFor(String userId, {String? roomId}) {
    if (personFor(userId)?.avatarUrl case final picture?) return picture;
    final room = roomId == null ? null : _client.getRoomById(roomId);
    if (room != null) {
      final fromMember = _thumbnail(
        room.unsafeGetUserFromMemoryOrFallback(userId).avatarUrl?.toString(),
      );
      if (fromMember != null) return fromMember;
    }
    final cached = _profiles[userId];
    if (cached != null) return _thumbnail(cached.avatarUrl?.toString());
    _ensureProfile(userId, room: room);
    return null;
  }

  String? _avatarFor(sdk.Room room) {
    // The room's own picture only, not `Room.avatar`: its fallback is the
    // direct-chat partner's, which is what the lines below already find, and
    // the way it finds that partner copies the whole of `m.direct` — for
    // every room, on every rebuild.
    final roomAvatar = _thumbnail(
      room.getState(sdk.EventTypes.RoomAvatar)?.content.tryGet<String>('url'),
    );
    if (roomAvatar != null) return roomAvatar;

    final peerId = _peerOf(room);
    if (peerId == null) return null;

    final fromMember = _thumbnail(
      room.unsafeGetUserFromMemoryOrFallback(peerId).avatarUrl?.toString(),
    );
    if (fromMember != null) return fromMember;

    final cached = _profiles[peerId];
    if (cached != null) return _thumbnail(cached.avatarUrl?.toString());

    // A picture the last run already resolved is drawn as it is, and nothing
    // is asked: the member event arrives with the next sync that touches it
    // and replaces this the ordinary way.
    final remembered = _remembered(room, peerId).avatarUrl;
    if (remembered != null) return remembered;

    _ensureProfile(peerId, room: room);
    return null;
  }

  /// Whether [room]'s push rules silence it — `Room.pushRuleState` other
  /// than `notify`, answered from one reading of the account's rules.
  ///
  /// `Room.pushRuleState` parses every push rule the account has each time it
  /// is asked, and an account that has muted a few hundred rooms has a rule
  /// for each: asked once per room per rebuild, that was most of the cost of
  /// every sync once the inbox was live.
  bool _isMuted(sdk.Room room) =>
      (_mutedRoomIds ??= _readMutedRoomIds()).contains(room.id);

  /// Read at most once per rebuild; [_rebuild] drops it.
  Set<String>? _mutedRoomIds;

  Set<String> _readMutedRoomIds() {
    final rules = _client.globalPushRules;
    if (rules == null) return const {};
    // The rule `Room.pushRuleState` reads for a room is the first one carrying
    // its id, in the override list and then in the room list; it silences the
    // room when nothing is left of its actions once "dont_notify" and
    // "coalesce" are set aside.
    final muted = <String>{};
    for (final list in [rules.override, rules.room]) {
      final seen = <String>{};
      for (final rule in list ?? const <sdk.PushRule>[]) {
        if (!seen.add(rule.ruleId)) continue;
        if (pushActionsSilence(rule.actions)) {
          muted.add(rule.ruleId);
        }
      }
    }
    return muted;
  }

  /// The inbox preview, re-mapped only when what it shows moves — mapping
  /// every room's tail on every rebuild was pure repeat work.
  final Map<String, (String, WeftMessage?)> _previewCache = {};

  WeftMessage? _previewFor(
    sdk.Room room,
    sdk.Event message,
    ChatNetwork network, {
    sdk.Event? edit,
  }) {
    // Whose it is belongs in the key: merging the user's own bridge handle
    // into their contact turns a message from it into their answer.
    final own = isOwnSender(message.senderId);
    final named = _namesIn(message);
    final key =
        '${message.eventId}|${edit?.eventId}|${message.redacted}|$own|$named';
    final cached = _previewCache[room.id];
    if (cached != null && cached.$1 == key) return cached.$2;
    final mapped = mapPreview(
      message,
      network: network,
      ownUserId: _client.userID,
      edit: edit,
      isOwnSender: (_) => own,
      people: personFor,
    );
    final safe = mapped == null ? null : spoilerSafePreview(mapped);
    _previewCache[room.id] = (key, safe);
    return safe;
  }

  /// What the preview of [message] owes to [personFor], for its cache key.
  String _namesIn(sdk.Event message) {
    final text = message.content['formatted_body'] ?? message.content['body'];
    final mentions = text is String && text.contains('matrix');
    return '${personFor(message.senderId)?.name}'
        '${mentions ? '|$_peopleRevision' : ''}';
  }

  /// The reaction preview, cached the same way and for the same reason.
  final Map<String, (String, WeftMessage?)> _reactionPreviewCache = {};

  WeftMessage? _reactionPreviewFor(
    sdk.Room room,
    ActivityMark mark,
    ChatNetwork network,
  ) {
    final reaction = mark.event;
    if (reaction == null) {
      _loadActivity(room, mark);
      return null;
    }
    if (mark.target == null) _loadReactionTarget(room, mark);
    final target = mark.target;
    final key =
        '${reaction.eventId}|${target?.eventId}|${target?.redacted}|'
        '${_namesIn(reaction)}|${target == null ? '' : _namesIn(target)}';
    final cached = _reactionPreviewCache[room.id];
    if (cached != null && cached.$1 == key) return cached.$2;
    final mapped = mapReactionPreview(
      reaction,
      target: target,
      network: network,
      ownUserId: _client.userID,
      people: personFor,
    );
    _reactionPreviewCache[room.id] = (key, mapped);
    return mapped;
  }

  // ---------------------------------------------------------------- activity

  /// How far back the cached timeline is read for a room's first activity.
  /// Enough to step over a backfill's worth of state; the database holds only
  /// what sync and scrolling have brought in anyway.
  static const int _activityScanDepth = 60;

  /// The newest message in [room], as an event, or null when none is known.
  ///
  /// The SDK's `lastEvent` is taken when it is a message — it is the freshest
  /// witness there is and usually the same event as the log's. Anything else it
  /// may be (a placeholder after a limited sync, an edit, a call-membership
  /// update) leaves the log's own answer standing.
  sdk.Event? _lastMessageOf(sdk.Room room) {
    final last = room.lastEvent;
    if (last != null && roomActivityOf(last) == RoomActivityKind.message) {
      _activity.record(room.id, last);
    }
    final mark = _activity[room.id]?.message;
    if (mark == null) return null;
    if (mark.event == null) {
      if (last?.eventId == mark.eventId) {
        mark.event = last;
      } else {
        _loadActivity(room, mark);
      }
    }
    return mark.event;
  }

  /// When [room] last had activity, preview or not: the log's newest mark —
  /// which outlives an event that cannot be read back or decrypted yet — or,
  /// for a room the log knows nothing of, the time the SDK has for it.
  DateTime? _activityAtOf(sdk.Room room) {
    final activity = _activity[room.id];
    final message = activity?.message?.at;
    final reaction = activity?.reaction?.at;
    if (message == null && reaction == null) {
      // A room just made, an invite, or one whose cache holds nothing but
      // state yet. Not the placeholder a limited sync leaves, though: that is
      // stamped with whatever came first in the sync, a profile change as
      // often as not, and is replaced by the real thing within seconds.
      final last = room.lastEvent;
      return last == null || last.type == sdk.EventTypes.refreshingLastEvent
          ? null
          : last.originServerTs;
    }
    if (message == null) return reaction;
    if (reaction == null) return message;
    return reaction.isAfter(message) ? reaction : message;
  }

  void _onActivityEvent(sdk.Event event, {bool live = false}) {
    _noteThreadEvent(event);
    final room = event.room;
    if (event.type == sdk.EventTypes.Redaction) {
      final redacts = event.redacts ?? event.content.tryGet<String>('redacts');
      final activity = _activity[room.id];
      if (redacts == null || activity == null) return;
      if (activity.turns.any((t) => t.own && t.id == redacts)) {
        _activity.forgetTurns(room.id);
      }
      if (activity.reaction?.eventId == redacts) {
        // A withdrawn reaction is not something that happened. What the row
        // shows is whatever was newest before it, read again from the cache
        // the redaction has already been written to.
        _activity.dropReaction(room.id);
        unawaited(_scanActivity(room));
      } else if (activity.message?.eventId == redacts) {
        // Deleted where it stood, at its own time.
        activity.message!.event?.setRedactionEvent(event);
      } else if (activity.reaction?.target?.eventId == redacts) {
        activity.reaction!.target!.setRedactionEvent(event);
      }
      return;
    }
    _activity.noteTurn(
      room.id,
      event,
      own: isOwnSender(event.senderId),
      live: live,
    );
    if (_activity.record(room.id, event)) _loadReactionTargetOf(room);
  }

  /// Starts reading the message [room]'s newest reaction was put on, so the
  /// rebuild the sync schedules has its words.
  void _loadReactionTargetOf(sdk.Room room) {
    final mark = _activity[room.id]?.reaction;
    if (mark != null && mark.target == null) _loadReactionTarget(room, mark);
  }

  /// Reads the cached timelines of rooms this device has never read activity
  /// for — every room, on the first start with this log, and a room whose
  /// reaction was withdrawn.
  Future<void> _seedActivity() async {
    final rooms = [..._client.rooms];
    if (rooms.isEmpty) return;
    _activity.retainOnly({for (final room in rooms) room.id});
    var any = false;
    for (final room in rooms) {
      if (room.isSpace || (_activity[room.id]?.scanned ?? false)) continue;
      any |= await _scanActivity(room, rebuild: false);
    }
    if (any) _scheduleRebuild();
  }

  /// Reads [room]'s cached timeline into the log. True when it changed what
  /// the room shows.
  Future<bool> _scanActivity(sdk.Room room, {bool rebuild = true}) async {
    final List<sdk.Event> events;
    try {
      events = await _client.database.getEventList(
        room,
        limit: _activityScanDepth,
      );
    } on Object catch (error) {
      debugPrint('weft: reading activity for ${room.id} failed: $error');
      return false;
    }
    var changed = false;
    for (final event in events) {
      _activity.noteTurn(room.id, event, own: isOwnSender(event.senderId));
      changed |= _activity.record(room.id, event);
    }
    _activity.markScanned(room.id);
    _loadReactionTargetOf(room);
    if (changed && rebuild) _scheduleRebuild();
    return changed;
  }

  /// Event ids already asked of the database, so a row drawn every rebuild
  /// asks once.
  final Set<String> _activityLookups = {};

  /// Reads [mark]'s event back from the database, after a restart.
  void _loadActivity(sdk.Room room, ActivityMark mark) {
    final id = mark.eventId;
    if (!_activityLookups.add(id)) return;
    unawaited(() async {
      try {
        final event = await _client.database.getEventById(id, room);
        if (event == null || mark.eventId != id) return;
        mark.event = event;
        if (roomActivityOf(event) == RoomActivityKind.reaction) {
          _loadReactionTarget(room, mark);
        }
        _scheduleRebuild();
      } on Object catch (error) {
        debugPrint('weft: reading $id failed: $error');
      }
    }());
  }

  /// Reads the message [mark]'s reaction was put on, for the preview's words.
  void _loadReactionTarget(sdk.Room room, ActivityMark mark) {
    final targetId = switch (mark.event) {
      final event? => mapReaction(event)?.targetEventId,
      null => null,
    };
    // Its own entry: the same message is often also the room's last one, and
    // read for that under its bare id.
    if (targetId == null || !_activityLookups.add('target $targetId')) return;
    unawaited(() async {
      try {
        final target = await _client.database.getEventById(targetId, room);
        if (target == null) return;
        mark.target = target;
        _scheduleRebuild();
      } on Object catch (error) {
        debugPrint('weft: reading $targetId failed: $error');
      }
    }());
  }

  /// How many messages are waiting in [room].
  ///
  /// Lifted out so a room's own leg and the chat built from it cannot disagree
  /// — the rail reads the first and the inbox row the second.
  int _unreadCountFor(sdk.Room room, sdk.Event? lastEvent) => roomUnreadCount(
    markedUnread: room.markedUnread,
    markedCount: _unreadFrom[room.id],
    notificationCount: room.notificationCount,
    readLocally: _isReadLocally(room, lastEvent),
  );

  /// Whether the user has read [room] up to (at least) [lastEvent].
  ///
  /// Four witnesses, any of which settles it: the newest event being one the
  /// user sent, the receipt this session just wrote, the stored own receipt
  /// naming the event itself, or a stored own receipt *younger* than the event
  /// — receipts sometimes point at trailing reactions and edits rather than
  /// the message the preview shows.
  ///
  /// Sending is the first witness because it needs no receipt at all. Writing
  /// a message moves `lastEvent` past every receipt the room holds, so a chat
  /// the user had just caught up on went unread again the moment they replied
  /// — and then reported whatever `notificationCount` still held as the count
  /// of messages they had not seen, which was their own.
  bool _isReadLocally(sdk.Room room, sdk.Event? lastEvent) {
    // Its own timeline is read, and every thread in it is.
    return _isMainReadLocally(room, lastEvent) &&
        (lastEvent == null || _unreadThreadsIn(room).isEmpty);
  }

  /// [_isReadLocally] for [room]'s own timeline, whatever waits in its
  /// threads.
  bool _isMainReadLocally(sdk.Room room, sdk.Event? lastEvent) {
    if (lastEvent == null) return true;
    final own = room.receiptState.global.latestOwnReceipt;
    if (_keepsThreads(room)) {
      // A room with threads is read when its own timeline is and every thread
      // in it is. The newest event alone cannot say: a reply that lands in a
      // topic the user then reads — here, or on another device, by a threaded
      // receipt — never moves the room's own receipt, and the room stayed
      // unread for good.
      MainTimelineMark? main;
      if (threadRootEventId(lastEvent.content) == null) {
        main = (
          eventId: lastEvent.eventId,
          senderId: lastEvent.senderId,
          at: lastEvent.originServerTs,
        );
      } else {
        // Known to the log before it is asked about: the newest event may have
        // come in a sync the log has not been told of yet.
        if (_threads.eventAt(room.id, lastEvent.eventId) == null) {
          _noteThreadEvent(lastEvent);
        }
        main = _threads.newestMain(room.id);
      }
      return main == null ||
          isReadLocally(
            lastEventId: main.eventId,
            lastEventSenderId: main.senderId,
            lastEventTs: main.at.millisecondsSinceEpoch,
            ownUserId: _client.userID,
            readUpToEventId: _readUpTo[room.id],
            receiptEventId: own?.eventId,
            receiptTs: own?.ts,
          );
    }
    return isReadLocally(
      lastEventId: lastEvent.eventId,
      lastEventSenderId: lastEvent.senderId,
      lastEventTs: lastEvent.originServerTs.millisecondsSinceEpoch,
      ownUserId: _client.userID,
      readUpToEventId: _readUpTo[room.id],
      receiptEventId: own?.eventId,
      receiptTs: own?.ts,
    );
  }

  Chat _chatFromRoom(sdk.Room room) {
    final network = _networkOf(room);
    final lastEvent = room.lastEvent;
    final message = _lastMessageOf(room);
    final reaction = _activity[room.id]?.reaction;
    final preview = message == null
        ? null
        : _previewFor(
            room,
            message,
            network,
            edit:
                lastEvent != null &&
                    editTargetEventId(lastEvent.content) == message.eventId
                ? lastEvent
                : null,
          );
    final unread = _unreadCountFor(room, lastEvent);
    final isNote = _notes.isNote(room);
    final isGroup = !isNote && _peerOf(room) == null;
    final pin = _pinOf(room);

    return Chat(
      id: room.id,
      title: _titleFor(room),
      contactId: switch (_peerOf(room)) {
        null => null,
        final peer => _graph.contactIdOf(peer),
      },
      sources: [
        ChatSource(
          roomId: room.id,
          network: network,
          bridge: _unknownBridgeOf(room),
          // The same number the chat carries, on the leg it came from. A
          // one-legged chat is the trivial case; a merged one is folded from
          // these, and the rail needs to know which leg is waiting.
          unread: _unreadCountFor(room, lastEvent),
          // Per leg, and it is not the same fact as [Chat.muted]: a merged
          // chat is muted only when *every* leg is, so a contact muted on
          // WhatsApp and live on Signal reads as unmuted at chat level. This
          // is what `evaluateNotification`'s `sourceMuted` rule tests, and
          // without it that rule can never fire against a real chat.
          muted: _isMuted(room),
        ),
      ],
      avatarUrl: isNote ? kNoteToSelfPicture : _avatarFor(room),
      lastMessage: _uploadPreviewFor(room, network) ?? preview,
      lastReaction: reaction == null
          ? null
          : _reactionPreviewFor(room, reaction, network),
      activityAt: _activityAtOf(room),
      // The marked-unread flag keeps at least a badge of one; otherwise a
      // conversation the user has read is read — this session's optimistic
      // receipt, or the *persisted* one the SDK synced back, both beat the
      // server's cached count, which goes stale the moment the app is killed
      // before the next sync and resurrected every chat as unread.
      unreadCount: unread,
      // A resolved peer means "conversation with a person", whatever the
      // member count says: a bridged DM carries the bot as a third member and
      // is usually missing from m.direct, and calling it a group is what put
      // group styling on half the inbox.
      isGroup: isGroup,
      isNoteToSelf: isNote,
      pinned: pin.$1,
      pinOrder: pin.$1 ? pin.$2 : null,
      archived: _isArchived(room),
      muted: _isMuted(room),
      request: _requestStateOf(room),
      participantCount: _peerCountOf(room),
      reactedUpTo: _ownReactions.reactedUpTo(room.id),
      openSince: _activity.openSince(room.id),
      unreadMention: unread > 0 && _mentionsUser(room, preview),
      canMentionEveryone:
          isGroup &&
          room.membership == sdk.Membership.join &&
          canNotifyRoom(
            powerLevels: room.getState(sdk.EventTypes.RoomPowerLevels)?.content,
            ownLevel: room.ownPowerLevel.level,
          ),
      preferredSendNetwork: _sendNetworks[room.id],
    );
  }

  /// Whether an unread [room] holds a mention of the user.
  ///
  /// The server's highlight count first: it already weighs `m.mentions`,
  /// the user's name and an `@room` from someone allowed to send one. Then
  /// the newest message read as text, the way notifications read it,
  /// because a bridged `@room` or name arrives from a ghost the push rules
  /// never let highlight.
  bool _mentionsUser(sdk.Room room, WeftMessage? preview) {
    if (room.highlightCount > 0) return true;
    if (preview == null || preview.isOwn) return false;
    return _namesUser(room, preview);
  }

  /// Whether [message] in [room] names the user, by id, by the name they have
  /// there, or with `@room`.
  bool _namesUser(sdk.Room room, WeftMessage message) {
    final ownId = _client.userID;
    final ownName = ownId == null
        ? null
        : room
              .getState(sdk.EventTypes.RoomMember, ownId)
              ?.content
              .tryGet<String>('displayname');
    return mentionsUser(
      message,
      ownUserIds: {?ownId},
      ownDisplayNames: {?ownName},
    );
  }

  /// How many people are in [room] besides the user, or null when the server
  /// has not said.
  ///
  /// The bridge bot is subtracted where there is one: it is a member of every
  /// bridged room, it will never send a read receipt, and counting it would make
  /// the blue ticks structurally unreachable on every bridged conversation.
  ///
  /// Null rather than a guess for a summary that has not arrived — which is
  /// ordinary during first sync — because the group read rule reads this as
  /// "everyone", and a wrong number there is a blue tick on a message half the
  /// room has not opened. Zero is returned as null for the same reason: a room
  /// the user is apparently alone in is a room whose membership is not known
  /// yet, not one where everybody has read everything.
  int? _peerCountOf(sdk.Room room) {
    final joined = room.summary.mJoinedMemberCount;
    if (joined == null) return null;
    final peers =
        joined -
        1 -
        (_bridgeBotOf(room) == null ? 0 : 1) -
        _doublesIn(room).length;
    return peers > 0 ? peers : null;
  }

  /// Whether this room is a chat request, and what the user has said about it.
  ///
  /// A *declined* request is not remembered: declining leaves the room, so
  /// the membership the next sync reports is already the answer. An accepted
  /// *invitation* is the same — it is a joined room. The one answer the room
  /// cannot carry is accepting a conversation that was never an invitation,
  /// which is what [_acceptedRequests] and the room's account data are for.
  ///
  /// A room the user is still deciding about is held in [_answeredRequests] for
  /// the seconds between the tap and the membership change arriving. Without it
  /// the row springs back into the requests section on the next sync tick,
  /// which reads as the button not having worked.
  ChatRequestState? _requestStateOf(sdk.Room room) {
    final answered = _answeredRequests[room.id];
    if (answered != null) return answered;
    if (room.membership == sdk.Membership.leave) return null;
    // Nobody is asking for anything in it.
    if (_notes.isNote(room)) return null;
    // Accepted on an earlier run, or on another device. An invitation that
    // was accepted is a joined room and needs no record; a bridged stranger's
    // conversation was joined all along, so nothing about the room changes
    // when the user says yes to it — and until they reply or read it, every
    // witness [_hasOwnMessage] has says they never have. Without this the
    // request came back after every restart.
    if (room.membership != sdk.Membership.invite && _isAccepted(room)) {
      return null;
    }

    final peer = _peerOf(room);
    return isChatRequest(
          invited: room.membership == sdk.Membership.invite,
          everSentByUser: _hasOwnMessage(room),
          // A merged contact is a contact: the user has recorded that this
          // handle is someone they know, which is a stronger statement than
          // having replied to them.
          knownContact: peer != null && _isKnownContact(room, peer),
          isGroup: peer == null,
        )
        ? ChatRequestState.pending
        : null;
  }

  /// Whether the newest event in [room] is the user's own, and not a reply
  /// Sennit wrote for them.
  bool _wroteLast(sdk.Room room) {
    final last = room.lastEvent;
    return last != null &&
        last.senderId == _client.userID &&
        last.content[kAutoReplyKey] != true;
  }

  /// Whether the local user has ever spoken in [room], as far as this client
  /// can see.
  ///
  /// Deliberately cheap and deliberately one-sided. The honest question is
  /// "have they ever replied here", and answering it properly would mean
  /// paginating every room in the account on every rebuild. What is available
  /// for nothing is the room's own read/send state: `lastEvent` being the
  /// user's, and the fact that Sennit records where the user has read up to.
  ///
  /// It errs towards **not** a request. A conversation wrongly held out of the
  /// inbox is a message the user never sees; a conversation wrongly left in it
  /// is the behaviour they have today.
  bool _hasOwnMessage(sdk.Room room) {
    if (_client.userID == null || _wroteLast(room)) return true;
    // A read marker the user's own client wrote is a room they have opened and
    // read, which is not a request whatever else is true.
    if (_readUpTo.containsKey(room.id)) return true;
    return room.receiptState.global.latestOwnReceipt != null;
  }

  /// Whether [room] is with [userId], and they are somebody the user has
  /// recorded knowing.
  ///
  /// A handle existing is not enough — the graph builds one from every direct
  /// chat, so every stranger has one the moment their room appears. What counts
  /// is a *merge*: the user looking at two handles and saying they are the same
  /// person is a deliberate act, and the only durable record in Sennit that they
  /// know who this is.
  ///
  /// A phone number in the address book counts too, via the contact-name
  /// overrides the user opted into — the same source the inbox already titles
  /// rows from.
  bool _isKnownContact(sdk.Room room, String userId) {
    final handle = _graph.handleFor(userId);
    if (handle == null) return false;

    final contactId = _graph.contactIdOf(handle.id);
    if (contactId != null &&
        _mergedContactIds.contains(contactId) &&
        (_isFiled(room, userId) ||
            _holds(room, userId) &&
                (handle.roomId == room.id ||
                    networkFromUserId(userId) == ChatNetwork.matrix))) {
      return true;
    }
    return _contactIn(room, userId) != null;
  }

  /// The contacts with more than one conversation, as of the current rebuild:
  /// asked once per conversation, so worked out once for all of them.
  ///
  /// An account known only from a group does not count. Finding out whose it is
  /// says nothing about whether the user wants to hear from them.
  Set<String> _mergedContactIds = const {};

  /// Requests answered this session, held until the membership change lands.
  final Map<String, ChatRequestState> _answeredRequests = {};

  /// The rooms that were requests at the last rebuild.
  Set<String> _wasPending = const {};

  /// Rooms whose request was accepted, on this run or any before it; see
  /// [WeftSettings.acceptedRequests].
  final Set<String> _acceptedRequests = {};

  /// What those accepted on this run were called then, by room.
  final Map<String, String> _acceptedAs = {};

  /// Accepted rooms whose account data does not say so yet: accepted without
  /// a connection, or by a build that did not write it.
  final Set<String> _unpublishedAccepts = {};
  bool _publishingAccepts = false;
  bool _acceptsChecked = false;

  Set<String> _storedAccepted() => readAcceptedRequests(
    _settings?.getString(WeftSettings.acceptedRequests) ?? '',
  );

  void _rememberAccepted(Iterable<String> roomIds) {
    for (final id in roomIds) {
      final room = _client.getRoomById(id);
      final peer = room == null ? null : _peerOf(room);
      if (peer == null || _isAccepted(room!)) continue;
      if (_peerDisplayName(room, peer) case final name?) {
        _acceptedAs[id] = name;
      }
    }
    final added = {...roomIds}..removeAll(_acceptedRequests);
    _unpublishedAccepts.addAll(roomIds);
    if (added.isEmpty) return;
    _acceptedRequests.addAll(added);
    _storeAccepted();
  }

  /// Whether [roomId] is a room this account is no longer in, so that what
  /// was said about it need not be kept.
  bool _isGone(String roomId) =>
      _acceptsChecked && roomId.startsWith('!') && _hasLeft(roomId);

  /// The client goes on answering for a room that was left, out of its
  /// archive.
  bool _hasLeft(String roomId) =>
      (_client.getRoomById(roomId)?.membership ?? sdk.Membership.leave) ==
      sdk.Membership.leave;

  void _storeAccepted() => _settings?.setString(
    WeftSettings.acceptedRequests,
    encodeAcceptedRequests({
      for (final id in _acceptedRequests)
        if (!_isGone(id)) id,
    }),
  );

  /// Takes in requests accepted on another device. Accepting is never
  /// undone, so the two lists are joined; when another device's list
  /// replaced one holding requests accepted here, the joined one is written
  /// back and travels again. A list that only has more is left as it is, rooms
  /// long left among them, so no two devices keep correcting each other.
  void _reloadAccepted() {
    final stored = _storedAccepted();
    final missing = _acceptedRequests.difference(stored);
    _acceptedRequests.addAll(stored);
    if (!missing.every(_isGone)) _storeAccepted();
  }

  /// Writes each acceptance into its room's account data, where the user's
  /// other devices see it at once and without device sync. What could not be
  /// written, for want of a connection, is tried again after the next sync.
  Future<void> _publishAccepted({bool synced = false}) async {
    final userId = _client.userID;
    if (userId == null || _publishingAccepts) return;
    if (synced && !_acceptsChecked) {
      _acceptsChecked = true;
      _unpublishedAccepts.addAll(_acceptedRequests);
    }
    _publishingAccepts = true;
    try {
      for (final id in [..._unpublishedAccepts]) {
        final room = _client.getRoomById(id);
        // What is written about an invitation is taken by the homeserver and
        // told to no other device, so it waits for the sync with the join.
        if (room?.membership != sdk.Membership.join) continue;
        if (!_saysAccepted(room!)) {
          try {
            await _client.setAccountDataPerRoom(
              userId,
              id,
              kRequestAcceptedType,
              {'accepted': true, 'name': ?_acceptedAs[id]},
            );
          } on sdk.MatrixException catch (error) {
            // A homeserver that refuses it will refuse it again. This device
            // has its own record.
            debugPrint('weft: could not record $id accepted: $error');
          }
        }
        _unpublishedAccepts.remove(id);
      }
    } on Object catch (error) {
      debugPrint('weft: accepted requests wait for a connection: $error');
    } finally {
      _publishingAccepts = false;
    }
  }

  /// Whether the user has said yes to [room], here or on another device.
  bool _isAccepted(sdk.Room room) =>
      _acceptedRequests.contains(room.id) || _saysAccepted(room);

  /// What the other side of [room] was called when its request was accepted,
  /// or null when that was not noted down.
  String? _acceptedNameOf(sdk.Room room) {
    if (_acceptedAs[room.id] case final name?) return name;
    final said = room.roomAccountData[kRequestAcceptedType]?.content['name'];
    return said is String ? said : null;
  }

  static bool _saysAccepted(sdk.Room room) =>
      room.roomAccountData[kRequestAcceptedType]?.content['accepted'] == true;

  /// Whether a person merged from [legs] is archived: only when every leg is,
  /// so one that comes back brings the row with it. SMS threads have no
  /// archive and do not count.
  bool _legsArchived(List<Chat> legs) {
    final able = legs.where(
      (leg) => leg.sources.single.network != ChatNetwork.sms,
    );
    return able.isNotEmpty && able.every((leg) => leg.archived);
  }

  bool _isStatusRoom(String roomId) {
    final room = _client.getRoomById(roomId);
    return room != null && isStatusBroadcastRoom(room);
  }

  /// Whether the room of [handle] belongs into the chat of its contact: not
  /// one they are not in, nor an open invitation, unless the user merged it.
  bool _isLeg(NetworkHandle handle) {
    final id = handle.roomId;
    if (id == null) return false;
    if (_filed.contains(handle.id)) return true;
    final room = _client.getRoomById(id);
    if (room == null) return true;
    return room.membership == sdk.Membership.invite
        ? _mergedByHand.contains(handle.id)
        : _holds(room, handle.matrixUserId);
  }

  /// Folds each merged contact's DM rooms into a single [Chat].
  List<Chat> _applyMerges(
    Map<String, Chat> byRoom,
    List<UnifiedContact> merged,
  ) {
    final out = <Chat>[];
    final consumed = <String>{};

    for (final contact in merged) {
      // Not the status broadcast, even when a stored handle still names it:
      // one written while the room passed for a DM outlives the mistake.
      final legs = contact.handles
          .where(_isLeg)
          .map((handle) => handle.roomId!)
          .toSet()
          .where((id) => !_isStatusRoom(id))
          .map((id) => byRoom[id])
          .whereType<Chat>()
          .toList();
      if (legs.length < 2) continue;

      consumed.addAll(legs.map((c) => c.id));

      // The newest inbound message across every leg drives both the preview and
      // the default send network.
      legs.sort((a, b) {
        final at = a.lastMessage?.timestamp;
        final bt = b.lastMessage?.timestamp;
        if (at == null) return bt == null ? 0 : 1;
        if (bt == null) return -1;
        return bt.compareTo(at);
      });
      // The merged row moves for a reaction on any leg, like it does for a
      // message: the newest of them, wherever it was put.
      WeftMessage? reaction;
      DateTime? activityAt;
      for (final leg in legs) {
        final r = leg.lastReaction;
        if (r != null &&
            (reaction == null || r.timestamp.isAfter(reaction.timestamp))) {
          reaction = r;
        }
        final at = leg.lastActivityAt;
        if (at != null && (activityAt == null || at.isAfter(activityAt))) {
          activityAt = at;
        }
      }

      final mergedId = _mergedChatId(contact);
      out.add(
        Chat(
          id: mergedId,
          title: _nameOf(contact),
          contactId: contact.id,
          sources: [for (final leg in legs) leg.sources.single],
          avatarUrl: contact.avatarUrl ?? legs.first.avatarUrl,
          lastMessage: legs.first.lastMessage,
          lastReaction: reaction,
          activityAt: activityAt,
          unreadCount: legs.fold(0, (sum, leg) => sum + leg.unreadCount),
          unreadMention: legs.any((leg) => leg.unreadMention),
          pinned: legs.any((leg) => leg.pinned),
          // The first leg's place: a merged chat stands where its highest
          // pin does.
          pinOrder: legs
              .where((leg) => leg.pinned)
              .map((leg) => leg.pinOrder)
              .nonNulls
              .fold<double?>(
                null,
                (low, order) => low == null || order < low ? order : low,
              ),
          muted: legs.every((leg) => leg.muted),
          archived: _legsArchived(legs),
          // A reaction on any leg answers the person.
          reactedUpTo: legs
              .map((leg) => leg.reactedUpTo)
              .nonNulls
              .fold<DateTime?>(
                null,
                (newest, at) =>
                    newest == null || at.isAfter(newest) ? at : newest,
              ),
          openSince: Chat.openSinceAcross(legs),
          preferredSendNetwork: _sendNetworks[mergedId],
        ),
      );
    }

    for (final entry in byRoom.entries) {
      if (!consumed.contains(entry.key)) out.add(entry.value);
    }
    return out;
  }
}

/// Room account data marking a message request as accepted, so the account's
/// other devices stop offering it too.
const String kRequestAcceptedType = 'com.bostrot.weft.request_accepted';

/// Everything [IdentityStore.upsertHandle] would put in the row, as one string.
///
/// The point of it is the skip: two handles with the same fingerprint write the
/// same row, so the second write can be dropped. That only holds while this
/// covers **every** persisted column — a field left out is a field that can
/// change without anybody writing it, and the row then disagrees with the app
/// until something unrelated about the handle moves. `roomId` is the one that
/// makes this concrete: it was outside the older, four-field fingerprint and
/// got away with it only because the map was empty at launch and every row was
/// rewritten anyway. Seeding the map takes that cover away.
///
/// `unifiedContactId` is read off the handle rather than the graph, so callers
/// pass the handle **as it will be stored** — see `_asPersisted`.
///
/// Encoded rather than joined with a separator, because the values are display
/// names and URLs the app does not choose: any character picked as a separator
/// is one somebody can put in their name, and a name holding it reads as the
/// two fields either side of it. JSON also keeps an absent field apart from the
/// four-letter name of it — `null` and `"null"` are different rows.
String handleFingerprint(NetworkHandle handle) => jsonEncode([
  handle.network.id,
  handle.remoteId,
  handle.matrixUserId,
  handle.roomId,
  handle.displayName,
  handle.avatarUrl,
  handle.phoneE164,
  handle.email,
  handle.avatarDHash,
  handle.unifiedContactId,
]);

/// The account data a room's unread flag is in, MSC2867's.
const String kMarkedUnreadType = 'm.marked_unread';

/// Names, in a room's unread flag, the message the user marked it unread from.
const String kMarkedUnreadFromKey = 'com.bostrot.weft.unread_from';

/// The message [room] is marked unread from, or null for one that is not
/// marked, or marked as a whole.
///
/// The fully-read marker cannot say: marking the whole room leaves it alone,
/// and a client that sends receipts only leaves it far behind.
String? markedUnreadFrom(sdk.Room room) => room.markedUnread
    ? room.roomAccountData[kMarkedUnreadType]?.content.tryGet<String>(
        kMarkedUnreadFromKey,
      )
    : null;

/// A room's badge, from the three facts that decide it.
///
/// Lifted out for the same reason [isReadLocally] was — it is reachable only
/// through a live sync otherwise — and for one more: the order of these two
/// clauses is the whole of the auto-reply unread guarantee.
///
/// [markedUnread] is checked **first**, and that is what survives a send.
/// Writing a message moves the room's newest event past every receipt it holds,
/// so [readLocally] becomes true the moment anything is sent from this account
/// — right for a message the user typed, wrong for one their model sent on
/// their behalf. The MSC2867 flag sits above that clause, which is why
/// re-asserting it after an auto-reply keeps the conversation waiting. It is
/// also room *account data*, so it syncs: the badge stays on the laptop too.
///
/// The `> 0 ? … : 1` is not padding. A room flagged unread whose server-side
/// notification count is zero — every conversation the user marked unread by
/// hand — still has to show something, and one is the honest number when the
/// only thing known is "not finished with this".
int roomUnreadCount({
  required bool markedUnread,
  int? markedCount,
  required int notificationCount,
  required bool readLocally,
}) {
  if (markedUnread) {
    // Marked unread from a message: that many, whatever the server counted.
    if (markedCount != null && markedCount > 0) return markedCount;
    return notificationCount > 0 ? notificationCount : 1;
  }
  return readLocally ? 0 : notificationCount;
}

/// Whether the user may ping the whole room with `@room`.
///
/// Matrix's rule, which the homeserver applies before an `@room` notifies
/// anyone: the sender's power level against `notifications.room` in the
/// room's power levels, 50 when the room does not say. [powerLevels] is that
/// event's content, or null for a room without one.
bool canNotifyRoom({
  required Map<String, Object?>? powerLevels,
  required int ownLevel,
}) {
  final notifications = powerLevels?['notifications'];
  final needed = switch (notifications) {
    {'room': final int level} => level,
    _ => 50,
  };
  return ownLevel >= needed;
}

/// Whether a room's newest event has already been read, from facts alone.
///
/// Lifted out of the repository so it can be tested without a homeserver: the
/// rule is four small clauses and every one of them was reachable only through
/// a live sync before, which is how the send-makes-it-unread case survived.
///
/// [readUpToEventId] is the receipt this session wrote and has not seen come
/// back down sync yet; [receiptEventId] and [receiptTs] are the newest own
/// receipt the room does hold. A null receipt means "no idea", which is not
/// the same as "never read" — but the caller has nothing better to go on, so
/// it counts as unread.
bool isReadLocally({
  required String lastEventId,
  required String lastEventSenderId,
  required int lastEventTs,
  required String? ownUserId,
  required String? readUpToEventId,
  required String? receiptEventId,
  required int? receiptTs,
}) {
  if (ownUserId != null && lastEventSenderId == ownUserId) return true;
  if (readUpToEventId == lastEventId) return true;
  if (receiptEventId == null || receiptTs == null) return false;
  if (receiptEventId == lastEventId) return true;
  return receiptTs >= lastEventTs;
}

/// What [MatrixChatRepository.prepareAttachments] started for one file.
class _PreparedUpload {
  _PreparedUpload({
    required this.roomId,
    required this.uploadId,
    required this.planned,
    required this.uploaded,
  });

  final String roomId;
  final String uploadId;
  final Future<_PreparedPlan?> planned;
  final Future<_PreparedResult?> uploaded;
}

class _PreparedPlan {
  const _PreparedPlan({
    required this.source,
    required this.plan,
    required this.route,
  });

  /// The file as it goes out: scaled down, when it was a large photo.
  final AttachmentSource source;
  final UploadPlan plan;
  final _MediaRoute route;
}

/// What an attachment meets on its way: the quality it was to go at, and what
/// the messenger and the server take.
class _MediaRoute {
  const _MediaRoute({
    required this.network,
    required this.quality,
    required this.limit,
    required this.maxUploadBytes,
  });

  final ChatNetwork network;
  final MediaQuality quality;
  final MediaLimit limit;

  /// The server's own limit, 0 when it did not say.
  final int maxUploadBytes;

  /// The lower of the two limits, or null when neither is known.
  int? get limitBytes => lowerLimit(limit.maxBytes, maxUploadBytes);

  /// The messenger, when [limitBytes] is its limit and not the server's.
  ChatNetwork? get limitingNetwork =>
      limitBytes != null && limitBytes == limit.maxBytes ? network : null;
}

class _PreparedResult {
  _PreparedResult({
    required this.uri,
    required this.file,
    required this.thumbnail,
    required this.measured,
  });

  final String uri;
  final EncryptedFileInfo? file;
  final MatrixThumbnailUpload? thumbnail;
  final ({MediaDimensions? dimensions, int? durationMs})? measured;

  /// Whether a task has already sent the event for this upload.
  bool taken = false;
}

/// The upload queue's transport, which answers at once for a task whose file
/// went up early (see [MatrixChatRepository.prepareAttachments]) and
/// otherwise uploads.
/// What [MatrixChatRepository._readyUpload] hands an upload task.
class _ReadyUpload {
  const _ReadyUpload({required this.plan, required this.early});

  final UploadPlan plan;

  /// The preview sheet's upload of the same bytes, when it can be used.
  final Future<_PreparedResult?>? early;
}

class _PreUploadedTransport implements AttachmentTransport {
  _PreUploadedTransport(
    this._inner,
    this._preUploaded, {
    required this.onCancel,
    required this.answers,
  });

  /// Whether there is a connection to the server.
  final Future<bool> Function() answers;

  /// Told first: a video may still be on its way to being smaller.
  final void Function(String uploadId) onCancel;

  final MatrixAttachmentTransport _inner;
  final Map<String, String> _preUploaded;

  @override
  String get id => _inner.id;

  @override
  String get displayName => _inner.displayName;

  @override
  Future<String> upload(
    List<int> bytes, {
    required String mimeType,
    required String uploadId,
    void Function(int sent, int total)? onProgress,
  }) async {
    final early = _preUploaded.remove(uploadId);
    if (early != null) {
      onProgress?.call(1, 1);
      return early;
    }
    try {
      return await _inner.upload(
        bytes,
        mimeType: mimeType,
        uploadId: uploadId,
        onProgress: onProgress,
      );
    } on AttachmentTransportException catch (error) {
      // Not refused, and nobody there: that is no failure, it waits.
      if (error.retryable && error.statusCode == null && !await answers()) {
        throw const UploadNotReadyException();
      }
      rethrow;
    } on FileSystemException catch (error) {
      // The system's transfer service sends from a file of its own.
      if (!isNoSpace(error.osError)) rethrow;
      throw const UploadProblemException(UploadProblem.noSpace);
    }
  }

  @override
  void cancel(String uploadId) {
    onCancel(uploadId);
    _preUploaded.remove(uploadId);
    _inner.cancel(uploadId);
  }

  @override
  void dispose() => _inner.dispose();
}
