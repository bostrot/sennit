import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:matrix/matrix.dart' as sdk;

/// Where this device is with the account's secrets: the keys that open older
/// messages and the settings the account's devices share.
enum UnlockStanding {
  /// Nothing to wait for: the account has no such secrets, this device is not
  /// confirmed, or no confirmed device is there that could hand them over.
  nothing,

  /// This device is confirmed and does not hold all of them yet.
  missing,

  /// All of them are here.
  complete,
}

/// What [DeviceUnlock] needs of the account.
abstract interface class UnlockAccount {
  Future<UnlockStanding> standing();

  /// Asks the account's other confirmed devices for what is missing.
  Future<void> ask();

  /// Fetches the keys of messages on screen that cannot be read. False when
  /// some could not be asked for and it is worth trying again.
  Future<bool> openMessages();
}

/// Gets a confirmed device its secrets, and opens what waited for them.
///
/// The SDK asks for them once when the confirmation starts, which is before
/// the other device trusts this one and so is ignored there, then after 10
/// and after 60 seconds, and then not for a quarter of an hour. When they
/// came, it only looked at the newest message of each chat: an open chat
/// stayed shut until the app was restarted. This asks right after the
/// confirmation, goes on asking, less and less often, and opens the chats.
///
/// Who is asked and what is accepted stays the SDK's decision: confirmed
/// devices of the own account only, and only secrets that fit the account's
/// public keys.
class DeviceUnlock {
  DeviceUnlock(
    this._account, {
    this.waits = const [
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(minutes: 2),
      Duration(minutes: 10),
      Duration(minutes: 15),
    ],
    this.gap = const Duration(seconds: 3),
  });

  final UnlockAccount _account;

  /// The waits between two tries; the last one repeats. Long ones, because
  /// the server keeps every question for a device that is offline.
  final List<Duration> waits;

  /// The least time between two questions, whatever happens in between.
  final Duration gap;

  final _waiting = ValueNotifier(false);
  final _arrivals = StreamController<void>.broadcast();
  Completer<void>? _pause;
  Timer? _timer;
  UnlockStanding? _before;
  bool _running = false;
  bool _again = false;
  bool _stopped = false;

  /// Whether the other device still has to hand something over.
  ValueListenable<bool> get waiting => _waiting;

  /// Fires once the secrets have come.
  Stream<void> get arrivals => _arrivals.stream;

  /// Looks again: a confirmation went through, another device showed up, a
  /// secret came.
  void check() {
    if (_stopped) return;
    _again = true;
    if (_running) {
      _wake();
    } else {
      unawaited(_run());
    }
  }

  Future<void> _run() async {
    _running = true;
    var tries = 0;
    final sinceAsked = Stopwatch();
    try {
      while (!_stopped) {
        _again = false;
        final standing = await _standing();
        if (_stopped) return;
        if (standing != UnlockStanding.missing) {
          _waiting.value = false;
          final before = _before;
          _before = standing;
          // Not on the first look after a start, when nothing has come.
          if (standing == UnlockStanding.complete &&
              before != null &&
              before != standing) {
            _arrivals.add(null);
            await _openMessages();
          }
          if (_again) continue;
          return;
        }
        _before = standing;
        _waiting.value = true;
        if (sinceAsked.isRunning && sinceAsked.elapsed < gap) {
          await _sleep(gap - sinceAsked.elapsed);
          continue;
        }
        try {
          await _account.ask();
        } on Object catch (error) {
          debugPrint('weft: secrets not asked for: ${error.runtimeType}');
        }
        sinceAsked
          ..reset()
          ..start();
        if (_again) continue;
        await _sleep(waits[tries < waits.length ? tries++ : waits.length - 1]);
      }
    } finally {
      _running = false;
    }
  }

  Future<UnlockStanding> _standing() async {
    try {
      return await _account.standing();
    } on Object catch (error) {
      debugPrint('weft: secrets not looked up: ${error.runtimeType}');
      return UnlockStanding.nothing;
    }
  }

