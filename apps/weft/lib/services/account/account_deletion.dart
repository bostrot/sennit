import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart'
    show ScreenShieldStart, WeftSettings;

import '../../app/session_providers.dart';
import '../../app/person_memory_providers.dart';
import '../../app/stores.dart';
import '../../features/bridges/bridges_screen.dart';
import '../attachments/media_shrinker.dart' show kOutgoingMediaFolder;
import '../notifications/client_lease.dart' show releaseHeadlessClient;

/// One bridge to sign out of before the account goes, and the network it
/// serves, for the sentence that says which one would not answer.
typedef BridgeSignOutTarget = ({String network, BridgeLoginBackend backend});

/// Deleting the account, in the order that leaves nothing running behind it.
///
/// Bridges first. A bridge keeps its remote session — the WhatsApp pairing,
/// the Signal device, the Telegram login — on the server, under the Matrix
/// account it relays for, and deactivating that account does not tell it to
/// stop: it would go on receiving someone's messages for a user who no longer
/// exists. Signing out through the bridge is what ends those sessions.
///
/// Then the account, which is the step that cannot be undone. Then this
/// device, which is the step that has no reason to wait: once the account is
/// gone, nothing stored here can be used for anything but reading it.
///
/// Every dependency is a function so a test can run the whole sequence
/// against fakes, and so the order is the one thing this class decides.
class AccountDeletion {
  AccountDeletion({
    required Future<List<BridgeSignOutTarget>> Function() bridges,
    required Future<void> Function(AccountReauth reauth) deactivate,
    required Future<void> Function() wipe,
  }) : _bridges = bridges,
       _deactivate = deactivate,
       _wipe = wipe;

  final Future<List<BridgeSignOutTarget>> Function() _bridges;
  final Future<void> Function(AccountReauth reauth) _deactivate;
  final Future<void> Function() _wipe;

  /// Signs out of every login on every bridge this account uses.
  ///
  /// Returns the networks that could not be signed out — a bridge that did
  /// not answer, or refused — so the person can decide whether to delete
  /// anyway. Every bridge is tried; one failing does not stop the rest.
  Future<BridgeSignOutReport> signOutBridges() async {
    final failed = <String>[];
    var signedOut = 0;
    for (final (:network, :backend) in await _bridges()) {
      try {
        final whoami = await backend.whoami();
        for (final login in whoami.logins) {
          await backend.logout(login.id);
          signedOut++;
        }
      } on Object {
        if (!failed.contains(network)) failed.add(network);
      } finally {
        backend.dispose();
      }
    }
    return BridgeSignOutReport(signedOut: signedOut, failed: failed);
  }

  /// Deactivates the account, then clears this device.
  ///
  /// Throws what the deactivation throws — [AccountDeactivationCancelled]
  /// when the person backed out of re-authenticating — and clears nothing
  /// then: until the server has said yes, the account is still theirs and so
  /// is everything on this device.
  Future<void> deleteAccount(AccountReauth reauth) async {
    await _deactivate(reauth);
    await _wipe();
  }
}

/// What signing out of the bridges came to.
class BridgeSignOutReport {
  const BridgeSignOutReport({required this.signedOut, required this.failed});

  /// Logins signed out, across every bridge.
  final int signedOut;

  /// Networks that could not be signed out, by name.
  final List<String> failed;
}

/// The bridges worth signing out of: the ones this account is visibly using.
///
/// Detection from joined rooms, the provisioning APIs the server publishes,
/// and any bridge added by hand. Not the bot probe the Bridges screen runs:
/// that finds bots this account has never talked to, and asking each of them
/// who is signed in would open a chat with every bridge on the server only to
/// learn the answer is nobody.
Future<List<BridgeSignOutTarget>> bridgeSignOutTargets(Ref ref) async {
  final factory = ref.read(bridgeBackendFactoryProvider);
  final endpoints = {
    for (final MapEntry(:key, :value) in (await ref.read(
      bridgeEndpointsProvider.future,
    )).entries)
      ChatNetwork.fromBridgeProtocol(key): value,
  };
  final detected = ref.read(detectedBridgesProvider);
  final networks = {
    ...{for (final network in endpoints.keys) network: null},
    for (final bridge in detected)
      if (bridge.botUserId != null) bridge.network: bridge.botUserId,
  };
  final targets = <BridgeSignOutTarget>[];
  for (final MapEntry(key: network, value: botUserId) in networks.entries) {
    final backend = factory(
      network,
      botUserId: botUserId,
      provisioningUrl: endpoints[network],
    );
    if (backend != null) {
      targets.add((network: network.label, backend: backend));
    }
  }

  final client = ref.read(matrixSessionProvider).client;
  for (final bridge in configuredBridges(ref.read(storesProvider).settings)) {
    final url = Uri.tryParse(bridge.url);
    if (url == null || url.host.isEmpty) continue;
    targets.add((
      network: ChatNetwork.fromId(bridge.networkId).label,
      backend: BridgeProvisioningClient(
        baseUrl: url,
        accessToken: client.accessToken ?? '',
        userId: client.userID,
      ),
    ));
  }
  return targets;
}

