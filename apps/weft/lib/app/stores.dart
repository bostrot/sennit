import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/widgets.dart' show Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../features/whats_new/whats_new.dart' show recordLaunchVersion;
import '../services/account/account_deletion.dart' show finishLocalErase;
import '../services/backup/backup_service.dart' show kSennitVersion;
import '../services/notifications/client_lease.dart' show releaseHeadlessStores;
import '../services/review/review_prompt.dart';
import 'advanced_settings.dart' show decideAdvancedStart;
import 'session_providers.dart';

/// Every store, opened once at startup.
///
/// Secrets are read into memory here so the providers that need them —
/// embedding and transcription builders — can stay synchronous. They are
/// re-read only when the user edits them in settings.
class WeftStores {
  WeftStores._({
    required this.db,
    required this.identity,
    required this.settings,
    required this.search,
    required this.transcripts,
    required this.retention,
    required this.linkPreviews,
    required this.syncState,
    required this.secrets,
    required this.embeddingApiKey,
    required this.transcriptionApiKey,
    this.homeAssistantToken,
    this.paperlessToken,
    this.llmApiKey,
    this.sennitAiKey,
    this.sennitAiFreeKey,
    this.calendarIcsUrl,
    this.personMemory,
    Set<String> lostSecrets = const {},
  }) : lostSecrets = {...lostSecrets};

  final WeftDatabase db;
  final IdentityStore identity;
  final SettingsStore settings;
  final SearchStore search;
  final TranscriptStore transcripts;

  /// Which chats erase themselves, and what has already been erased here.
  final RetentionStore retention;

  /// Answers the homeserver has already given about links, so a scroll past
  /// the same bubble does not ask it again. See [LinkPreviewStore].
  final LinkPreviewStore linkPreviews;

  /// What device sync last shared — see `StoreSyncLocal`.
  final SyncStateStore syncState;

  final SecretStore secrets;

  String? embeddingApiKey;
  String? transcriptionApiKey;
  String? homeAssistantToken;
  String? paperlessToken;
  String? llmApiKey;

  /// The key Sennit AI's gateway knows this subscriber by, handed out for a
  /// store purchase — see `SennitAiGateway`. Never synced: each device
  /// activates with its own store's proof of purchase.
  String? sennitAiKey;

  /// The key for the account's free Sennit AI requests, once the user turned
  /// them on. Never synced, like [sennitAiKey].
  String? sennitAiFreeKey;

  /// The shared calendars' addresses, one per line — see `icsUrisFrom`. Held
  /// with the secrets because a private ICS address carries its access token
  /// in the URL.
  String? calendarIcsUrl;

  /// What the user noted about the people they write to, as the keychain
  /// holds it — `MemoryBook.encode`'s blob. Read here with the secrets,
  /// so a prompt written in the background never waits on the keychain.
  String? personMemory;

  /// The keychain entries this device had and has no more, by name: damaged,
  /// gone without anyone here removing them, or in a keyring that is not
  /// there this time. Empty values that are *not*
  /// an answer — device sync must not pass them on as a removal, and the
  /// screens say what happened. An entry written again leaves the set.
  final Set<String> lostSecrets;

  /// Whether the shared calendars' links were lost on this device.
  bool get calendarLinksLost =>
      lostSecrets.contains(SecretStore.calendarIcsUrl);

  /// Test construction: everything in memory, no platform channels.
  ///
  /// [open] awaits secure-storage reads, which are method-channel calls that
  /// never complete under flutter_test's fake-async zone — a test using the
  /// real factory hangs at its first pump.
  ///
  /// The picture of the chat list at the first start draws from one too.
  factory WeftStores.inMemory({
    @visibleForTesting SecretStore? secretStore,
    @visibleForTesting Set<String> lostSecrets = const {},
  }) {
    final db = WeftDatabase.openAt(':memory:');
    final settings = SettingsStore(db);
    return WeftStores._(
      db: db,
      identity: IdentityStore(db),
      settings: settings,
      search: SearchStore(db),
      transcripts: TranscriptStore(db),
      retention: RetentionStore(db, settings),
      linkPreviews: LinkPreviewStore(db),
      syncState: SyncStateStore(db),
      secrets: secretStore ?? SecretStore(),
      embeddingApiKey: null,
      transcriptionApiKey: null,
      lostSecrets: lostSecrets,
    );
  }

