import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart' show weftAvatarImageOverride;
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../data/demo_account.dart';
import '../data/own_presence.dart';
import '../data/remote_chat_repository.dart';
import '../features/components/qr_scanner.dart';
import '../services/account/account_deletion.dart' show localEraseFinished;
import '../services/notifications/client_lease.dart';
import '../services/now/now_web.dart';
import '../services/web/phone_connection.dart';
import '../services/web/phone_connection_errors.dart';
import '../services/web/remote_media_image.dart';
import 'matrix_database_keys.dart';
import 'recovery_keys.dart';
import 'stores.dart';

/// Runs the app on in-memory fixtures instead of a homeserver.
///
///     flutter run --dart-define=WEFT_DEMO=true
///
/// Useful for UI work, screenshots and golden tests without credentials.
const bool kDemoMode = bool.fromEnvironment('WEFT_DEMO');

/// Sennit Web: this build runs in a browser and gets everything from a phone.
/// It has no Matrix session, no keychain and no database of its own.
const bool kRemoteClient = kIsWeb && !kDemoMode;

/// Whether there is no Matrix session in this process — demo mode or Sennit
/// Web. The guards that keep platform services from touching a session that
/// does not exist read this.
const bool kNoMatrix = kDemoMode || kRemoteClient;

/// The browser's connection to its phone, made once. Fails with a
/// `PhoneConnectionException` the connect screen explains.
/// A browser that is not paired, or whose phone is off, is told so on the
/// connect screen at once; retrying behind the splash would only hide that.
Duration? _retryUnlessPhone(int count, Object error) =>
    error is PhoneConnectionException
    ? null
    : ProviderContainer.defaultRetry(count, error);

/// How [remoteRepositoryProvider] gets to the phone. Replaced in tests.
final phoneConnectorProvider =
    Provider<Future<RemoteChatRepository> Function()>((_) => connectToPhone);

