import 'dart:async';

import 'package:collection/collection.dart'
    show IterableExtension, IterableZip, MapEquality;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, immutable, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart' show IdentityGraph;
import 'package:weft_notify/weft_notify.dart'
    show isUnanswered, kReplyReminderMaxGroupPeers;
import 'package:weft_sms/weft_sms.dart';

import '../data/chat_repository.dart';
import '../data/demo_repository.dart';
import '../data/matrix_chat_repository.dart';
import '../data/name_merges.dart';
import '../data/read_points.dart';
import '../data/send_queue_source.dart';
import '../data/sms_chat_repository.dart';
import '../services/attachments/attachment_outbox.dart';
import '../services/attachments/media_shrinker.dart';
import '../services/background/background_work.dart';
import '../services/contacts/separated_chats.dart';
import 'bridge_state_providers.dart';
import 'separated_cleanup.dart';
import '../services/sms/sms_platform.dart';

import 'package:weft_store/weft_store.dart';

import '../services/status/status_feed.dart';
import 'bridge_command_prefix.dart';
import 'device_unlock_providers.dart';
import 'draft_providers.dart';
import 'labels.dart';
import 'nickname_providers.dart';
import 'note_to_self_providers.dart' show nameNoteToSelf;
import 'reply_reminder_providers.dart' show replyReminderSettingsProvider;
import 'session_providers.dart';
import 'snooze.dart';
import 'stores.dart';
import 'taken_out.dart';
import 'thread_attention.dart';

export 'media_recovery.dart' show MediaRecovery, mediaRecoveryProvider;

/// See [OpeningReadPoints].
final openingReadPointsProvider = Provider((_) => OpeningReadPoints());

/// The active data source.
///
/// Demo mode short-circuits to fixtures; otherwise this is the live Matrix
/// session. Reading it before the session is initialised is a programming
/// error — and one that used to be fatal for the whole run rather than for the
/// read that made it.
///
/// [matrixSessionProvider] hands out the same object before and after
/// `initialize()`, so nothing in this provider's dependencies changed when the
/// session became usable. A read from above the auth gate — a share intent on
/// a cold start, a push, anything that asks for the inbox during startup —
/// therefore threw `initialize() has not been called`, Riverpod kept that
/// failure as this provider's state, and every later read rethrew it: signing
/// in led straight to a red `ProviderException` where the inbox should be, for
/// as long as the process lived.
///
/// Watching the bootstrap is what makes the failure temporary. It is the thing
/// that *does* change when the session comes up, so a premature read now fails
/// only until then and the provider rebuilds itself into a working repository
/// — the same shape [storesProvider] already has, and the same lesson
/// [mediaHeadersProvider] carries: a mutable field on an object Riverpod has
/// already handed out is not something Riverpod can recompute on.
///
/// The bootstrap rather than [sessionStateProvider], which is what the headers
/// watch: that one re-emits on every reconnection and soft-logout refresh, and
/// rebuilding the repository on each of those would throw away the identity
/// graph and every open timeline for a token that changed. This resolves once.
final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  if (kDemoMode) return DemoChatRepository();
  // Sennit Web: the phone's repository, through the encrypted link. The auth
  // gate holds the inbox back until the connection exists.
  if (kRemoteClient) return ref.watch(remoteRepositoryProvider).requireValue;

  // First, and before anything that can throw: a dependency only counts once
  // `ref.watch` has run, and a build that threw before reaching this line
  // would be exactly the un-healable failure this guards against.
  if (ref.watch(sessionBootstrapProvider).isLoading) {
    throw StateError(
      'Chat repository read before the session finished starting',
    );
  }

  final stores = ref.watch(storesProvider);
  // After this rebuild, which may be part of another provider's.
  void settingsChanged() => scheduleMicrotask(() {
    if (ref.mounted) ref.read(settingsRevisionProvider.notifier).bump();
  });
  final repository = MatrixChatRepository(
    ref.watch(matrixSessionProvider),
    store: stores.identity,
    searchStore: stores.search,
    retention: stores.retention,
    settings: stores.settings,
    shrinker: ref.watch(mediaShrinkerProvider),
    outbox: AttachmentOutbox(stores.settings),
    sms: ref.watch(smsRepositoryProvider),
    onUploads: ref.watch(backgroundWorkProvider).reflectUploads,
    onSending: ref.watch(backgroundWorkProvider).reflectMessages,
    onSeparated: (separated) {
      ref.read(takenOutProvider).add(separated);
      holdBackFromSeparated(stores.settings, separated);
      settingsChanged();
    },
    onSeparatedHere: (separated) {
      takeBackFromSeparated(stores.settings, separated);
      settingsChanged();
    },
    onSeparatedUnsure: (separated) {
      askAboutSeparated(stores.settings, separated);
      settingsChanged();
    },
    onRestored: (rooms) {
      ref.read(takenOutProvider).remove(rooms);
      final chats = SeparatedChats(stores.settings);
      chats.released = {...chats.released, ...rooms};
      settingsChanged();
    },
    onOpen: settingsChanged,
    settingsCurrent: ref.read(settingsCurrentProvider),
    commandPrefixFor: ref.watch(bridgeCommandPrefixProvider),
    nicknames: ref.read(chatNicknamesProvider),
  );
  ref.listen(
    chatNicknamesProvider,
    (_, nicknames) => repository.setNicknames(nicknames),
  );
  ref.listen(settingsCurrentProvider, (_, current) {
    if (current) repository.settingsAreCurrent();
  });
  ref.onDispose(repository.dispose);
  return repository;
});

