import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// `com.bostrot.weft/voice_earpiece` — raise-to-listen for voice messages.
///
/// Its own channel rather than a method on `com.bostrot.weft/call`, because
/// the native side calls back with proximity changes and `CallPlatform`
/// already owns that channel's Dart handler. The native halves reuse the call
/// code underneath: `ProximityLock` on Android, the same `AVAudioSession`
/// receiver routing and proximity monitoring as `CallManager.swift` on iOS.
const String kVoiceEarpieceChannelName = 'com.bostrot.weft/voice_earpiece';

/// How long something has to stay close to the screen before the audio moves
/// to the receiver.
///
/// A hand passing over the sensor covers it for a moment. Without the wait
/// that alone moved the sound to the receiver, and paused the note as soon as
/// the hand was gone.
const Duration kRaiseToListenSettle = Duration(milliseconds: 400);

/// What raise-to-listen should do next.
enum VoiceEarStep {
  /// Nothing changes.
  stay,

  /// The phone was raised to an ear: audio moves to the receiver.
  toEarpiece,

  /// Back to the loudspeaker and keep going — the note ended, or a headset
  /// took over the audio.
  toSpeaker,

  /// The phone was taken away from the ear: back to the loudspeaker and pause,
  /// so the rest of the note is not played out loud to the room.
  toSpeakerAndPause,
}

/// Decides the next raise-to-listen step.
///
/// Pure, and the whole of the policy; the platform half only carries it out.
/// A headset always wins: with one connected the audio already goes to it, and
/// nothing is switched.
VoiceEarStep decideVoiceEarStep({
  required bool playing,
  required bool near,
  required bool headset,
  required bool atEar,
}) {
  if (atEar) {
    if (!playing || headset) return VoiceEarStep.toSpeaker;
    if (!near) return VoiceEarStep.toSpeakerAndPause;
    return VoiceEarStep.stay;
  }
  if (playing && near && !headset) return VoiceEarStep.toEarpiece;
  return VoiceEarStep.stay;
}

/// The device side of raise-to-listen.
abstract interface class VoiceEarpieceBridge {
  /// Proximity changes while monitoring: true when something is close to the
  /// screen.
  Stream<bool> get proximity;

  /// Whether this device has a proximity sensor to watch.
  Future<bool> hasSensor();

  /// Starts watching the proximity sensor, with the screen blanked while it
  /// reads near. False when the device has no sensor, which turns the feature
  /// off for this note.
  Future<bool> startMonitoring();

  /// Stops watching the sensor and lets the screen stay on.
  Future<void> stopMonitoring();

  /// Whether a wired or Bluetooth headset is taking the audio.
  Future<bool> hasHeadset();

  /// Sends playback to the receiver, or back to the loudspeaker.
  Future<void> route({required bool earpiece});
}

/// [VoiceEarpieceBridge] over [kVoiceEarpieceChannelName].
///
/// Android and iOS only; everywhere else monitoring never starts.
class PlatformVoiceEarpieceBridge implements VoiceEarpieceBridge {
  PlatformVoiceEarpieceBridge({
    @visibleForTesting MethodChannel? channel,
    @visibleForTesting TargetPlatform? platform,
  }) : _channel = channel ?? const MethodChannel(kVoiceEarpieceChannelName),
       _platform = platform ?? defaultTargetPlatform;

  final MethodChannel _channel;
  final TargetPlatform _platform;
  final StreamController<bool> _proximity = StreamController<bool>.broadcast();

  bool get _supported =>
      !kIsWeb &&
      (_platform == TargetPlatform.android || _platform == TargetPlatform.iOS);

  @override
  Stream<bool> get proximity => _proximity.stream;

  Future<dynamic> _onPlatformCall(MethodCall call) async {
    if (call.method != 'onProximity') return;
    final arguments = call.arguments;
    if (arguments is Map && arguments['near'] is bool) {
      _proximity.add(arguments['near'] as bool);
    }
  }

  @override
  Future<bool> hasSensor() async =>
      _supported && (await _invoke<bool>('hasSensor') ?? false);

  @override
  Future<bool> startMonitoring() async {
    if (!_supported) return false;
    _channel.setMethodCallHandler(_onPlatformCall);
    return await _invoke<bool>('startMonitoring') ?? false;
  }

  @override
  Future<void> stopMonitoring() async {
    if (!_supported) return;
    await _invoke<void>('stopMonitoring');
    _channel.setMethodCallHandler(null);
  }

  @override
  Future<bool> hasHeadset() async =>
      _supported && (await _invoke<bool>('hasHeadset') ?? false);

  @override
  Future<void> route({required bool earpiece}) async {
    if (!_supported) return;
    await _invoke<void>('route', {'earpiece': earpiece});
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      // A build without the native half: voice notes play on the speaker as
      // they always did.
      return null;
    } on PlatformException catch (error) {
      debugPrint('weft: voice earpiece $method failed: ${error.code}');
      return null;
    }
  }
}

