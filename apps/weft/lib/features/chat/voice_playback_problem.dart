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
  return switch (problem) {
    VoicePlaybackProblem.notDownloaded => l10n.audioPlaybackNotDownloaded,
    VoicePlaybackProblem.unsupportedPlatform => l10n.audioPlaybackUnsupported(
      _platformName(platform ?? defaultTargetPlatform),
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