/// Whether the settings the devices share are up to date on this one: always
/// without device sync, and with it once a round has gone through that began
/// after this run heard from the homeserver.
class SettingsCurrent extends Notifier<bool> {
  @override
  bool build() =>
      !ref.watch(storesProvider).settings.getBool(WeftSettings.syncEnabled);

  void caughtUp() => state = true;
}

final settingsCurrentProvider = NotifierProvider<SettingsCurrent, bool>(
  SettingsCurrent.new,
);

/// SMS as one more source in the merged inbox, on the platforms that have it:
/// Android, and an iPhone on iOS 26 or later where the user picked Sennit as
/// the default carrier messaging app (TelephonyMessagingKit, EU only). Older
/// iPhones answer "not supported" through the same channel.
///
/// Null everywhere else — and null is not a degraded state. Weft is a Matrix
/// client that can also carry SMS: on a desktop, and on a phone where the user
/// did not make Sennit the messaging app, the SMS network is simply absent
/// from the inbox and nothing else changes.
final smsRepositoryProvider = Provider<SmsChatRepository?>((ref) {
  if (kNoMatrix || !smsPlatformAvailable(defaultTargetPlatform)) return null;

  final platform = SmsPlatform();
  final repository = SmsChatRepository(
    gateway: platform,
    // The region a national-format number is read against. Unset by default,
    // and deliberately not guessed from the locale: a wrong country code does
    // not fail to merge, it merges two different people. With no region,
    // `01234 567890` parses to nothing and only international-format numbers
    // become merge evidence — the conservative half of the trade.
    parser: PhoneNumberParser(defaultCountryCode: _defaultCountryCode(ref)),
  );
  ref.onDispose(() async {
    await repository.dispose();
    await platform.dispose();
  });
  return repository;
});

/// Whether [platform] has an SMS channel at all: Android, and iOS.
bool smsPlatformAvailable(TargetPlatform platform) =>
    platform == TargetPlatform.android || platform == TargetPlatform.iOS;

/// The stored country calling code, or null when there isn't one.
///
/// An empty setting has to read as "no region", not as the empty country code:
/// the parser's contract is that null means *do not guess*, and a blank string
/// prefixing a national number would produce a plausible-looking E.164 that
/// belongs to nobody.
String? _defaultCountryCode(Ref ref) {
  final stored = ref
      .watch(storesProvider)
      .settings
      .getString(WeftSettings.defaultCountryCode);
  return stored == null || stored.trim().isEmpty ? null : stored.trim();
}

/// Auth headers for avatar/media fetches, or null in demo mode or before the
/// client actually has a token.
///
/// Deliberately watches [sessionStateProvider] rather than reading
/// `session.isInitialized` directly. `matrixSessionProvider` returns the same
/// [WeftMatrixSession] instance for the app's whole lifetime, and Riverpod
/// only recomputes a `Provider` when a *watched provider's value* changes —
/// not when a mutable field on an already-returned object changes underneath
/// it. `isInitialized` flips from a private field the moment the SDK's
/// `Client` is constructed, which is *before* `client.init()` has restored
/// any stored access token — so the old code could (and reproducibly did)
/// compute once during that window, cache `null` headers forever, and send
/// every avatar and media request unauthenticated for the rest of the
/// session: a 401 on every single fetch, not a `null` mxc URL, which is
/// exactly the failure mode this was silently causing. `sessionStateProvider`
/// is a real stream that re-emits on every login-state transition, including
/// after `onSoftLogout`'s token refresh, so watching it recomputes the
/// headers exactly when the token is actually usable — and again if it
/// changes later.
final mediaHeadersProvider = Provider<Map<String, String>?>((ref) {
  if (kNoMatrix) return null;
  final state = ref.watch(sessionStateProvider).value;
  switch (state) {
    case null:
    case WeftSessionState.loggedOut:
    case WeftSessionState.connecting:
    // The SDK is mid-refresh; the old token is already known bad, so there is
    // no point sending it. `_onLoginStateChanged` re-emits once the refresh
    // lands, which recomputes this with the new one.
    case WeftSessionState.softLoggedOut:
      return null;
    case WeftSessionState.unverified:
    case WeftSessionState.ready:
      break;
  }
  // The token itself, too: a refresh replaces it without changing the state.
  ref.watch(accessTokenProvider);
  return mediaAuthHeaders(ref.watch(matrixSessionProvider).client);
});

final chatsProvider = StreamProvider<List<Chat>>((ref) {
  final chats = ref.watch(chatRepositoryProvider).watchChats();
  // The user's own names for people, over whatever the networks call them.
  final nicknames = ref.watch(chatNicknamesProvider);
  return chats.map((chats) => nicknames.applyTo(nameNoteToSelf(chats)));
});

/// The conversation of the merged contact [userId] is an account of, or null
/// when it belongs to none.
Chat? mergedContactChat(IdentityGraph graph, List<Chat>? chats, String userId) {
  final contactId = graph.contactIdForUser(userId);
  if (contactId == null || chats == null) return null;
  final chat = chats
      .where((c) => !c.isGroup && c.contactId == contactId)
      .firstOrNull;
  if (chat == null || graph.handlesInContact(contactId).length < 2) return null;
  return chat;
}

