/// What the user is told when a voice message or audio file did not play.
library;

import 'package:flutter/foundation.dart';

import '../../app/localisation.dart';
import '../../services/audio/voice_player.dart';

/// The toast for a play button that failed with [error]: the reason, in the
/// reader's language, rather than an English exception message.
///
/// Anything that is not a [VoicePlaybackException] (a pause or resume the
/// backend refused) reads as "could not play", which is what happened.
String voicePlaybackFailureText(
  AppL10n l10n,
  Object error, {
  TargetPlatform? platform,
}) {
  final problem = error is VoicePlaybackException ? error.problem : null;
  final os = platform ?? defaultTargetPlatform;
  return switch (problem) {
    VoicePlaybackProblem.notDownloaded => l10n.audioPlaybackNotDownloaded,
    // Linux plays through the system's libmpv, so the fix is the user's to
    // make. Elsewhere the library ships with the app, and there is nothing
    // to install: say plainly that audio does not play here.
    VoicePlaybackProblem.backendUnavailable when os == TargetPlatform.linux =>
      l10n.audioPlaybackNeedsLibmpv,
    VoicePlaybackProblem.unsupportedPlatform ||
    VoicePlaybackProblem.backendUnavailable => l10n.audioPlaybackUnsupported(
      _platformName(os),
    ),
    VoicePlaybackProblem.cannotDecode || null => l10n.audioPlaybackFailed,
  };
}

/// Operating system names are product names and stay as they are.
String _platformName(TargetPlatform platform) => switch (platform) {
  TargetPlatform.windows => 'Windows',
  TargetPlatform.linux => 'Linux',
  TargetPlatform.macOS => 'macOS',
  TargetPlatform.iOS => 'iOS',
  TargetPlatform.android => 'Android',
  TargetPlatform.fuchsia => 'Fuchsia',
};
