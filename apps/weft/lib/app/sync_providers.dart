import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import '../data/matrix_chat_repository.dart';
import '../services/sync/matrix_sync_channel.dart';
import '../services/sync/store_sync_local.dart';
import 'draft_providers.dart';
import 'providers.dart';
import 'session_providers.dart';
import 'stores.dart';

/// Whether this device takes part in device sync.
final deviceSyncEnabledProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  return storesOrNull(ref)?.settings.getBool(WeftSettings.syncEnabled) ?? false;
});

/// Whether the account's other devices share their settings, as far as this
/// device has heard. Says nothing about whether it can open them.
final settingsSharedProvider = StreamProvider<bool>((ref) async* {
  if (kNoMatrix || !ref.watch(sessionSignedInProvider)) {
    yield false;
    return;
  }
  final client = ref.watch(matrixSessionProvider).client;
  final channel = MatrixSyncChannel(client);
  bool shared() => channel.read(kSyncEventType)?.isNotEmpty ?? false;
  await client.accountDataLoading;
  yield shared();
  yield* channel.changes.map((_) => shared());
});

/// Whether to ask if this device should have the settings the others share:
/// once, and never where sync is on or was on before.
final settingsOfferProvider = Provider<bool>((ref) {
  if (kDemoMode || kIsWeb) return false;
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings != null &&
      settings.getString(WeftSettings.syncEnabled) == null &&
      settings.getString(WeftSettings.syncDeviceId) == null &&
      !settings.getBool(WeftSettings.syncOfferClosed) &&
      (ref.watch(settingsSharedProvider).value ?? false);
});

/// How the last round went, and when. Null before the first round.
typedef DeviceSyncStatus = ({SyncOutcome outcome, DateTime at});

class DeviceSyncStatusNotifier extends Notifier<DeviceSyncStatus?> {
  @override
  DeviceSyncStatus? build() => null;

  void report(SyncOutcome outcome) =>
      state = (outcome: outcome, at: DateTime.now());
}

final deviceSyncStatusProvider =
    NotifierProvider<DeviceSyncStatusNotifier, DeviceSyncStatus?>(
      DeviceSyncStatusNotifier.new,
    );

/// Runs device sync while it is on: once at start, when another device
/// replaces the shared document, shortly after a setting or a draft changes
/// here, and once a minute for the edits nothing announces — a merge, a send
/// network.
///
/// Null while sync is off. `main` holds a listener on this once the session is
/// ready, which is what keeps it — and its timers — alive.
final deviceSyncRunnerProvider = Provider<DeviceSyncRunner?>((ref) {
  if (!ref.watch(deviceSyncEnabledProvider)) return null;
  final stores = ref.watch(storesProvider);
  final client = ref.watch(matrixSessionProvider).client;
  final channel = MatrixSyncChannel(client);
  final local = StoreSyncLocal(
    stores,
    onSettingsChanged: () => ref.read(settingsRevisionProvider.notifier).bump(),
    onMergesChanged: () {
      final repository = ref.read(chatRepositoryProvider);
      if (repository is MatrixChatRepository) {
        repository.reloadSyncedPreferences();
      }
    },
    onDraftsChanged: () => ref.read(draftsProvider.notifier).reload(),
    chats: () => ref.read(chatsProvider).value ?? const [],
  );
  final runner = DeviceSyncRunner(
    DeviceSync(
      channel: channel,
      local: local,
      deviceId: _deviceId(stores.settings),
    ),
    report: (outcome) =>
        ref.read(deviceSyncStatusProvider.notifier).report(outcome),
    onCaughtUp: () => ref.read(settingsCurrentProvider.notifier).caughtUp(),
  );
  runner.start(channel.changes);
  final heard = client.onSync.stream.listen((_) => runner.heardFromServer());
  ref.onDispose(heard.cancel);
  // A setting written here — including by sync itself, which is harmless: the
  // round finds nothing new — is shared a few seconds later.
  ref.listen(settingsRevisionProvider, (_, _) => runner.soon());
  // So is a draft, once the chat it was typed in is left.
  ref.listen(draftsProvider, (_, _) => runner.soon());
  // The key to the shared copy came from the other device.
  final arrivals = ref
      .watch(matrixSessionProvider)
      .unlock
      ?.arrivals
      .listen((_) => unawaited(runner.now()));
  ref.onDispose(() => arrivals?.cancel());
  ref.onDispose(runner.dispose);
  return runner;
});

String _deviceId(SettingsStore settings) {
  final existing = settings.getString(WeftSettings.syncDeviceId);
  if (existing != null && existing.isNotEmpty) return existing;
  final rng = Random.secure();
  const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final id = String.fromCharCodes([
    for (var i = 0; i < 10; i++) alphabet.codeUnitAt(rng.nextInt(36)),
  ]);
  settings.setString(WeftSettings.syncDeviceId, id);
  return id;
}

/// Schedules [DeviceSync] rounds.
class DeviceSyncRunner {
  DeviceSyncRunner(this._sync, {required this.report, this.onCaughtUp});

  final DeviceSync _sync;
  final void Function(SyncOutcome) report;

  /// Called once, when this device has what the others shared before it
  /// started, or will not get it: see [heardFromServer].
  final void Function()? onCaughtUp;
  bool _heard = false;
  bool _caughtUp = false;
  StreamSubscription<void>? _changes;
  Timer? _periodic;
  Timer? _debounce;
  bool _disposed = false;

  void start(Stream<void> changes) {
    _changes = changes.listen((_) => soon());
    _periodic = Timer.periodic(const Duration(minutes: 1), (_) => now());
    unawaited(now());
  }

  /// The homeserver has said what is new. What the shared document held at
  /// the start may have been from the last run, so only a round from here on
  /// says that this device is up to date.
  void heardFromServer() {
    if (_heard) return;
    _heard = true;
    unawaited(now());
  }

  /// A round in a few seconds, folding a burst of edits into one upload.
  void soon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), now);
  }

  /// A round now. [replace] overwrites a shared document this device cannot
  /// open — only ever on the user's say-so. [repair] rewrites one whose parts
  /// do not fit together right away instead of after a grace period: what
  /// "Sync now" asks for, so the button always gets sync further.
  Future<SyncOutcome> now({bool replace = false, bool repair = false}) async {
    final current = _heard;
    final outcome = await _sync.run(replace: replace, repair: repair);
    if (_disposed) return outcome;
    report(outcome);
    if (current &&
        !_caughtUp &&
        outcome != SyncOutcome.failed &&
        outcome != SyncOutcome.waiting) {
      _caughtUp = true;
      onCaughtUp?.call();
    }
    return outcome;
  }

  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    _periodic?.cancel();
    _debounce?.cancel();
  }
}