/// One conversation, compared by what it says rather than by which one it is.
///
/// [chatsProvider] emits after every sync, and a busy account syncs several
/// times a second: a typing notification in one room, a receipt in another.
/// Nearly all of those change nothing about the conversation a given widget
/// is drawing — but the list is a new list every time, so anything that
/// watches it rebuilds every time. Measured on an inbox of two thousand
/// conversations, that was a 10–19ms frame per sync on an M-series Mac, with
/// nothing on screen different afterwards.
///
/// `ref.watch(chatsProvider.select(...))` is the cure, and [Chat] itself is
/// the wrong thing to select: its `==` is the conversation's id, so a
/// selected [Chat] never notifies at all, changed or not. This is the wrapper
/// in between — equal exactly when [Chat.sameContentAs] says nothing moved.
@immutable
class ChatContent {
  const ChatContent(this.chat);

  final Chat chat;

  /// The conversation called [chatId] in [chats], or null.
  static ChatContent? find(List<Chat>? chats, String chatId) {
    if (chats == null) return null;
    for (final chat in chats) {
      if (chat.id == chatId) return ChatContent(chat);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ChatContent && other.chat.sameContentAs(chat);

  @override
  int get hashCode => chat.id.hashCode;
}

/// Hands back the previous value when the new one says the same thing.
///
/// A `Provider` notifies when its value is not `==` to the last one, and a
/// list or a map built fresh on every run never is. Returning the *old*
/// object for unchanged content is what lets a provider that recomputes on
/// every sync stay silent on nearly all of them.
///
/// One per provider, held in a provider of its own so the memory belongs to
/// the container rather than to the process — two `ProviderScope`s, or two
/// tests, must not share a last value.
class _Unchanging<T> {
  _Unchanging(this._same);

  final bool Function(T previous, T next) _same;
  T? _last;
  bool _has = false;

  T call(T next) {
    if (_has && _same(_last as T, next)) return _last as T;
    _has = true;
    return _last = next;
  }
}

final _visibleChatsMemo = Provider(
  (ref) => _Unchanging<List<Chat>>(Chat.sameContentList),
);
final _pendingRequestsMemo = Provider(
  (ref) => _Unchanging<List<Chat>>(Chat.sameContentList),
);
final _unreadByNetworkMemo = Provider(
  (ref) => _Unchanging<Map<InboxNetwork, int>>(
    const MapEquality<InboxNetwork, int>().equals,
  ),
);

/// What polls [roomId]'s bridge carries, for the "end poll" button on a poll
/// the reader started. Room features change when a bridge is upgraded, not
/// while a chat is open, so one read per room per screen is enough.
final pollSupportProvider = FutureProvider.autoDispose
    .family<PollSupport, String>(
      (ref, roomId) => ref.watch(chatRepositoryProvider).pollSupport(roomId),
    );

/// Whether one conversation's encrypted rooms hold any unverified device.
///
/// A family over the chat id rather than a field on [Chat], because it is the
/// one fact about a chat that comes from the key store instead of the timeline
/// and would otherwise drag E2EE state through every repository that builds a
/// chat, including the demo one. Watching [chatsProvider] is what recomputes it
/// when a merge changes which rooms the conversation covers.
///
/// Failures resolve to [RoomTrust.none]. The banner is an advisory, and a
/// key-store hiccup must not put a red bar over a chat that is fine.
///
/// Two clocks, neither of them the sync. The *rooms* are watched through a
/// `select`, so a merge re-asks at once and the thousand syncs that touch
/// nothing about this conversation's composition do not. The *devices* behind
/// those rooms change with no word to the inbox at all — a contact signs in on
/// a new phone — so the answer is also re-asked on a slow timer for as long as
/// something is showing it. Watching the whole list instead walked every
/// member's device keys in every encrypted leg after each sync: several times
/// a second, in a group of hundreds, for a banner that changes once a month.
final chatTrustProvider = FutureProvider.family<RoomTrust, String>((
  ref,
  chatId,
) async {
  if (kNoMatrix) return RoomTrust.none;

  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized || !session.encryptionEnabled) {
    return RoomTrust.none;
  }

  final roomIds = ref.watch(
    chatsProvider.select(
      (chats) => ChatContent.find(chats.value, chatId)?.chat.roomIds.join('\n'),
    ),
  );
  if (roomIds == null) return RoomTrust.none;

  // A device of one's own that was just confirmed is not in question for
  // another minute.
  ref.watch(ownTrustRevisionProvider);
  final refresh = Timer(_trustRefreshInterval, ref.invalidateSelf);
  ref.onDispose(refresh.cancel);

  try {
    return await trustOfRooms([
      for (final roomId in roomIds.split('\n'))
        ?session.client.getRoomById(roomId),
    ]);
  } catch (_) {
    return RoomTrust.none;
  }
});

/// How stale a conversation's device trust may get while it is on screen.
const Duration _trustRefreshInterval = Duration(seconds: 10);

/// Uploads in flight for one chat, keyed by chat id.
///
/// Separate from the timeline because an upload is not a message yet — see
/// [ChatRepository.watchUploads]. The chat view draws these below the settled
/// messages and each disappears when its real event arrives.
final chatUploadsProvider = StreamProvider.family<List<UploadTask>, String>((
  ref,
  chatId,
) {
  return ref.watch(chatRepositoryProvider).watchUploads(chatId);
});

/// Why each failed message did not leave, by its event id.
///
/// Empty for a repository with no send queue to report on — the demo, Sennit
/// Web — where a failed message simply says "Not sent".
final sendFailuresProvider = StreamProvider<Map<String, SendFailure>>((
  ref,
) async* {
  final repo = ref.watch(chatRepositoryProvider);
  if (repo is! SendQueueSource) {
    yield const {};
    return;
  }
  final queue = repo as SendQueueSource;
  yield queue.sendFailures;
  yield* queue.sendFailureChanges;
});

/// Reads a picked file's bytes.
///
/// The same loader the Matrix send path uses, exposed as a provider so the
/// preview sheet renders a real thumbnail through it and a widget test can hand
/// back fixture pixels instead of touching a disk that has no such file.
final attachmentFileReaderProvider = Provider<AttachmentBytesLoader>(
  (ref) => readAttachmentFile,
);

/// Whether the user sends public read receipts.
///
/// Read by the *ticks* as well as by the sender, and that is the point of it
/// being a provider rather than a lookup inside `markRead`. Turning receipts off
/// is a two-way switch: bridges relay the public receipt to the remote network
/// as its own read marker, and nearly all of them stop relaying the other
/// direction in return — so the user who switched it off is also the user whose
/// blue ticks will never arrive again. A bubble that went on drawing two grey
/// ticks would be telling them the other side has not looked at their message,
/// which is not what happened.
///
/// Defaults to **on**, matching the sender's own fallback, so the two cannot
/// disagree about what an unset key means.
final sendReadReceiptsProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  try {
    return ref
        .read(storesProvider)
        .settings
        .getBool(WeftSettings.sendReadReceipts, fallback: true);
  } on Object {
    return true;
  }
});