  /// [secretStore] exists for tests: the real one talks to the platform
  /// keychain over a method channel, which never answers under `flutter_test`.
  ///
  /// [encryptOld] and [onProgress] are for the app: see [WeftDatabase.open].
  /// A background start opens the database as it finds it.
  ///
  /// [mayStartOver] is for the app too: it lets a keychain that has refused
  /// for long enough be emptied. A background start only waits — it runs
  /// while the phone is locked, asks far more often, and has nobody to tell.
  ///
  /// [finishErase] is what goes with the index and the secrets when an erasing
  /// is still to be finished, for the sign-ins noted with it. Without it the
  /// erasing stays owed.
  static Future<WeftStores> open({
    String? directoryOverride,
    SecretStore? secretStore,
    bool encryptOld = false,
    bool mayStartOver = false,
    void Function(double progress)? onProgress,
    List<Future<void> Function()> Function(Set<String> signIns)? finishErase,
    Duration patience = const Duration(seconds: 20),
  }) async {
    await WeftDatabase.loadEngine();
    final secrets = secretStore ?? SecretStore();
    final db = directoryOverride != null
        ? WeftDatabase.openAt(directoryOverride)
        : await WeftDatabase.open(
            keys: secrets.indexKeys,
            convert: encryptOld,
            beforeConverting: releaseHeadlessStores,
            onProgress: onProgress,
          );
    try {
      return await _openOn(
        db,
        secrets,
        encryptOld: encryptOld,
        mayStartOver: mayStartOver,
        finishErase: finishErase,
        patience: patience,
      );
    } on Object {
      // Whatever it was: whoever tries again opens another connection.
      db.dispose();
      rethrow;
    }
  }

