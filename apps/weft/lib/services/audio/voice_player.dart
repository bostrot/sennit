import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/call_providers.dart';
import '../../app/providers.dart';
import 'voice_earpiece.dart';

/// What is playing right now, if anything.
///
/// One value for the whole app on purpose: two voice notes playing over each
/// other is never what anyone meant, so starting one stops the other — which
/// only works if they share this state.
class VoicePlayback {
  const VoicePlayback({
    this.eventId,
    this.playing = false,
    this.loading = false,
    this.position = Duration.zero,
    this.duration,
    this.speed = 1,
  });

  const VoicePlayback.idle({double speed = 1}) : this(speed: speed);

  /// The speeds the speed button steps through, in order.
  static const speeds = [1.0, 1.5, 2.0];

  /// The speed after [speed] on the speed button: 1× → 1.5× → 2× → 1×.
  static double nextSpeed(double speed) {
    final i = speeds.indexOf(speed);
    return speeds[(i + 1) % speeds.length];
  }

  /// The message being played, or null when idle.
  final String? eventId;

  final bool playing;

  /// True between tapping play and audio actually starting — downloading and
  /// decrypting an attachment takes visible time on a phone.
  final bool loading;

  final Duration position;
  final Duration? duration;

  /// Playback rate. Belongs to the listener rather than the note: someone who
  /// hears voice notes at 2× wants the next one at 2× too.
  final double speed;

  /// Played fraction, for drawing progress over the waveform.
  double get progress {
    final total = duration;
    if (total == null || total.inMilliseconds == 0) return 0;
    return (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
  }

  VoicePlayback copyWith({
    String? eventId,
    bool? playing,
    bool? loading,
    Duration? position,
    Duration? duration,
    double? speed,
  }) {
    return VoicePlayback(
      eventId: eventId ?? this.eventId,
      playing: playing ?? this.playing,
      loading: loading ?? this.loading,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      speed: speed ?? this.speed,
    );
  }
}

/// Why a voice message did not play, for the toast that says so.
enum VoicePlaybackProblem {
  /// The audio never arrived: offline, or an attachment that would not
  /// decrypt.
  notDownloaded,

  /// It arrived, but the platform's decoder refused it.
  cannotDecode,

  /// This platform has no audio backend at all, so nothing was tried.
  unsupportedPlatform,

  /// The desktop backend did not start: on Linux, libmpv is not installed;
  /// on Windows, the libmpv that ships beside the app would not load.
  backendUnavailable,
}

/// Thrown by [VoicePlayer.toggle]; the bubble words [problem] in the
/// reader's language.
class VoicePlaybackException implements Exception {
  const VoicePlaybackException(this.problem);

  final VoicePlaybackProblem problem;

  @override
  String toString() => 'VoicePlaybackException(${problem.name})';
}

/// Whether this build can play audio at all.
///
/// `just_audio` brings its own backends for Android, iOS, macOS and the web.
/// Windows and Linux play through libmpv instead ([usesDesktopAudioBackend]);
/// before that the play button did nothing at all there (#268).
bool voicePlaybackSupported({TargetPlatform? platform, bool isWeb = kIsWeb}) {
  if (isWeb) return true;
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    TargetPlatform.fuchsia => false,
  };
}

/// Whether audio here goes through libmpv (`just_audio_media_kit`) rather
/// than `just_audio`'s own backend: Windows and Linux only.
bool usesDesktopAudioBackend({TargetPlatform? platform, bool isWeb = kIsWeb}) {
  if (isWeb) return false;
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.linux => true,
    _ => false,
  };
}

/// Starts the audio backend `just_audio` lacks on Windows and Linux.
///
/// Started on the first play rather than at launch: a Linux system without
/// libmpv still opens the app, and only the play button says what is missing.
abstract interface class DesktopAudioBackend {
  /// True once the backend is ready; false if it cannot start on this system.
  /// Only the first call does any work.
  bool ensureReady();
}

/// libmpv through media_kit. The Windows build ships `libmpv-2.dll` beside
/// the app (`media_kit_libs_windows_audio`); Linux uses the system's libmpv,
/// the same way it uses the system's FFmpeg.
class MediaKitAudioBackend implements DesktopAudioBackend {
  bool? _ready;

  @override
  bool ensureReady() {
    return _ready ??= () {
      try {
        JustAudioMediaKit.ensureInitialized(linux: true, windows: true);
        return true;
      } on Object catch (error) {
        // The library's own message: which file it looked for, no user data.
        debugPrint('weft: audio backend unavailable: $error');
        return false;
      }
    }();
  }
}

/// The desktop audio backend. Overridden in tests.
final desktopAudioBackendProvider = Provider<DesktopAudioBackend>(
  (ref) => MediaKitAudioBackend(),
);

/// Plays voice messages and audio attachments.
///
/// The bytes come through the repository's [ChatRepository.attachmentBytes],
/// which is the one path that also works for encrypted rooms — an encrypted
/// attachment has no playable URL, so the ciphertext is downloaded, decrypted
/// locally, spilled to a temp file and played from there.
class VoicePlayer extends Notifier<VoicePlayback> {
  AudioPlayer? _player;
  StreamSubscription<Duration>? _positions;
  StreamSubscription<PlayerState>? _states;

  /// Raise-to-listen for whichever note is playing. Built on the first play,
  /// so a player that never plays never reads the call layer.
  VoiceEarpiece? _earpiece;

  /// Guards against a slow download finishing after the user tapped another
  /// message: only the newest request may install its player.
  int _requestSerial = 0;