/// Whether Return sends the message, or breaks the line.
///
/// On by default, as in every desktop messenger: Return sends and Shift+Return
/// breaks the line. Someone who writes paragraphs can turn it off, and then
/// Return breaks the line and ⌘/Ctrl+Return sends.
final sendOnEnterProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  try {
    return ref
        .read(storesProvider)
        .settings
        .getBool(WeftSettings.sendOnEnter, fallback: true);
  } on Object {
    // `Object`, not `StateError`: reading a provider that threw during its own
    // creation rethrows a `ProviderException` wrapping the cause, so catching
    // the cause catches nothing — and the composer's setting took the whole
    // chat view down with it before the stores had finished bootstrapping.
    return true;
  }
});

/// Whether the on-screen keyboard's Return key sends ("Send with Return").
///
/// Off by default: on a phone Return breaks the line and the Send button
/// sends. Only the soft keyboard reads it; a hardware keyboard follows
/// [sendOnEnterProvider].
final sendWithReturnProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  try {
    return ref
        .read(storesProvider)
        .settings
        .getBool(WeftSettings.sendWithReturn, fallback: false);
  } on Object {
    // `Object` for the reason given in [sendOnEnterProvider].
    return false;
  }
});

/// What time it is.
///
/// A provider because two things need to disagree about it: the app, which
/// wants the real clock, and a golden, which wants the instant its fixtures
/// are dated against. Before this the *formatter* held a fixed instant so the
/// goldens would settle — and shipped it, so every real message in the inbox
/// was newer than "now" and every conversation was labelled "Now".
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The networks the account has conversations on, for the rail and the
/// sidebar.
///
/// `ChatRepository.availableNetworks` is a plain getter, so nothing announces
/// that a bridge's first room has arrived. The rail used to find out by being
/// rebuilt after every sync along with everything else; now that the shells
/// only rebuild for a reason, this is the reason — asked on the same heartbeat,
/// and silent unless the answer changed.
///
/// A bridge Sennit has no network for gets an entry of its own, under the
/// name and picture it gives itself, after the networks Sennit knows — its
/// chats would otherwise have no door in the rail at all.
final availableNetworksProvider = Provider<List<InboxNetwork>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final bridges = <InboxNetwork>{
    for (final chat in chats)
      for (final source in chat.sources)
        if (source.network == ChatNetwork.unknown) source.inboxNetwork,
  }.toList()..sort((a, b) => a.label.compareTo(b.label));
  final withChats = ref.watch(chatRepositoryProvider).availableNetworks;
  // A network the account is signed in to belongs in the rail before its
  // first chat arrives: an account with no conversations on it yet, or a
  // bridge still importing them, is connected all the same, and a rail that
  // leaves it out reads as a sign-in that did not work.
  final signedIn = ref
      .watch(connectedNetworksProvider)
      .where((network) => !withChats.contains(network));
  final networks = signedIn.isEmpty
      ? withChats
      : ([...withChats, ...signedIn]
          ..sort((a, b) => a.index.compareTo(b.index)));
  return ref.read(_availableNetworksMemo)([
    for (final network in networks)
      if (network != ChatNetwork.unknown) InboxNetwork(network),
    ...bridges,
  ]);
});

/// The networks whose bridge last said an account is signed in on it, chats
/// or not.
///
/// Filled in by whatever asks the bridges how their sign-ins are — the
/// Bridges screen, a finished sign-in, the inbox once the first sync is in —
/// so the rail can show a network the moment it is connected.
final connectedNetworksProvider =
    NotifierProvider<ConnectedNetworks, Set<ChatNetwork>>(
      ConnectedNetworks.new,
    );

class ConnectedNetworks extends Notifier<Set<ChatNetwork>> {
  // Until the bridges answer, what they said last time for this account.
  @override
  Set<ChatNetwork> build() =>
      ref.watch(lastKnownStatesProvider)?.connected ?? const {};

  void mark(ChatNetwork network, {required bool connected}) {
    if (network == ChatNetwork.unknown) return;
    if (state.contains(network) == connected) return;
    state = connected ? {...state, network} : ({...state}..remove(network));
  }
}