final remoteRepositoryProvider = FutureProvider<RemoteChatRepository>(
  retry: _retryUnlessPhone,
  (ref) async {
    final repository = await ref.read(phoneConnectorProvider)();
    if (!ref.mounted) {
      // Another try has begun meanwhile, and nobody waits for this one.
      unawaited(repository.dispose());
      return repository;
    }
    ref.onDispose(() => unawaited(repository.dispose()));
    // Pictures come through the phone, which holds the homeserver credentials.
    weftAvatarImageOverride = (url) =>
        RemoteMediaImage(url, repository.fetchMedia);
    // The phone's preferences land in this tab's in-memory settings, so the
    // screens read them exactly as they would on the phone.
    final stores = await ref.read(storesBootstrapProvider.future);
    if (!ref.mounted) return repository;
    // And what is answered here on the start tab goes back to the phone.
    final answers = NowAnswerMirror(stores.settings, repository.saveNowAnswers);
    void apply(Map<String, String?> changes) {
      answers.take(changes);
      for (final MapEntry(:key, :value) in changes.entries) {
        if (value == null) {
          stores.settings.remove(key);
        } else {
          stores.settings.setString(key, value);
        }
      }
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    final all = repository.takePendingSettings();
    answers.start(all);
    apply(all);
    ref.listen(settingsRevisionProvider, (_, _) => unawaited(answers.push()));
    final settingsSub = repository.settingsChanges.listen(apply);
    ref.onDispose(() => unawaited(settingsSub.cancel()));
    // When the phone goes away — the app closed, the network changed — start
    // over: the connect screen shows while this retries.
    unawaited(repository.done.then((_) => ref.invalidateSelf()));
    return repository;
  },
);

final matrixSessionProvider = Provider<WeftMatrixSession>((ref) {
  // The clientName stays 'Weft' — it keys the session database, and a
  // rename there is a logout. The device name is what other clients list.
  final session = WeftMatrixSession(
    deviceDisplayName: 'Sennit',
    canScanQr: ref.read(qrScannerProvider).available,
    databaseKeys: KeychainMatrixDatabaseKeys(),
    recoveryKeys: KeychainRecoveryKeys(),
  );
  ref.onDispose(session.dispose);
  return session;
});

/// This user's own presence, following the app in and out of the background
/// and the "Share online status" switch.
///
/// A desktop window hidden or minimised for a minute counts as away; a phone
/// is away as soon as Sennit leaves the screen.
final ownPresenceProvider = Provider<OwnPresence>((ref) {
  final session = ref.watch(matrixSessionProvider);
  final desktop = switch (defaultTargetPlatform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };
  final presence = OwnPresence(
    announce: session.announcePresence,
    share: () =>
        ref
            .read(storesBootstrapProvider)
            .value
            ?.settings
            .getBool(WeftSettings.sharePresence, fallback: true) ??
        true,
    awayAfter: desktop ? const Duration(minutes: 1) : Duration.zero,
    initialState: WidgetsBinding.instance.lifecycleState,
  );
  ref.listen(settingsRevisionProvider, (_, _) => presence.refresh());
  // Until the stores open the switch reads as on, its default.
  ref.listen(storesBootstrapProvider, (_, _) => presence.refresh());
  ref.onDispose(presence.dispose);
  return presence;
});

/// Completes once no other window of Sennit is open; replaced in tests.
final onlyWindowProvider = Provider<Future<void> Function()>(
  (_) => waitUntilOnlyWindow,
);

/// Creates the client and restores a stored session. The app waits on this once
/// at startup; everything downstream reads [sessionStateProvider].
final sessionBootstrapProvider = FutureProvider<WeftSessionState>(
  retry: _retryUnlessPhone,
  (ref) async {
    if (kDemoMode) return WeftSessionState.ready;
    if (kRemoteClient) {
      await ref.watch(remoteRepositoryProvider.future);
      return WeftSessionState.ready;
    }
    // The stores first. Restoring the session is local and quick, and the
    // moment it reports a login, providers above the auth gate — the call
    // service under the overlay that wraps every screen — read the stores
    // synchronously. Opening them is several keystore round trips on one
    // platform thread and can take longer; a read in that gap left the reader
    // failed for the rest of the run, and the app a grey screen. Both are
    // local, so waiting here costs nothing a network could hold up.
    // Only when something has started opening them — in the app, the root
    // widget has by its first frame. A build with no stores at all (a widget
    // test) must not have this start a real keychain open it never finishes.
    if (ref.exists(storesBootstrapProvider) && !_storesOpen(ref)) {
      // A failure is the auth gate's to show, and no reason to go on: a
      // session that begins without the stores starts notifications, sync and
      // everything else that reads them, once, for nothing.
      await storesOpened(ref);
    }
    // Nor before an account that is to go is gone: this would sign it in.
    if (_storesOpen(ref) && ref.read(storesProvider).db.eraseOwed) {
      await localEraseFinished(ref);
    }
    final session = ref.watch(matrixSessionProvider);
    // Before the first sync, which would otherwise mark the user online.
    ref.read(ownPresenceProvider).start();
    // Never beside another window's: see [waitUntilOnlyWindow]. That one keeps
    // the claim below until it is gone.
    await ref.read(onlyWindowProvider)();
    // This window was closed meanwhile. Nobody reads the answer.
    if (!ref.mounted) return WeftSessionState.loggedOut;
    // Claimed first, so a poke arriving now does not boot a client of its
    // own; then any headless one already open closes before this one opens.
    // See [kAppClientPortName].
    final lease = claimAppClient();
    ref.onDispose(lease.close);
    await releaseHeadlessClient();
    return session.initialize();
  },
);

/// Whether the stores can be read now: opened, or handed in by a test.
bool _storesOpen(Ref ref) {
  try {
    ref.read(storesProvider);
    return true;
  } on Object {
    return false;
  }
}

/// True while this run's first sync is still on its way.
///
/// The inbox draws from the local database the moment the session restores,
/// which bought the startup its speed at the price of a silence: for the first
/// seconds the screen is last run's state, with nothing saying newer news is
/// coming. This is the sentence that fills the silence, and it ends itself —
/// once the first sync lands, updates stream in live and there is nothing left
/// to announce.
///
/// Yields nothing until the bootstrap resolves, so a build with no session —
/// tests, demo mode — settles on false without ever showing the label.
final catchingUpProvider = StreamProvider<bool>((ref) async* {
  if (!kNoMatrix) {
    try {
      await ref.watch(sessionBootstrapProvider.future);
      final client = ref.read(matrixSessionProvider).client;
      final firstSync = client.firstSyncReceived;
      if (firstSync != null) {
        yield true;
        try {
          await firstSync;
        } on Object {
          // The first round failed — offline, or a server mid-restart. The
          // SDK's loop retries on its own; the label comes down with whichever
          // sync eventually lands, because "Updating…" over an inbox that is
          // not updating is worse than no label at all.
          await client.onSync.stream.first;
        }
      }
    } on Object {
      // No session to catch up: logged out, or a build without one.
    }
  }
  yield false;
});

/// This account's other logins, for the devices screen.
///
/// Built lazily, and deliberately not guarded against an uninitialised session:
/// reading it before login is a programming error, and the screen that reads it
/// reports the failure it gets rather than rendering an empty list that would
/// read as "you have no other devices".
///
/// [kDemoMode] is not that case and is why the branch is here. Demo mode never
/// calls `initialize()`, so `session.client` throws — and the screen's honest
/// report of that was a red `ProviderException` where Settings ▸ Devices should
/// be. Every other seam in demo mode is already a fixture; this one is now too.
/// The unguarded real path is unchanged.
final deviceManagerProvider = Provider<DeviceManager>((ref) {
  if (kDemoMode) return DemoDeviceManager();
  return MatrixDeviceManager(ref.watch(matrixSessionProvider).client);
});

/// Cross-signing, the online key backup and the recovery key behind them.
///
/// Same shape and same reasoning as [deviceManagerProvider]: an interface so
/// the security screen can be built against a fake, unguarded so reading it
/// before login fails loudly instead of reporting a healthy empty account, and
/// a fixture in demo mode so Settings ▸ Encryption is a screen rather than a
/// stack trace.
final keyBackupProvider = Provider<KeyBackup>((ref) {
  if (kDemoMode) return DemoKeyBackup();
  final session = ref.watch(matrixSessionProvider);
  return MatrixKeyBackup(session.client, account: session.accountEncryption);
});

/// Live session state. Seeded from the bootstrap result so there is no gap
/// between "restored" and "first state event".
final sessionStateProvider = StreamProvider<WeftSessionState>(
  retry: _retryUnlessPhone,
  (ref) async* {
    if (kDemoMode) {
      yield WeftSessionState.ready;
      return;
    }
    if (kRemoteClient) {
      yield await ref.watch(sessionBootstrapProvider.future);
      return;
    }

    final session = ref.watch(matrixSessionProvider);
    yield await ref.watch(sessionBootstrapProvider.future);
    yield* session.states;
  },
);

/// The access token as the SDK refreshes it; see
/// [WeftMatrixSession.accessTokens].
final accessTokenProvider = StreamProvider<String?>((ref) {
  if (kNoMatrix) return const Stream.empty();
  return ref.watch(matrixSessionProvider).accessTokens;
});

/// Whether the client holds a usable login right now.
///
/// For providers that build something on top of the signed-in client — the
/// call layer is one. They must watch this, not read `session.isInitialized`:
/// that field turns true when the SDK's `Client` is constructed, which is
/// before a stored login has been restored, and Riverpod never recomputes a
/// provider because a field changed on an object it already returned. A
/// provider that looked once in that window stayed null for the whole run.
///
/// A bool rather than the state itself so that moving between two signed-in
/// states (verifying this device, say) does not rebuild — and so tear down —
/// whatever was built on it.
final sessionSignedInProvider = Provider<bool>((ref) {
  return switch (ref.watch(sessionStateProvider).value) {
    WeftSessionState.unverified || WeftSessionState.ready => true,
    null ||
    WeftSessionState.loggedOut ||
    WeftSessionState.connecting ||
    WeftSessionState.softLoggedOut => false,
  };
});

/// Whether going from [before] to [now] is when what runs for a signed-in
/// account has to start: notifications, device sync, listening for a
/// confirmation from another device.
///
/// An unverified session counts. Waiting for `ready` left the whole first run
/// of a new device without all of it. Being confirmed later starts nothing
/// twice.
bool sessionBegins(WeftSessionState? before, WeftSessionState? now) =>
    switch (now) {
      WeftSessionState.unverified => before != WeftSessionState.ready,
      WeftSessionState.ready => before != WeftSessionState.unverified,
      _ => false,
    };

/// Whether the steps after sign-in — verifying this device and first-start
/// setup — are behind the user and the inbox is on screen.
///
/// Set by the auth gate, which owns that sequence. Anything that wants to ask
/// the user something of its own after sign-in waits for this, so that it
/// does not pop up over a step the user is still in the middle of: the
/// notification prompt did, over the verification screen.
final signInStepsDoneProvider = NotifierProvider<SignInStepsDone, bool>(
  SignInStepsDone.new,
);

class SignInStepsDone extends Notifier<bool> {
  @override
  bool build() => false;

  // A method rather than a setter: the gate reports where it is, it does not
  // hold a value of its own.
  // ignore: use_setters_to_change_properties
  void report({required bool done}) => state = done;
}

/// Resolves once [signInStepsDoneProvider] is true — at once if it already is.
Future<void> untilSignInStepsDone(WidgetRef ref) {
  if (ref.read(signInStepsDoneProvider)) return Future.value();
  final done = Completer<void>();
  late final ProviderSubscription<bool> subscription;
  subscription = ref.listenManual(signInStepsDoneProvider, (_, isDone) {
    if (!isDone || done.isCompleted) return;
    done.complete();
    subscription.close();
  });
  return done.future;
}