  static Future<WeftStores> _openOn(
    WeftDatabase db,
    SecretStore secrets, {
    required bool encryptOld,
    required bool mayStartOver,
    required List<Future<void> Function()> Function(Set<String> signIns)?
    finishErase,
    required Duration patience,
  }) async {
    // Before anything in it is read. A background start leaves that to the
    // app, which can say so when it does not work.
    if (db.eraseOwed && !encryptOld) throw const IndexEraseException();
    final settings = SettingsStore(db);
    // Asked before an erasing, which deletes what was set aside.
    final replaced = db.replacesSetAside;
    void decideScreenShield() {
      try {
        settings.decideScreenShield(replaced: replaced);
      } on Object catch (error) {
        // A full disk with an erasing still owed must not keep the app from
        // starting; it is what says that room is needed.
        if (!db.eraseOwed) rethrow;
        debugPrint('weft: screen shield: not decided: ${error.runtimeType}');
      }
    }

    // Before anything writes a setting. An erasing keeps what was decided.
    decideScreenShield();
    if (db.eraseOwed) {
      // Goes with the settings otherwise, and a keychain that never opens
      // again would never be started over.
      final failedOpens = settings.getJson(_failedOpens);
      try {
        await db.erase(
          onlyIfOwed: true,
          also: [
            ...finishErase?.call(db.eraseMarks) ??
                [() async => throw StateError('Matrix is not erased here')],
            () => secrets.eraseAll().timeout(patience),
          ],
        );
      } on IndexEraseException {
        // Still owed; the auth gate asks for it in place of a sign-in.
      }
      // Where there was no room for it before.
      decideScreenShield();
      if (failedOpens != null) {
        try {
          settings.setJson(_failedOpens, failedOpens);
        } on Object catch (error) {
          debugPrint('weft: keychain: count lost: ${error.runtimeType}');
        }
      }
    }

    // Secure storage prompts on some platforms; demo mode skips it entirely.
    //
    // Issued together rather than one after another. None of them depends on
    // another's answer, and the auth gate holds its splash on this future — so
    // awaited in a row they put nine channel round trips end to end in front
    // of the first frame of every cold start, for nine values the inbox does
    // not even use.
    //
    // What this buys is the round trips overlapping, not the keychain work: the
    // Android plugin posts every call to one worker `HandlerThread`, so the
    // decryptions still happen in a row on the far side. That also makes this
    // safe — the platform serialises, and the map it reads is synchronised.
    //
    // `Future.wait` rather than nine bare futures awaited in turn, because it
    // subscribes to all nine at once: a keychain that refuses then fails the
    // bootstrap exactly as it does today, instead of failing it once and
    // leaving eight unhandled errors behind it.
    //
    // A keychain that refuses says nothing about what it holds, so it does
    // not open the app on nine empty values. One damaged entry does: the
    // other eight are fine, and it can never be read again.
    final damaged = <String>{};
    Future<String?> read(String name) async {
      try {
        return await secrets.read(name);
      } on SecretDamaged {
        damaged.add(name);
        return null;
      }
    }

    List<String?> secretValues;
    var noService = false;
    try {
      secretValues = kNoMatrix
          ? List<String?>.filled(_secretNames.length, null)
          : await Future.wait<String?>(
              _secretNames.map(read),
            ).timeout(patience);
    } on TimeoutException {
      // Silence is not a refusal, and must never count towards starting the
      // keychain over.
      throw const IndexKeyUnavailableException();
    } on SecretsBusy {
      // Nor is a locked keyring or a file another program holds.
      throw const IndexKeyUnavailableException();
    } on SecretServiceMissing {
      // A Linux desktop without a keyring. Nothing on it would ever answer,
      // so the app works without what it would keep there. An encrypted
      // index did not get this far: it waits for its key.
      debugPrint('weft: keychain: no secret service; going on without one');
      noService = true;
      secretValues = List<String?>.filled(_secretNames.length, null);
    } on Object catch (error) {
      if (!mayStartOver) {
        debugPrint('weft: keychain: refused: ${error.runtimeType}');
        throw const IndexKeyUnavailableException();
      }
      if (_failedOpenIsFinal(settings)) {
        debugPrint('weft: keychain: does not open any more; starting it over');
        try {
          await secrets.startOver();
          settings.remove(_failedOpens);
        } on Object catch (error) {
          debugPrint('weft: keychain: not started over: ${error.runtimeType}');
        }
      }
      rethrow;
    }
    final lost = <String>{};
    if (noService) {
      // Kept in a keyring that is not running this time. They stay noted as
      // kept, and nothing passes them on as removed.
      lost.addAll(KeptSecrets(settings).names.intersection({..._secretNames}));
    } else if (!kNoMatrix) {
      settings.remove(_failedOpens);
      final kept = KeptSecrets(settings);
      final before = kept.names;
      for (final (i, name) in _secretNames.indexed) {
        if (secretValues[i]?.isNotEmpty ?? false) {
          kept.mark(name, kept: true);
        } else if (damaged.contains(name) || before.contains(name)) {
          lost.add(name);
          // The entry's name and nothing of its value.
          debugPrint(
            'weft: keychain: $name is lost '
            '(${damaged.contains(name) ? 'damaged' : 'missing'})',
          );
        }
      }
    }
    final [
      embeddingKey,
      transcriptionKey,
      haToken,
      paperlessKey,
      llmKey,
      calendarUrl,
      memoryBlob,
      sennitKey,
      sennitFreeKey,
    ] = secretValues;

    return WeftStores._(
      db: db,
      identity: IdentityStore(db),
      settings: settings,
      search: SearchStore(db),
      transcripts: TranscriptStore(db),
      retention: RetentionStore(db, settings),
      linkPreviews: LinkPreviewStore(db),
      syncState: SyncStateStore(db),
      secrets: secrets,
      embeddingApiKey: embeddingKey,
      transcriptionApiKey: transcriptionKey,
      homeAssistantToken: haToken,
      paperlessToken: paperlessKey,
      llmApiKey: llmKey,
      sennitAiKey: sennitKey,
      sennitAiFreeKey: sennitFreeKey,
      calendarIcsUrl: calendarUrl,
      personMemory: memoryBlob,
      lostSecrets: lost,
    );
  }

  /// What [open] reads, in the order it takes the answers apart.
  static const List<String> _secretNames = [
    SecretStore.embeddingApiKey,
    SecretStore.transcriptionApiKey,
    SecretStore.homeAssistantToken,
    SecretStore.paperlessToken,
    SecretStore.llmApiKey,
    SecretStore.calendarIcsUrl,
    SecretStore.personMemory,
    SecretStore.sennitAiKey,
    SecretStore.sennitAiFreeKey,
  ];

  /// Since when, and how often, the keychain has refused to open.
  static const String _failedOpens = 'secrets.failed_opens';