final _availableNetworksMemo = Provider(
  (ref) => _Unchanging<List<InboxNetwork>>(
    // Entries are equal by what they are; a bridge renaming itself or
    // changing its picture is still a change the rail has to draw.
    (a, b) =>
        a.length == b.length &&
        IterableZip([a, b]).every(
          (pair) => pair[0] == pair[1] && pair[0].bridge == pair[1].bridge,
        ),
  ),
);

/// Networks selected in the left rail. Empty means "show everything".
///
/// The selection is kept on this device and comes back on the next start.
/// The rail's entries are only known once the chats have loaded, so the saved
/// one waits for them: what is still there is selected, and an entry whose
/// account was removed meanwhile is dropped without a word — the inbox opens
/// on everything instead of on an empty list.
class NetworkFilterNotifier extends Notifier<Set<InboxNetwork>> {
  /// Saved entry keys not yet matched against the rail; null once settled.
  Set<String>? _pending;

  @override
  Set<InboxNetwork> build() {
    _pending = _saved();
    if (_pending == null) return const {};
    ref.listen<List<InboxNetwork>>(availableNetworksProvider, (_, available) {
      final restored = _match(available);
      if (restored != null) state = restored;
    }, onError: (_, _) {});
    try {
      return _match(ref.read(availableNetworksProvider)) ?? const {};
    } on Object {
      // No chats to match against yet (no repository in a test); the
      // listener above settles it when they come.
      return const {};
    }
  }

  /// The saved entries that [available] still offers, or null while the rail
  /// is empty — the chats have not loaded yet.
  Set<InboxNetwork>? _match(List<InboxNetwork> available) {
    final pending = _pending;
    if (pending == null || available.isEmpty) return null;
    _pending = null;
    final matched = {
      for (final entry in available)
        if (pending.contains(railEntryKey(entry))) entry,
    };
    // Single-select keeps to one entry even if the setting changed since.
    return matched.length > 1 && !_multiSelect ? {matched.first} : matched;
  }

  Set<String>? _saved() {
    final list = storesOrNull(
      ref,
    )?.settings.getJson(WeftSettings.inboxLastRail)?['entries'];
    if (list is! List) return null;
    final keys = list.whereType<String>().toSet();
    return keys.isEmpty ? null : keys;
  }

  set _selection(Set<InboxNetwork> next) {
    // The user picked something: a saved entry still waiting must not
    // override it when the chats arrive.
    _pending = null;
    state = next;
    try {
      final settings = ref.read(storesProvider).settings;
      if (next.isEmpty) {
        settings.remove(WeftSettings.inboxLastRail);
      } else {
        settings.setJson(WeftSettings.inboxLastRail, {
          'entries': [for (final entry in next) railEntryKey(entry)]..sort(),
        });
      }
    } on Object {
      // Stores not bootstrapped (tests pumping the shell directly).
    }
  }

  void toggle(InboxNetwork network) {
    final multi = _multiSelect;
    if (multi) {
      final next = {...state};
      if (!next.remove(network)) next.add(network);
      _selection = next;
      return;
    }
    // Single-select: one network at a time; tapping the active one clears
    // back to All. Radio behaviour, which is what most people expect of a
    // sidebar like this.
    _selection = state.length == 1 && state.contains(network)
        ? const {}
        : {network};
  }

  bool get _multiSelect {
    try {
      return ref
          .read(storesProvider)
          .settings
          .getBool(WeftSettings.railMultiSelect);
    } on StateError {
      // Stores not bootstrapped (tests pumping the shell directly).
      return false;
    }
  }

  void clear() => _selection = const {};

  /// Shows [network] alone, whatever was picked before — the ⌘1…9 keys, which
  /// go *to* a rail entry rather than toggling it.
  void only(InboxNetwork network) => _selection = {network};
}

/// How a rail entry is saved: the network's id, or the bridge's under a
/// prefix of its own so a bridge can never be read back as a network.
@visibleForTesting
String railEntryKey(InboxNetwork entry) {
  final bridge = entry.bridge;
  return bridge != null ? 'bridge:${bridge.id}' : entry.network.id;
}

final networkFilterProvider =
    NotifierProvider<NetworkFilterNotifier, Set<InboxNetwork>>(
      NetworkFilterNotifier.new,
    );

/// The chat open in the detail pane, if any.
class SelectedChatNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? chatId) {
    // Choosing a chat by hand opens it where it was, not at a message some
    // earlier link pointed at.
    ref.read(chatJumpProvider.notifier).set(null);
    // Chosen again, it still has to come into view from another tab.
    if (chatId != null && chatId == state) return ref.notifyListeners();
    state = chatId;
  }
}

final selectedChatProvider = NotifierProvider<SelectedChatNotifier, String?>(
  SelectedChatNotifier.new,
);

/// The message the two-pane layout should open its selected chat at, when a
/// link asked for one — a reaction notification's tap. Read with
/// [selectedChatProvider]; it applies only while its chat is the one selected.
class ChatJumpNotifier extends Notifier<({String chatId, String eventId})?> {
  @override
  ({String chatId, String eventId})? build() => null;

  void set(({String chatId, String eventId})? jump) => state = jump;
}

final chatJumpProvider =
    NotifierProvider<ChatJumpNotifier, ({String chatId, String eventId})?>(
      ChatJumpNotifier.new,
    );

