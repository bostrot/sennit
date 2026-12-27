/// Getting pictures and files back from the messenger they came from, when the
/// homeserver no longer has them.
///
/// The homeserver deletes old files, the messenger often still has them. The
/// bridge can ask it — for Signal and WhatsApp that is the user's own phone —
/// and answers with a new address. Nothing is sent to the chat and no message
/// changes. A server whose bridges cannot do this only gets a plain line that
/// the file is gone.
library;

import 'dart:async';
import 'dart:collection';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/missing_media_source.dart';
import '../services/attachments/local_media_storage.dart';
import 'bridge_endpoints.dart';
import 'providers.dart';
import 'session_providers.dart';

/// Where getting one attachment back stands. No entry means that nothing is
/// known to be missing.
enum MediaRecoveryPhase {
  /// Finding out whether the server really has no such file.
  checking,

  /// Gone from the server; the messenger can be asked.
  offered,
  loading,

  /// Back. The repository loads it from the new address.
  ready,

  /// Not asked for because of a limit; can be tried again later.
  later,

  /// The phone that has it did not answer.
  noAnswer,

  /// Asking did not work.
  failed,

  /// The messenger no longer has it either.
  gone,

  /// Gone from the server, with nobody to ask.
  unavailable;

  bool get busy => this == checking || this == loading;

  /// Whether a tap can (still) get it.
  bool get canLoad => switch (this) {
    offered || later || noAnswer || failed => true,
    checking || loading || ready || gone || unavailable => false,
  };
}

/// Networks where the user's own phone has to send the file again.
///
/// Asking costs battery and data there, and an iPhone shows a notification for
/// it, so only a tap does. The others keep files on their own servers.
@visibleForTesting
const Set<ChatNetwork> kPhoneKeepsMedia = {
  ChatNetwork.signal,
  ChatNetwork.whatsapp,
};

/// The way in to a bridge's API. A provider so tests can answer for it.
final mediaRecoveryClientProvider =
    Provider<BridgeProvisioningClient Function(Uri url)>((ref) {
      return (url) {
        final client = ref.read(matrixSessionProvider).client;
        return BridgeProvisioningClient(
          baseUrl: url,
          accessToken: client.accessToken ?? '',
          userId: client.userID,
        );
      };
    });

final mediaRecoveryProvider =
    NotifierProvider<MediaRecovery, Map<String, MediaRecoveryPhase>>(
      MediaRecovery.new,
    );

class MediaRecovery extends Notifier<Map<String, MediaRecoveryPhase>> {
  /// How many files are asked for at the same time.
  static const int maxAtOnce = 2;

  /// How long one file may take, waiting for the phone and for limits.
  static const Duration patience = Duration(minutes: 3);

  /// A limit that ends sooner than this is waited out.
  static const Duration _shortWait = Duration(seconds: 30);

  final _checks = <String, Future<void>>{};
  final _loads = <String, Future<void>>{};

  /// New addresses that stopped working, to tell the bridge.
  final _addresses = <String, String>{};

  /// Files asked for without a tap, so that this happens once.
  final _askedByItself = <String>{};
  final _supported = <ChatNetwork, bool>{};

  int _running = 0;
  final _queue = Queue<Completer<void>>();

  /// The key of [message] in the state.
  static String keyOf(WeftMessage message) =>
      '${message.roomId}/${message.eventId}';

  @override
  Map<String, MediaRecoveryPhase> build() {
    // Another account has other files.
    ref.watch(chatRepositoryProvider);
    _addresses.clear();
    _askedByItself.clear();
    _supported.clear();
    return const {};
  }

  MediaRecoveryPhase? phaseOf(WeftMessage message) => state[keyOf(message)];

  void _set(String key, MediaRecoveryPhase? phase) {
    if (!ref.mounted || state[key] == phase) return;
    final next = {...state};
    phase == null ? next.remove(key) : next[key] = phase;
    state = next;
  }

  /// Finds out why [message]'s attachment did not load.
  ///
  /// Leaves no state when the file is on the server after all: then it was an
  /// ordinary failure.
  Future<void> check(WeftMessage message) {
    final key = keyOf(message);
    final phase = state[key];
    // `ready` is looked at again, because new addresses expire too.
    if (phase != null && phase != MediaRecoveryPhase.ready) {
      return _checks[key] ?? Future.value();
    }
    return _checks[key] ??= _check(message, key).whenComplete(() {
      // Not returned: it is the future being completed here, which would then
      // wait for itself.
      unawaited(_checks.remove(key));
    });
  }

  Future<void> _check(WeftMessage message, String key) async {
    final repository = ref.read(chatRepositoryProvider);
    if (repository is! MissingMediaSource) return;
    final source = repository as MissingMediaSource;
    _set(key, MediaRecoveryPhase.checking);
    try {
      final found = await source.probeMedia(message.roomId, message.eventId);
      if (!ref.mounted) return;
      if (found != MediaAvailability.missing) return _set(key, null);
      if (!await _canAsk(message.network)) {
        return _set(key, MediaRecoveryPhase.unavailable);
      }
      _set(key, MediaRecoveryPhase.offered);
      if (ref.mounted &&
          !kPhoneKeepsMedia.contains(message.network) &&
          ref.read(mediaAutoDownloadProvider) &&
          _askedByItself.add(key)) {
        unawaited(load(message));
      }
    } on Object catch (error) {
      debugPrint('weft: could not check attachment: $error');
      _set(key, null);
    }
  }