  Future<void> _openMessages() async {
    for (final wait in [...waits.take(4), null]) {
      try {
        if (await _account.openMessages()) return;
      } on Object catch (error) {
        debugPrint('weft: older messages not opened: ${error.runtimeType}');
      }
      if (wait == null || _stopped) return;
      await _sleep(wait);
    }
  }

  Future<void> _sleep(Duration wait) async {
    final pause = _pause = Completer<void>();
    _timer = Timer(wait, _wake);
    await pause.future;
  }

  void _wake() {
    _timer?.cancel();
    if (!(_pause?.isCompleted ?? true)) _pause!.complete();
  }

  void dispose() {
    _stopped = true;
    _wake();
    unawaited(_arrivals.close());
  }
}

/// [UnlockAccount] over the SDK.
class MatrixUnlockAccount implements UnlockAccount {
  MatrixUnlockAccount(this._client);

  final sdk.Client _client;

  @override
  Future<UnlockStanding> standing() async {
    final encryption = _client.encryption;
    if (encryption == null || !_client.isLogged()) {
      return UnlockStanding.nothing;
    }
    await _client.accountDataLoading;
    await _client.userDeviceKeysLoading;
    final own = _client.userDeviceKeys[_client.userID];
    if (!(own?.masterKey?.directVerified ?? false) ||
        !encryption.crossSigning.enabled) {
      return UnlockStanding.nothing;
    }
    if (await encryption.crossSigning.isCached() &&
        (!encryption.keyManager.enabled ||
            await encryption.keyManager.isCached())) {
      return UnlockStanding.complete;
    }
    final somebody = own!.deviceKeys.values.any(
      (d) => d.deviceId != _client.deviceID && d.verified && !d.blocked,
    );
    return somebody ? UnlockStanding.missing : UnlockStanding.nothing;
  }

  @override
  Future<void> ask() => _client.encryption!.ssss.maybeRequestAll();

  @override
  Future<bool> openMessages() async {
    final keys = _client.encryption?.keyManager;
    if (keys == null) return true;
    final shut = <(String, String)>{};
    void note(sdk.Event? event) {
      final sessionId = event?.content.tryGet<String>('session_id');
      if (event?.type == sdk.EventTypes.Encrypted &&
          event?.content['can_request_session'] == true &&
          sessionId != null) {
        shut.add((event!.room.id, sessionId));
      }
    }

    // What is on screen first.
    for (final timeline in openTimelinesOf(_client).toList()) {
      timeline.events.toList().forEach(note);
    }
    _client.rooms.map((room) => room.lastEvent).forEach(note);

    var answered = true;
    for (final (roomId, sessionId) in shut) {
      if (keys.getInboundGroupSession(roomId, sessionId) != null) continue;
      try {
        await keys.loadSingleKey(roomId, sessionId);
      } on sdk.MatrixException catch (error) {
        if (error.errcode != 'M_NOT_FOUND') {
          answered = false;
          continue;
        }
        // Not in the backup: the devices that can read it may have it.
        final room = _client.getRoomById(roomId);
        if (room != null) {
          await keys.request(room, sessionId, null, tryOnlineBackup: false);
        }
      } on Object {
        answered = false;
      }
    }
    return answered;
  }
}

final _openTimelines = Expando<Set<sdk.Timeline>>();

/// The timelines the app has open on [client], for [DeviceUnlock] to open
/// their messages once the keys are there.
Set<sdk.Timeline> openTimelinesOf(sdk.Client client) =>
    _openTimelines[client] ??= {};