/// Chats picked in the inbox's selection mode.
///
/// Empty means the mode is off entirely, so there is no separate flag to keep
/// in step with the set.
class ChatSelectionNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  /// Whether the inbox is in selection mode with nothing picked yet.
  ///
  /// Selection used to be entered by long-pressing a row, which made the mode
  /// and its first member the same act — fine until holding a row came to mean
  /// something else. Now the mode is entered deliberately and starts empty, so
  /// it needs a state of its own: an empty set no longer means "not
  /// selecting".
  bool _active = false;
  bool get isActive => _active || state.isNotEmpty;

  /// Enters selection mode with nothing selected.
  void begin() {
    _active = true;
    // The set is what listeners watch, so the mode change has to reach them
    // through it. A fresh instance is not `==` to the old one, which is what
    // makes an empty-to-empty transition notify at all.
    state = <String>{...state};
  }

  void toggle(String chatId) {
    final next = {...state};
    if (!next.remove(chatId)) next.add(chatId);
    state = next;
  }

  void selectAll(Iterable<String> chatIds) => state = chatIds.toSet();

  void clear() {
    _active = false;
    state = const {};
  }
}

final chatSelectionProvider =
    NotifierProvider<ChatSelectionNotifier, Set<String>>(
      ChatSelectionNotifier.new,
    );

/// Whether the inbox is showing archived chats instead of active ones.
class ShowArchivedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() {
    state = !state;
    if (state && ref.read(showSnoozedProvider)) {
      ref.read(showSnoozedProvider.notifier).toggle();
    }
  }
}

final showArchivedProvider = NotifierProvider<ShowArchivedNotifier, bool>(
  ShowArchivedNotifier.new,
);

/// Networks kept out of the "All" view; the rail is their only door.
class HiddenFromAllNotifier extends Notifier<Set<ChatNetwork>> {
  @override
  Set<ChatNetwork> build() {
    final json = watchStoredJson(ref, WeftSettings.inboxHiddenFromAll);
    final list = json?['networks'];
    if (list is! List) return const {};
    return {for (final id in list.whereType<String>()) ChatNetwork.fromId(id)}
      ..remove(ChatNetwork.unknown);
  }

  void toggle(ChatNetwork network) {
    final next = {...state};
    if (!next.remove(network)) next.add(network);
    state = next;
    storesOrNull(ref)?.settings.setJson(WeftSettings.inboxHiddenFromAll, {
      'networks': [for (final n in next) n.id]..sort(),
    });
  }
}

final hiddenFromAllProvider =
    NotifierProvider<HiddenFromAllNotifier, Set<ChatNetwork>>(
      HiddenFromAllNotifier.new,
    );

/// One-tap slices of the inbox: just what's unread, just the groups, just
/// the one-on-ones, just the ones waiting on an answer, just the ones with
/// something half-written. A second tap on the
/// active chip turns it back off.
enum InboxQuickFilter { unread, groups, people, needsReply, drafts }

/// Whether someone in [chat] spoke last and is waiting on the user.
///
/// [isUnanswered], the rule reply reminders use too, so a reaction answers a
/// chat here exactly when it stops its reminders. Read or not: an unread
/// message needs an answer as much as a read one. Only people and small
/// groups, by the same measure reply reminders use — in a big group the last
/// word is rarely addressed to anyone.
bool needsReply(Chat chat, {bool reactionsCount = true}) {
  if (!isUnanswered(chat, reactionsCount: reactionsCount)) return false;
  if (!chat.isGroup) return true;
  final peers = chat.participantCount;
  return peers != null && peers <= kReplyReminderMaxGroupPeers;
}

/// Kept on this device and restored on the next start; a name this version
/// does not know reads as no filter.
class InboxQuickFilterNotifier extends Notifier<InboxQuickFilter?> {
  @override
  InboxQuickFilter? build() {
    final saved = storesOrNull(
      ref,
    )?.settings.getString(WeftSettings.inboxLastQuickFilter);
    return InboxQuickFilter.values.firstWhereOrNull((f) => f.name == saved);
  }

  void toggle(InboxQuickFilter filter) {
    state = state == filter ? null : filter;
    try {
      final settings = ref.read(storesProvider).settings;
      final next = state;
      if (next == null) {
        settings.remove(WeftSettings.inboxLastQuickFilter);
      } else {
        settings.setString(WeftSettings.inboxLastQuickFilter, next.name);
      }
    } on Object {
      // Stores not bootstrapped (tests pumping the shell directly).
    }
  }
}

final inboxQuickFilterProvider =
    NotifierProvider<InboxQuickFilterNotifier, InboxQuickFilter?>(
      InboxQuickFilterNotifier.new,
    );