/// How far erasing this device is.
enum LocalErase {
  /// Nothing to do.
  none,
  running,

  /// Something is left. Nobody may sign in until it is gone, so what is still
  /// to be erased can never be a new account's.
  owed,
}

class LocalEraseController extends Notifier<LocalErase> {
  @override
  LocalErase build() => LocalErase.none;

  bool get owed => state == LocalErase.owed;

  /// Everything Sennit keeps on this device for the account, gone — or
  /// [LocalErase.owed] when something could not be removed.
  ///
  /// The Matrix session first: its clear-out stops the sync, and with it the
  /// indexer that would otherwise write the next message into a database that
  /// was just emptied. It also signs the app out, which is what puts the
  /// welcome screen back. Then the downloaded attachments and notification
  /// avatars, and the attachments not sent yet,
  /// which makes room where the rest needs some, the credentials and
  /// the notes about people in the platform keychain, and Sennit's own
  /// database, emptied in place — settings, the merge graph, the search index.
  ///
  /// Downloaded on-device AI models stay. They are the same files for
  /// everyone, hold nothing about the account, and are gigabytes to fetch
  /// again.
  Future<void> erase() async {
    if (state == LocalErase.running) return;
    final stores = ref.read(storesProvider);
    // Once noted, only while it is: another window may have finished it, and
    // somebody may have signed in since.
    await _erase(stores, onlyIfOwed: _noted || stores.db.eraseOwed);
  }

  /// Whether what is owed was noted on disk, where other windows see it.
  bool _noted = false;

  Future<void> _erase(WeftStores stores, {required bool onlyIfOwed}) async {
    state = LocalErase.running;
    final session = ref.read(matrixSessionProvider);
    var after = LocalErase.owed;
    var found = false;
    // Nothing about the account, and whoever signs in next on this device
    // used Sennit before: screenshots stay blocked if they were.
    final shielded = stores.settings.screenShieldOn;
    try {
      String? signIn;
      if (!onlyIfOwed) {
        try {
          signIn = await session.prepareErase();
        } on Object catch (error) {
          debugPrint('weft: no name for the sign-in: ${error.runtimeType}');
        }
      }
      await stores.db.erase(
        onlyIfOwed: onlyIfOwed,
        mark: signIn,
        also: [
          () async {
            found = true;
            await session.clearLocalData(
              onlyOf: onlyIfOwed ? stores.db.eraseMarks : null,
            );
          },
          _deleteUnreadable,
          _deleteDownloads,
          () async => _forget(stores),
          // On Windows and Linux, where another program can hold the store, it
          // is done as soon as that is over, before anything new is written;
          // until then nothing in it reads as there. Elsewhere one that never
          // answers must not keep the person waiting for good.
          () => stores.secrets.eraseAll().timeout(patience),
        ],
      );
      // Another window has done it; here the account is still in memory.
      if (!found) await session.forgetRemoved();
      after = LocalErase.none;
      _noted = false;
    } on Object catch (error) {
      _noted = _noted || stores.db.eraseOwed;
      debugPrint('weft: erasing this device: $error');
    } finally {
      // The settings are emptied also when something else could not be.
      if (found) _keepShield(stores, shielded);
      if (ref.mounted) {
        state = after;
        ref.read(settingsRevisionProvider.notifier).bump();
      }
    }
  }

  void _keepShield(WeftStores stores, bool shielded) {
    try {
      stores.settings.setBool(
        WeftSettings.screenShieldDefault,
        value: shielded,
      );
    } on Object catch (error) {
      debugPrint('weft: screen shield: not kept: ${error.runtimeType}');
    }
  }

  /// How long the keychain may take, as at the start.
  @visibleForTesting
  Duration patience = const Duration(seconds: 20);