  @override
  VoicePlayback build() {
    // A note already playing follows the switch at once.
    ref.listen(raiseToListenProvider, (_, enabled) {
      unawaited(_earpiece?.setEnabled(enabled));
    });
    ref.onDispose(() {
      unawaited(_teardown());
    });
    return const VoicePlayback.idle();
  }

  /// Play, pause, or resume [message]. The play button's only entry point.
  ///
  /// Throws a [VoicePlaybackException] when this platform cannot play audio,
  /// the audio cannot be fetched or it cannot be decoded; the caller words it
  /// as a toast.
  Future<void> toggle(WeftMessage message) async {
    final player = _player;
    if (state.eventId == message.eventId && player != null) {
      if (player.playing) {
        await player.pause();
        return;
      }
      // Tapping play on a finished clip starts it over rather than doing
      // nothing at its end position.
      if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
      }
      unawaited(player.play());
      return;
    }
    await _start(message);
  }

  /// Steps to the next playback speed, for this note and every one after it.
  Future<void> cycleSpeed() async {
    final speed = VoicePlayback.nextSpeed(state.speed);
    state = state.copyWith(speed: speed);
    await _player?.setSpeed(speed);
  }

  Future<void> _start(WeftMessage message) async {
    // Said before anything is downloaded: there is no point fetching a note
    // that cannot be played, and no backend to tell us later.
    if (!voicePlaybackSupported()) {
      throw const VoicePlaybackException(
        VoicePlaybackProblem.unsupportedPlatform,
      );
    }
    if (usesDesktopAudioBackend() &&
        !ref.read(desktopAudioBackendProvider).ensureReady()) {
      throw const VoicePlaybackException(
        VoicePlaybackProblem.backendUnavailable,
      );
    }
    final serial = ++_requestSerial;
    await _teardown();
    final speed = state.speed;
    state = VoicePlayback(
      eventId: message.eventId,
      loading: true,
      speed: speed,
    );

    final repository = ref.read(chatRepositoryProvider);
    Future<Uint8List?> download() => repository.attachmentBytes(
      message.roomId,
      message.eventId,
      thumbnail: false,
    );
    var bytes = await download();
    if (serial != _requestSerial) return;
    // Too old for the server: ask the messenger it came from.
    if (bytes == null &&
        await ref.read(mediaRecoveryProvider.notifier).recover(message)) {
      bytes = await download();
    }
    if (serial != _requestSerial) return;
    if (bytes == null) {
      state = VoicePlayback.idle(speed: speed);
      throw const VoicePlaybackException(VoicePlaybackProblem.notDownloaded);
    }

    // Spilled to disk rather than streamed from memory: every platform backend
    // can open a file, and a voice note is small enough that this is free.
    final dir = await getTemporaryDirectory();
    final file = File(
      p.join(dir.path, 'weft-voice-${message.eventId.hashCode}.audio'),
    );
    await file.writeAsBytes(bytes, flush: true);
    if (serial != _requestSerial) return;

    final player = AudioPlayer();
    try {
      await player.setFilePath(file.path);
    } on Exception {
      await player.dispose();
      if (serial == _requestSerial) {
        state = VoicePlayback.idle(speed: speed);
      }
      throw const VoicePlaybackException(VoicePlaybackProblem.cannotDecode);
    }
    if (serial != _requestSerial) {
      await player.dispose();
      return;
    }

    _player = player;
    _earpiece ??= VoiceEarpiece(
      bridge: ref.read(voiceEarpieceBridgeProvider),
      inCall: () => ref.read(callServiceProvider)?.state.hasCall ?? false,
      pause: () async => _player?.pause(),
      routePlayer: _routePlayer,
      enabled: ref.read(raiseToListenProvider),
    );
    await player.setSpeed(state.speed);
    state = VoicePlayback(
      eventId: message.eventId,
      playing: true,
      speed: state.speed,
      duration:
          player.duration ??
          (message.durationMs == null
              ? null
              : Duration(milliseconds: message.durationMs!)),
    );

    _positions = player.positionStream.listen((position) {
      if (state.eventId != message.eventId) return;
      state = state.copyWith(
        position: position,
        duration: player.duration ?? state.duration,
      );
    });
    _states = player.playerStateStream.listen((playerState) {
      if (state.eventId != message.eventId) return;
      final done = playerState.processingState == ProcessingState.completed;
      state = state.copyWith(
        playing: playerState.playing && !done,
        loading: false,
        position: done ? Duration.zero : null,
      );
      unawaited(_earpiece?.setPlaying(playerState.playing && !done));
    });

    unawaited(player.play());
  }

  /// On Android the receiver only takes voice-call audio, so the player's
  /// stream changes kind with the route. iOS routes the whole session natively.
  Future<void> _routePlayer({required bool earpiece}) async {
    final player = _player;
    if (player == null || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    await player.setAndroidAudioAttributes(
      earpiece
          ? const AndroidAudioAttributes(
              contentType: AndroidAudioContentType.speech,
              usage: AndroidAudioUsage.voiceCommunication,
            )
          : const AndroidAudioAttributes(
              contentType: AndroidAudioContentType.speech,
              usage: AndroidAudioUsage.media,
            ),
    );
  }

  Future<void> _teardown() async {
    await _earpiece?.setPlaying(false);
    await _positions?.cancel();
    await _states?.cancel();
    _positions = null;
    _states = null;
    final player = _player;
    _player = null;
    if (player != null) {
      await player.dispose();
    }
  }
}

final voicePlayerProvider = NotifierProvider<VoicePlayer, VoicePlayback>(
  VoicePlayer.new,
);