/// The inbox after the rail filter is applied.
final visibleChatsProvider = Provider<List<Chat>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final filter = ref.watch(networkFilterProvider);
  final showArchived = ref.watch(showArchivedProvider);
  // Bridge management bots are plumbing, not conversations; they open from
  // the bridges screen instead of sitting between real chats in the inbox.
  final service = ref.watch(chatRepositoryProvider).serviceChatIds;
  // Labels compose with the network rail: the rail says which apps, the label
  // says which *life* — Work on WhatsApp, Family across everything.
  final label = ref.watch(labelFilterProvider);
  final labels = ref.watch(chatLabelsProvider.notifier);
  ref.watch(chatLabelsProvider);
  // Labels outside their active hours with "hide from inbox" on. Only the
  // unfiltered inbox drops their chats: picking the label itself shows them,
  // so an off-duty chat is one tap away rather than gone.
  final offDuty = label == null
      ? ref.watch(hiddenLabelsProvider)
      : const <String>{};
  // The broadcast group leaves the list in `rings` mode (its content lives
  // in the story row) and in `off` mode (the user asked for none of it);
  // only `group` mode shows it as an ordinary conversation.
  final statusChatIds = ref.watch(statusModeProvider) == StatusMode.group
      ? const <String>{}
      : ref.watch(statusChatIdsProvider);
  final quick = ref.watch(inboxQuickFilterProvider);
  // Unread for nothing but threads the user turned notifications off for.
  final quiet = quick == InboxQuickFilter.unread
      ? {
          for (final chat in watchAttentionChats(ref) ?? const <Chat>[])
            if (chat.unreadCount == 0) chat.id,
        }
      : const <String>{};
  final reactionsCount =
      quick == InboxQuickFilter.needsReply &&
      ref.watch(
        replyReminderSettingsProvider.select((s) => s.reactionsCountAsReply),
      );
  final drafts = quick == InboxQuickFilter.drafts
      ? ref.watch(draftsProvider)
      : const <String, String>{};
  // A network hidden from "All" only appears when the rail filter names it
  // (alone or with others) — the combined view stays clean, the door stays
  // one tap away. A merged chat with any visible leg is not hidden: hiding
  // a whole person because one of their networks is tucked away would be
  // the wrong reading of the setting.
  final hiddenFromAll = ref.watch(hiddenFromAllProvider);
  // A snoozed chat is out of every view but the snoozed one, however much
  // happens in it, until its time is up; then it is back on top.
  final snoozes = ref.watch(snoozeViewProvider);
  if (ref.watch(showSnoozedProvider)) {
    final snoozed = filterChats(
      chats
          .where((c) => snoozes.isSnoozed(c.id) && !service.contains(c.id))
          .toList(),
      filter,
    );
    // The one coming back soonest first.
    snoozed.sort((a, b) {
      final byTime = snoozes.active[a.id]!.compareTo(snoozes.active[b.id]!);
      return byTime != 0 ? byTime : Chat.byActivity(a, b);
    });
    return ref.read(_visibleChatsMemo)(snoozed);
  }
  final filtered = filterChats(
    chats
        .where(
          (c) =>
              c.archived == showArchived &&
              !snoozes.isSnoozed(c.id) &&
              // Held out of the inbox proper, which is the whole feature: a
              // conversation from someone the user has never talked to should
              // be something they *choose* to look at, not a row that has
              // already pushed a real conversation down the list. They are in
              // [pendingRequestsProvider], one tap away. Archived, they are
              // not in there, so the archive is where they are found.
              (showArchived || !c.isPendingRequest) &&
              !service.contains(c.id) &&
              !statusChatIds.contains(c.id) &&
              (label == null || labels.ofChat(c.id).contains(label)) &&
              !labelsOffDuty(labels.ofChat(c.id), offDuty) &&
              (filter.isNotEmpty ||
                  hiddenFromAll.isEmpty ||
                  c.networks.isEmpty ||
                  !c.networks.every(hiddenFromAll.contains)) &&
              switch (quick) {
                null => true,
                InboxQuickFilter.unread =>
                  c.unreadCount > 0 && !quiet.contains(c.id),
                InboxQuickFilter.groups => c.isGroup,
                InboxQuickFilter.people => !c.isGroup && !c.isNoteToSelf,
                InboxQuickFilter.needsReply => needsReply(
                  c,
                  reactionsCount: reactionsCount,
                ),
                // Kept per room as well as per merged chat; any will do.
                InboxQuickFilter.drafts =>
                  drafts.containsKey(c.id) || c.roomIds.any(drafts.containsKey),
              },
        )
        .toList(),
    filter,
  );

  // Pinned first, in the order the user gave them (see [PinOrder]), then
  // most recent activity — a message or a reaction, never
  // a profile picture or a room rename; see [Chat.lastActivityAt].
  // A chat back from snooze sorts as if something happened in it the moment
  // it came back, so it is at the top then and moves down like any other.
  final returned = snoozes.returned;
  final sorted = [...filtered]
    ..sort((a, b) {
      final pins = PinOrder.comparePinnedFirst(a, b);
      if (pins != 0) return pins;
      if (returned.isNotEmpty) {
        final ta = snoozeSortTime(a, returned[a.id]);
        final tb = snoozeSortTime(b, returned[b.id]);
        if (ta != tb) {
          if (ta == null) return 1;
          if (tb == null) return -1;
          return tb.compareTo(ta);
        }
      }
      return Chat.byActivity(a, b);
    });
  // The same list object when nothing in it moved, so the inbox is rebuilt by
  // a sync that changed a row and not by every sync there is.
  return ref.read(_visibleChatsMemo)(sorted);
});

/// Whether a chat carrying [chatLabels] is out of the inbox because every one
/// of them is off duty. One label still on keeps the chat — see
/// `LabelSchedules` for why.
bool labelsOffDuty(Set<String> chatLabels, Set<String> offDuty) =>
    offDuty.isNotEmpty &&
    chatLabels.isNotEmpty &&
    chatLabels.every(offDuty.contains);

/// Conversations waiting for the user to accept or decline them.
///
/// Deliberately *not* narrowed by the rail's network filter, the label filter
/// or the quick filters. A request is a decision the user has not made yet, and
/// a decision hidden by a filter they set for another purpose is one they never
/// make — the conversation simply never appears again. The archived split is
/// honoured, because an archived room is one they have already dealt with.
///
/// Service chats are excluded for the same reason they are excluded everywhere:
/// a bridge bot messaging its own management room is plumbing, and it would
/// otherwise arrive as a stranger asking to talk.
///
/// Newest first, so the one that just arrived is the one at the top.
final pendingRequestsProvider = Provider<List<Chat>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final service = ref.watch(chatRepositoryProvider).serviceChatIds;
  final requests = chats
      .where(
        (c) => c.isPendingRequest && !c.archived && !service.contains(c.id),
      )
      .toList();
  requests.sort(Chat.byActivity);
  return ref.read(_pendingRequestsMemo)(List.unmodifiable(requests));
});