/// Raise-to-listen for one player: watches the sensor while a voice message
/// plays and moves the audio between loudspeaker and receiver.
class VoiceEarpiece {
  VoiceEarpiece({
    required VoiceEarpieceBridge bridge,
    required bool Function() inCall,
    required Future<void> Function() pause,
    required Future<void> Function({required bool earpiece}) routePlayer,
    bool enabled = true,
    Duration settle = kRaiseToListenSettle,
  }) : _bridge = bridge,
       _inCall = inCall,
       _pause = pause,
       _routePlayer = routePlayer,
       _enabled = enabled,
       _settle = settle;

  final VoiceEarpieceBridge _bridge;

  /// A call owns the audio session and the sensor; nothing is touched while
  /// one exists.
  final bool Function() _inCall;
  final Future<void> Function() _pause;

  /// The player's half of a route change — on Android the stream has to be
  /// voice-call audio for the receiver to take it.
  final Future<void> Function({required bool earpiece}) _routePlayer;

  final Duration _settle;

  /// Runs while the sensor reads near and the phone may only be passing.
  Timer? _raising;

  /// The user's switch.
  bool _enabled;

  StreamSubscription<bool>? _proximity;
  bool _monitoring = false;
  bool _playing = false;
  bool _near = false;
  bool _atEar = false;

  /// Every change runs after the one before it, so a quick raise and lower
  /// cannot interleave two route switches.
  Future<void> _queue = Future<void>.value();

  /// Whether audio is on the receiver right now.
  bool get atEar => _atEar;

  /// Whether the proximity sensor is being watched.
  bool get monitoring => _monitoring;

  /// Tells raise-to-listen whether the player is playing.
  Future<void> setPlaying(bool playing) => _enqueue(() {
    _playing = playing;
    return _update();
  });

  /// Turns raise-to-listen on or off, for a note already playing too. Turned
  /// off at the ear, the note goes on from the loudspeaker.
  Future<void> setEnabled(bool enabled) => _enqueue(() {
    _enabled = enabled;
    return _update();
  });

  /// Releases everything: back to the speaker, sensor off.
  Future<void> dispose() => setPlaying(false);

  Future<void> _enqueue(Future<void> Function() step) {
    final next = _queue.then((_) => step()).catchError((Object error) {
      debugPrint('weft: voice earpiece step failed: $error');
    });
    _queue = next;
    return next;
  }

  /// Whether there is anything to listen to at the ear.
  bool get _wanted => _enabled && _playing;

  Future<void> _update() async {
    if (_wanted && !_monitoring && !_inCall()) {
      _proximity ??= _bridge.proximity.listen(
        (near) => _enqueue(() => _onProximity(near)),
      );
      _monitoring = await _bridge.startMonitoring();
    }
    await _evaluate();
    if (!_wanted && _monitoring) {
      _monitoring = false;
      _raising?.cancel();
      _raising = null;
      _near = false;
      await _bridge.stopMonitoring();
    }
    if (!_monitoring) {
      await _proximity?.cancel();
      _proximity = null;
    }
  }

  Future<void> _onProximity(bool near) async {
    if (!_monitoring) return;
    if (near) {
      if (!_near) _raising ??= Timer(_settle, () => _enqueue(_onRaised));
      return;
    }
    _raising?.cancel();
    _raising = null;
    _near = false;
    await _evaluate();
  }

  Future<void> _onRaised() async {
    // The hand went away while this waited its turn, and may be back.
    if (_raising?.isActive ?? true) return;
    _raising = null;
    _near = true;
    await _evaluate();
  }

  Future<void> _evaluate() async {
    // Only asked when it can matter, so a note played on the speaker with
    // the phone flat on a table never queries the audio routes.
    final headset = (_near || _atEar) && await _bridge.hasHeadset();
    switch (decideVoiceEarStep(
      playing: _wanted,
      near: _near,
      headset: headset,
      atEar: _atEar,
    )) {
      case VoiceEarStep.stay:
        return;
      case VoiceEarStep.toEarpiece:
        _atEar = true;
        await _routePlayer(earpiece: true);
        await _bridge.route(earpiece: true);
      case VoiceEarStep.toSpeaker:
        await _toSpeaker();
      case VoiceEarStep.toSpeakerAndPause:
        // Paused first, so nothing reaches the loudspeaker on the way back.
        await _pause();
        await _toSpeaker();
    }
  }

  Future<void> _toSpeaker() async {
    _atEar = false;
    await _bridge.route(earpiece: false);
    await _routePlayer(earpiece: false);
  }
}

/// The device side of raise-to-listen. Overridden in tests.
final voiceEarpieceBridgeProvider = Provider<VoiceEarpieceBridge>(
  (ref) => PlatformVoiceEarpieceBridge(),
);

/// Whether this device can do raise-to-listen at all; without a sensor its
/// switch is not offered.
final raiseToListenSupportedProvider = FutureProvider<bool>(
  (ref) => ref.watch(voiceEarpieceBridgeProvider).hasSensor(),
);