  /// Notes a keychain that did not open, and says whether that is for good.
  ///
  /// Most refusals pass — a busy Keystore, a locked phone — and starting the
  /// keychain over on the first one threw everything in it away. One that
  /// has refused several starts over [_finalAfter] will not come back, and
  /// waiting longer would only keep the user out of the app.
  static bool _failedOpenIsFinal(SettingsStore settings) {
    final now = DateTime.now().toUtc();
    final before = settings.getJson(_failedOpens);
    final first = DateTime.tryParse('${before?['first']}') ?? now;
    final count = ((before?['count'] as num?)?.toInt() ?? 0) + 1;
    settings.setJson(_failedOpens, {
      'first': first.toIso8601String(),
      'count': count,
    });
    return count >= 3 && now.difference(first) >= _finalAfter;
  }

  static const Duration _finalAfter = Duration(minutes: 10);

  Future<void> _write(String name, String? value) async {
    await secrets.write(name, value);
    _settled(name, value);
  }

  void _settled(String name, String? value) {
    KeptSecrets(settings).mark(name, kept: value?.isNotEmpty ?? false);
    lostSecrets.remove(name);
  }

  Future<void> setEmbeddingApiKey(String? value) async {
    embeddingApiKey = value;
    await _write(SecretStore.embeddingApiKey, value);
  }

  Future<void> setTranscriptionApiKey(String? value) async {
    transcriptionApiKey = value;
    await _write(SecretStore.transcriptionApiKey, value);
  }

  Future<void> setHomeAssistantToken(String? value) async {
    homeAssistantToken = value;
    await _write(SecretStore.homeAssistantToken, value);
  }

  Future<void> setPaperlessToken(String? value) async {
    paperlessToken = value;
    await _write(SecretStore.paperlessToken, value);
  }

  Future<void> setLlmApiKey(String? value) async {
    llmApiKey = value;
    await _write(SecretStore.llmApiKey, value);
  }

  Future<void> setSennitAiKey(String? value) async {
    sennitAiKey = value;
    await _write(SecretStore.sennitAiKey, value);
  }

  Future<void> setSennitAiFreeKey(String? value) async {
    sennitAiFreeKey = value;
    await _write(SecretStore.sennitAiFreeKey, value);
  }

  /// Stores the shared calendars' links, and throws when the keychain did
  /// not keep them. Written and read back before the running app uses them:
  /// links that only live in memory work until the next start and are gone
  /// then.
  Future<void> setCalendarIcsUrl(String? value) async {
    const name = SecretStore.calendarIcsUrl;
    await secrets.write(name, value);
    if ((await secrets.read(name) ?? '') != (value ?? '')) {
      throw StateError('The keychain did not keep the calendar links');
    }
    calendarIcsUrl = value;
    _settled(name, value);
  }

  /// The user has seen that the calendar links are lost and wants no more of
  /// it.
  void forgetLostCalendarLinks() => _settled(SecretStore.calendarIcsUrl, null);

  Future<void> setPersonMemory(String? value) async {
    personMemory = value;
    await _write(SecretStore.personMemory, value);
  }

  void dispose() => db.dispose();
}

/// How far encrypting an index from before encryption is, from 0 to 1; null
/// when that is not going on or is quick enough not to mention.
class IndexEncryptionProgress extends Notifier<double?> {
  @override
  double? build() => null;

  void report(double progress) => state = progress;
}

final indexEncryptionProgressProvider =
    NotifierProvider<IndexEncryptionProgress, double?>(
      IndexEncryptionProgress.new,
    );

/// An index that does not open has a screen of its own, which knows when
/// trying again makes sense.
Duration? _retryIndex(int count, Object error) => switch (error) {
  IndexKeyUnavailableException() || IndexUnreadableException() => null,
  _ => ProviderContainer.defaultRetry(count, error),
};

/// Opens the stores again after they did not, unless that is going on: an
/// attempt that waits for a slow key store has to be let finish.
void openStoresAgain(WidgetRef ref) {
  if (ref.read(storesBootstrapProvider).isLoading) return;
  ref.invalidate(storesBootstrapProvider);
}

/// The page with the log to send, for a start that got no further than the
/// index. Bound in `main.dart`.
final debugLogPageProvider = Provider<Widget Function()?>((ref) => null);

/// Moves an index that cannot be opened out of the way; opening the stores
/// again then starts a new one. A provider so a test needs no files.
final setIndexAsideProvider = Provider<Future<void> Function()>(
  (ref) => WeftDatabase.setAside,
);