/// How many chats the note about the archive is about: those that left the
/// inbox when their archive tag was first read and that the archive now
/// shows. 0 when there is nothing to say, or it was closed on any device.
final archiveNoteCountProvider = Provider<int>((ref) {
  final repository = ref.watch(chatRepositoryProvider);
  if (repository is! MatrixChatRepository) return 0;
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings?.getBool(WeftSettings.archiveNoteClosed) ?? false) return 0;
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final moved = repository.movedToArchive;
  if (moved.isEmpty) return 0;
  final service = repository.serviceChatIds;
  final statuses = ref.watch(statusModeProvider) == StatusMode.group
      ? const <String>{}
      : ref.watch(statusChatIdsProvider);
  final snoozes = ref.watch(snoozeViewProvider);
  final hidden = ref.watch(hiddenFromAllProvider);
  final offDuty = ref.watch(hiddenLabelsProvider);
  final labels = ref.watch(chatLabelsProvider.notifier);
  ref.watch(chatLabelsProvider);
  return chats
      .where(
        (c) =>
            c.archived &&
            c.roomIds.any(moved.contains) &&
            !service.contains(c.id) &&
            !statuses.contains(c.id) &&
            !snoozes.isSnoozed(c.id) &&
            !labelsOffDuty(labels.ofChat(c.id), offDuty) &&
            (c.networks.isEmpty || !c.networks.every(hidden.contains)),
      )
      .length;
});

/// The chats the note about separated chats names: those not merged again
/// since.
final separatedChatsProvider = Provider<List<SeparatedChat>>((ref) {
  ref
    ..watch(settingsRevisionProvider)
    ..watch(chatsProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  final chats = SeparatedChats(settings).all;
  if (chats.isEmpty) return const [];
  final graph = ref.watch(chatRepositoryProvider).identityGraph;
  return [
    for (final chat in chats)
      if (graph.contactIdOf(chat.id) != graph.contactIdOf(chat.from)) chat,
  ];
});

/// The contacts merged by name alone; nothing where the repository does not
/// merge by itself.
final nameMergesProvider = Provider<NameMerges>((ref) {
  ref.watch(chatsProvider);
  return switch (ref.watch(chatRepositoryProvider)) {
    final NameMergeSource source => source.nameMerges,
    _ => (merges: const [], complete: true),
  };
});

/// The newest message in one of the chats in them.
final nameMergeLastMessageProvider = Provider.autoDispose
    .family<WeftMessage?, NetworkHandle>((ref, chat) {
      ref.watch(chatsProvider);
      return switch (ref.watch(chatRepositoryProvider)) {
        final NameMergeSource source => source.lastMessageIn(chat),
        _ => null,
      };
    });

/// The user name of an account in one of them, where it is known.
final nameMergeUsernameProvider = FutureProvider.autoDispose
    .family<String?, NetworkHandle>(
      (ref, chat) => switch (ref.watch(chatRepositoryProvider)) {
        final NameMergeSource source => source.usernameOf(chat),
        _ => Future.value(),
      },
    );

/// Whether to ask the user to look through them: once, on one device, and when
/// it is known which they are.
final nameMergesNoteProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null || settings.getBool(WeftSettings.nameMergesClosed)) {
    return false;
  }
  final (:merges, :complete) = ref.watch(nameMergesProvider);
  return complete && merges.isNotEmpty;
});

/// Unread totals per network, for the rail badges.
///
/// Deliberately *not* narrowed by the rail's own filter or the quick filters —
/// a badge that disappeared when you filtered somewhere else would be useless.
/// It is narrowed by the things the inbox will never show at all, which is a
/// different question and was the bug: the count came off the raw list, so a
/// WhatsApp status broadcast and the bridge bots' service rooms each put a
/// badge on a network whose inbox contains nothing unread. Tapping it showed
/// an empty result and no way to clear the mark.
final unreadByNetworkProvider = Provider<Map<InboxNetwork, int>>(
  (ref) => ref.read(_unreadByNetworkMemo)(unreadByNetwork(_countedChats(ref))),
);

/// How many conversations those messages are in.
final unreadChatCountProvider = Provider<int>(
  (ref) => _countedChats(ref).where((chat) => chat.unreadCount > 0).length,
);

/// The conversations whose unread messages are counted.
List<Chat> _countedChats(Ref ref) {
  // Without the threads the user turned notifications off for.
  final chats = watchAttentionChats(ref) ?? const <Chat>[];
  final service = ref.watch(chatRepositoryProvider).serviceChatIds;
  // The broadcast group is a conversation only in `group` mode; in the other
  // two its content is a story row or nothing, and neither is something a
  // rail badge can send anyone to.
  final statusChatIds = ref.watch(statusModeProvider) == StatusMode.group
      ? const <String>{}
      : ref.watch(statusChatIdsProvider);
  // A snoozed chat is asked not to call for attention, badges included.
  final snoozes = ref.watch(snoozeViewProvider);

  return [
    for (final chat in chats)
      if (!chat.archived &&
          !snoozes.isSnoozed(chat.id) &&
          !service.contains(chat.id) &&
          !statusChatIds.contains(chat.id))
        chat,
  ];
}

/// Whether a playing voice message moves to the earpiece at the ear, true
/// until the stores are open.
final raiseToListenProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings?.getBool(WeftSettings.raiseToListen, fallback: true) ?? true;
});