  Future<Uri?> _endpoint(ChatNetwork network) async {
    if (network == ChatNetwork.unknown) return null;
    final endpoints = await ref.read(bridgeEndpointsProvider.future);
    for (final MapEntry(:key, :value) in endpoints.entries) {
      if (ChatNetwork.fromBridgeProtocol(key) == network) return value;
    }
    return null;
  }

  /// Whether [network] has a bridge that can get files back. A bridge that did
  /// not answer counts, and is asked again next time.
  Future<bool> _canAsk(ChatNetwork network) async {
    final known = _supported[network];
    if (known != null) return known;
    final url = await _endpoint(network);
    if (url == null || !ref.mounted) return false;
    final client = ref.read(mediaRecoveryClientProvider)(url);
    try {
      return _supported[network] = await client.supportsMediaRecovery();
    } on Object {
      return true;
    } finally {
      client.dispose();
    }
  }

  /// Asks the messenger for [message]'s attachment.
  Future<void> load(WeftMessage message) {
    final key = keyOf(message);
    return _loads[key] ??= _load(message, key).whenComplete(() {
      // Not returned: it is the future being completed here, which would then
      // wait for itself.
      unawaited(_loads.remove(key));
    });
  }

  Future<void> _load(WeftMessage message, String key) async {
    _set(key, MediaRecoveryPhase.loading);
    if (_running >= maxAtOnce) {
      final turn = Completer<void>();
      _queue.add(turn);
      await turn.future;
    } else {
      _running++;
    }
    var phase = MediaRecoveryPhase.failed;
    try {
      if (ref.mounted) phase = await _ask(message, key);
    } on BridgeException catch (error) {
      debugPrint('weft: bridge refused to recover media: ${error.errorCode}');
      if (error.mediaRecoveryUnsupported || error.errorCode == 'M_NOT_FOUND') {
        phase = MediaRecoveryPhase.unavailable;
      }
    } on Object catch (error) {
      debugPrint('weft: could not recover media: $error');
    } finally {
      if (_queue.isEmpty) {
        _running--;
      } else {
        _queue.removeFirst().complete();
      }
    }
    _set(key, phase);
  }

  Future<MediaRecoveryPhase> _ask(WeftMessage message, String key) async {
    final source = ref.read(chatRepositoryProvider) as MissingMediaSource;
    final url = await _endpoint(message.network);
    if (url == null) return MediaRecoveryPhase.unavailable;
    if (!ref.mounted) return MediaRecoveryPhase.failed;
    final client = ref.read(mediaRecoveryClientProvider)(url);
    final watch = clock.stopwatch()..start();
    var tries = 0;
    try {
      while (true) {
        final answer = await client.recoverMedia(
          message.eventId,
          failedUrl: _addresses[key],
        );
        switch (answer.status) {
          case MediaRecoveryStatus.gone:
            return MediaRecoveryPhase.gone;
          case MediaRecoveryStatus.noAnswer:
            return MediaRecoveryPhase.noAnswer;
          case MediaRecoveryStatus.ready:
            final address = answer.url!;
            // The bridge was told that this one does not work, and does not
            // know why either.
            if (address == _addresses[key] && tries > 0) {
              return MediaRecoveryPhase.failed;
            }
            final found = await source.useRecoveredMedia(
              message.roomId,
              message.eventId,
              address,
            );
            if (found == MediaAvailability.available) {
              _addresses[key] = address;
              return MediaRecoveryPhase.ready;
            }
            // Once more, so that the bridge can say what went wrong.
            if (++tries > 2) return MediaRecoveryPhase.failed;
            _addresses[key] = address;
          case MediaRecoveryStatus.waiting || MediaRecoveryStatus.later:
            final waiting = answer.status == MediaRecoveryStatus.waiting;
            final wait = answer.retryAfter ?? const Duration(seconds: 2);
            if (wait > _shortWait || watch.elapsed + wait > patience) {
              return waiting
                  ? MediaRecoveryPhase.noAnswer
                  : MediaRecoveryPhase.later;
            }
            await Future<void>.delayed(
              wait < const Duration(seconds: 1)
                  ? const Duration(seconds: 1)
                  : wait,
            );
        }
      }
    } finally {
      client.dispose();
    }
  }

  /// Gets [message]'s attachment back if it is missing, for a file the user
  /// just opened. True when it can be loaded now.
  Future<bool> recover(WeftMessage message) async {
    await check(message);
    final phase = phaseOf(message);
    if (phase == null) return false;
    if (phase.canLoad || phase == MediaRecoveryPhase.loading) {
      await load(message);
    }
    return phaseOf(message) == MediaRecoveryPhase.ready;
  }

  /// Runs [stage], and once more when the file was missing and came back.
  Future<T> staged<T>(WeftMessage message, Future<T> Function() stage) async {
    try {
      return await stage();
    } on Object {
      if (!await recover(message)) rethrow;
      return stage();
    }
  }
}