/// Keeps what a verification proved, for as long as it holds.
///
/// After a scanned code the SDK trusts the key in memory only. When the
/// *other* device had scanned this one, nothing wrote it down later either,
/// and the next start of the app took the account's own devices, this one
/// included, for unverified again.
///
/// Only writes down what the SDK itself found verified. A code that was
/// scanned but then refused on the other device is taken back.
class VerificationKeeper {
  VerificationKeeper(this._client, this._verification) {
    // All of them: which device answers is not known yet.
    final keys = _client.userDeviceKeys[_verification.userId];
    _before = {
      for (final sdk.SignableKey key in [
        ...?keys?.deviceKeys.values,
        ...?keys?.crossSigningKeys.values,
      ])
        if (key.directVerified) key,
    };
    _look();
  }

  final sdk.Client _client;
  final enc.KeyVerification _verification;
  late final Set<sdk.SignableKey> _before;

  /// The very objects the SDK had for the keys in question. Two queries of the
  /// device list at once can put a new one in place of the one it has just
  /// marked as verified, and the mark is gone.
  final _seen = Set<sdk.SignableKey>.identity();
  bool _scanned = false;
  bool _over = false;
  bool _through = false;

  Iterable<sdk.SignableKey> get _keys => {
    ?_client.userDeviceKeys[_verification.userId]?.masterKey,
    if (_verification.userId == _client.userID)
      ?_client.userDeviceKeys[_client.userID]?.deviceKeys[_verification
          .deviceId],
  };

  void _look() => _seen.addAll(_keys);

  /// Whether the SDK found [key] verified in this verification.
  bool _proven(sdk.SignableKey key) =>
      !_before.contains(key) &&
      _seen.any(
        (seen) =>
            seen.directVerified &&
            seen == key &&
            seen.ed25519Key == key.ed25519Key,
      );

  Set<sdk.SignableKey> get _trusted => {
    for (final key in _keys)
      if (key.directVerified || _proven(key)) key,
  };

  /// To be called on every step of the verification.
  Future<void> update() async {
    if (_over) return;
    _look();
    switch (_verification.state) {
      case enc.KeyVerificationState.showQRSuccess:
        if (_scanned) return;
        _scanned = true;
        await _write(_trusted, verified: true);
      case enc.KeyVerificationState.done:
        _over = _through = true;
        await _write(_trusted, verified: true);
      case enc.KeyVerificationState.error:
        _over = true;
        if (_scanned) {
          await _write(_trusted.difference(_before), verified: false);
        }
      default:
        break;
    }
  }

  /// Stores the keys of a finished verification again as the SDK has them, to
  /// be called when things have calmed down.
  ///
  /// It writes a device list down some time after it was fetched. One fetched
  /// before the confirmation could so land on top of it, without the trust and
  /// without the new signature, and that is what the next start read.
  Future<void> settle() async {
    if (!_through) return;
    for (final key in _trusted) {
      final content = jsonEncode(key.toJson());
      switch (key) {
        case sdk.DeviceKeys(:final deviceId?):
          await _client.database.storeUserDeviceKey(
            key.userId,
            deviceId,
            content,
            key.directVerified,
            key.blocked,
            key.lastActive.millisecondsSinceEpoch,
          );
        case sdk.CrossSigningKey(:final publicKey?):
          await _client.database.storeUserCrossSigningKey(
            key.userId,
            publicKey,
            content,
            key.directVerified,
            key.blocked,
            trustOnFirstUseSince: key.trustOnFirstUseSince,
          );
      }
    }
  }

  static Future<void> _write(
    Iterable<sdk.SignableKey> keys, {
    required bool verified,
  }) async {
    for (final key in keys) {
      // Without signing: that is the SDK's part, and done.
      await key.setVerified(verified, false);
    }
  }
}

/// Gives a verification up when its page is closed.
///
/// Not one that is through, nor one whose code was scanned and that only
/// waits for the other device's yes: cancelling there undid the confirmation
/// the user had just given.
void leaveVerification(enc.KeyVerification verification) {
  switch (verification.state) {
    case enc.KeyVerificationState.done ||
        enc.KeyVerificationState.error ||
        enc.KeyVerificationState.showQRSuccess:
      return;
    default:
      unawaited(verification.cancel());
  }
}