/// Opened before the first frame that needs data; the auth gate waits on this
/// alongside the session, so everything below may read it synchronously.
final storesBootstrapProvider = FutureProvider<WeftStores>(retry: _retryIndex, (
  ref,
) async {
  final waited = Stopwatch();
  final stores = await WeftStores.open(
    directoryOverride: kDemoMode ? ':memory:' : null,
    encryptOld: true,
    mayStartOver: true,
    finishErase: (signIns) => finishLocalErase(ref, signIns),
    onProgress: (progress) {
      waited.start();
      // A short one is over before a screen about it could be read.
      if (waited.elapsed < const Duration(seconds: 2) || !ref.mounted) return;
      ref.read(indexEncryptionProgressProvider.notifier).report(progress);
    },
  );
  if (!ref.mounted) {
    // Nobody is left to close it later.
    stores.dispose();
    throw StateError('The stores are no longer wanted');
  }
  ref.onDispose(stores.dispose);
  // Before anything is drawn, so a fresh install has recorded its version
  // by the time it reaches the inbox; see [recordLaunchVersion]. Not while
  // an erasing is owed: it takes this along, and on the full disk that is
  // mostly the reason for it, the app would not start.
  if (!kNoMatrix && !stores.db.eraseOwed) {
    recordLaunchVersion(stores.settings, kSennitVersion);
    decideAdvancedStart(
      stores.settings,
      calendarLinks:
          stores.calendarLinksLost ||
          (stores.calendarIcsUrl ?? '').trim().isNotEmpty,
    );
    // Today counts as a day Sennit was used, for the rating prompt.
    ReviewPrompter(
      stores.settings,
      store: ReviewStore.current,
      version: kSennitVersion,
    ).recordActive();
  }
  return stores;
});

/// The stores once they have opened, however many attempts that takes. A
/// listener rather than `.future`, which throws with the first failed attempt
/// and leaves whoever waited for it off until the next start.
Future<WeftStores> storesOpened(Ref ref) {
  final opened = Completer<WeftStores>();
  final subscription = ref.listen(storesBootstrapProvider, (_, next) {
    if (next.value case final stores? when !next.isLoading) {
      if (!opened.isCompleted) opened.complete(stores);
    }
  }, fireImmediately: true);
  return opened.future.whenComplete(subscription.close);
}

/// Synchronous access, valid once the gate has passed.
final storesProvider = Provider<WeftStores>((ref) {
  final stores = ref.watch(storesBootstrapProvider).value;
  if (stores == null) {
    throw StateError('Stores read before bootstrap completed');
  }
  return stores;
});

/// The stores, or null when nobody has opened them yet.
///
/// Deliberately `on Object` rather than `on StateError`. [storesProvider]
/// throws a `StateError` the *first* time it is read before bootstrap; from
/// then on it is a provider in an error state, and Riverpod rethrows that
/// wrapped in a `ProviderException` to everyone after. Catching only the
/// unwrapped form means the first reader degrades quietly and the second gets a
/// red screen — which is exactly what a widget test pumping a chat view with no
/// database saw, from a card whose whole job was to decide not to draw.
///
/// Every privacy gate reads its settings through this, and every one of them
/// falls back to its `off` constant when the answer is null: until the database
/// is open nobody can say whether the user opted in, and the honest answer to
/// that is "they did not".
WeftStores? storesOrNull(Ref ref) {
  try {
    return ref.watch(storesProvider);
  } on Object catch (_) {
    return null;
  }
}

/// Bumped whenever settings change, so providers derived from them rebuild.
class SettingsRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final settingsRevisionProvider = NotifierProvider<SettingsRevision, int>(
  SettingsRevision.new,
);

/// What [read] finds in the stores, or null while they are not open. Watched:
/// a notifier that builds its state from it builds again once they are, and
/// when what is stored has changed since, as device sync does.
///
/// For every notifier that keeps a synced value and writes it back whole.
/// One that goes on with what it read first shows the old value until a
/// restart, and its next change overwrites the other device's.
T? watchStored<T>(Ref ref, T? Function(WeftStores stores) read) {
  final stores = storesOrNull(ref);
  if (stores == null) return null;
  return ref.watch(settingsRevisionProvider.select((_) => read(stores)));
}

/// [watchStored] for the JSON filed under [key] in the settings.
Map<String, Object?>? watchStoredJson(Ref ref, String key) {
  // By its text, which can be compared; the JSON read from it cannot.
  final stored = watchStored(ref, (stores) => stores.settings.getString(key));
  return stored == null ? null : storesOrNull(ref)?.settings.getJson(key);
}