  void _forget(WeftStores stores) {
    stores
      ..embeddingApiKey = null
      ..transcriptionApiKey = null
      ..homeAssistantToken = null
      ..paperlessToken = null
      ..llmApiKey = null
      ..sennitAiKey = null
      ..sennitAiFreeKey = null
      ..calendarIcsUrl = null
      ..personMemory = null;
    // The notes about people are in the keychain; this drops the copy the
    // running app holds.
    ref.invalidate(personMemoryProvider);
  }
}

final localEraseProvider = NotifierProvider<LocalEraseController, LocalErase>(
  LocalEraseController.new,
);

/// See [LocalEraseController.erase].
Future<void> wipeLocalData(Ref ref) =>
    ref.read(localEraseProvider.notifier).erase();

/// What the start of the app does besides the index and the secrets to finish
/// an erasing that an earlier one left: before the session opens, and only to
/// the sign-ins in [marks].
List<Future<void> Function()> finishLocalErase(Ref ref, Set<String> marks) => [
  () async {
    await releaseHeadlessClient();
    await ref.read(matrixSessionProvider).clearLocalData(onlyOf: marks);
  },
  _deleteDownloads,
];

/// Completes once nothing is owed any more, for the session to wait for: it
/// would sign in the account that is to go.
Future<void> localEraseFinished(Ref ref) {
  final done = Completer<void>();
  void look() {
    if (done.isCompleted || ref.read(localEraseProvider) != LocalErase.none) {
      return;
    }
    if (!ref.read(storesProvider).db.eraseOwed) done.complete();
  }

  final erase = ref.listen(localEraseProvider, (_, _) => look());
  // Another window of the app may finish it.
  final timer = Timer.periodic(const Duration(seconds: 1), (_) => look());
  ref.onDispose(timer.cancel);
  look();
  return done.future.whenComplete(() {
    timer.cancel();
    erase.close();
  });
}

/// The Matrix databases nobody could open. Only right when it is asked for:
/// later nobody can say whose they are. They go by themselves after a month.
Future<void> _deleteUnreadable() async {
  try {
    final support = await getApplicationSupportDirectory();
    await deleteUnreadableMatrixDatabases(
      p.join(support.path, 'matrix', 'weft.sqlite'),
    );
  } on Object {
    // Best effort: a file held open by the platform.
  }
}

Future<void> _deleteDownloads() async {
  try {
    final support = await getApplicationSupportDirectory();
    final cache = await getApplicationCacheDirectory();
    for (final directory in [
      Directory(p.join(support.path, 'media')),
      Directory(p.join(support.path, kOutgoingMediaFolder)),
      // What the system was sending.
      Directory(p.join(support.path, 'uploads')),
      Directory(p.join(support.path, kOutgoingMediaFolder)),
      // What the system was sending.
      Directory(p.join(support.path, 'uploads')),
      Directory(p.join(cache.path, 'notification-avatars')),
    ]) {
      if (directory.existsSync()) await directory.delete(recursive: true);
    }
  } on Object {
    // Best effort: a file held open by the platform.
  }
}

/// The deletion as the app runs it: the live session, the live bridges, this
/// device's stores.
final accountDeletionProvider = Provider<AccountDeletion>((ref) {
  return AccountDeletion(
    bridges: () => bridgeSignOutTargets(ref),
    deactivate: (reauth) async {
      final session = ref.read(matrixSessionProvider);
      final client = session.client;
      final userId = client.userID;
      if (userId == null) throw StateError('No account is signed in');
      final page = (await session.signedInOAuthServer())?.accountManagementUrl(
        AccountManagementAction.accountDeactivate,
      );
      if (page != null) {
        return deactivateOnAccountPage(client, page: page, reauth: reauth);
      }
      return deactivateAccount(client, userId: userId, reauth: reauth);
    },
    wipe: () => wipeLocalData(ref),
  );
});

/// Takes the account off this device without touching it on its server, for
/// somebody who asked for that: after the server ended its session, to sign in
/// to another one.
final forgetAccountProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => wipeLocalData(ref),
);

/// The signed-in account's Matrix ID, or null when there is none.
final ownUserIdProvider = Provider<String?>((ref) {
  if (kDemoMode) return '@you:example.org';
  ref.watch(sessionStateProvider);
  try {
    return ref.read(matrixSessionProvider).client.userID;
  } on Object {
    return null;
  }
});
