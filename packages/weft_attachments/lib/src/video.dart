import 'dart:math' as math;

import 'package:meta/meta.dart';

import 'quality.dart';

/// What the platform's decoder says about a video file.
@immutable
class VideoInfo {
  const VideoInfo({
    required this.width,
    required this.height,
    required this.durationMs,
    this.hasAudio = true,
  });

  /// As shown, with a phone's rotation already applied.
  final int width;
  final int height;
  final int durationMs;
  final bool hasAudio;

  int get longestEdge => math.max(width, height);

  @override
  String toString() => 'VideoInfo(${width}x$height, $durationMs ms)';
}

/// How a video is re-encoded: H.264 and AAC in an MP4, which every messenger
/// plays.
@immutable
class VideoShrinkPlan {
  const VideoShrinkPlan({
    required this.width,
    required this.height,
    required this.videoBitrate,
    required this.audioBitrate,
    required this.durationMs,
  });

  /// The size it comes out at, as shown, both even.
  final int width;
  final int height;

  /// Bits per second.
  final int videoBitrate;

  /// Bits per second, 0 for a video without sound.
  final int audioBitrate;

  final int durationMs;

  /// About how large the result is going to be.
  int get estimatedBytes =>
      ((videoBitrate + audioBitrate) * durationMs / 8000 * 1.02).round();

  /// This plan with its picture at [factor] of the bitrate.
  VideoShrinkPlan scaled(double factor) => VideoShrinkPlan(
    width: width,
    height: height,
    videoBitrate: (videoBitrate * factor).round(),
    audioBitrate: audioBitrate,
    durationMs: durationMs,
  );

  @override
  String toString() =>
      'VideoShrinkPlan(${width}x$height, $videoBitrate+$audioBitrate bit/s)';
}

/// The most frames per second a re-encoded video keeps.
const int kVideoFrameRate = 30;

const int _audioBitrate = 128 * 1000;

/// The least a size is worth watching at; below it the next size down looks
/// better.
const List<({int edge, int bitrate})> _ladder = [
  (edge: 1920, bitrate: 3000 * 1000),
  (edge: 1280, bitrate: 1200 * 1000),
  (edge: 960, bitrate: 700 * 1000),
  (edge: 640, bitrate: 300 * 1000),
];

/// How to make a video of [sizeBytes] smaller for [quality], or null to send
/// it as it is: it is small already, or the original was asked for.
///
/// [maxBytes] is what the messenger and the server take. A video that has to
/// come under it loses bitrate first and size after; one that would need less
/// than the last rung is still planned at that rung, and the caller finds the
/// result too large and says so.
VideoShrinkPlan? planVideoShrink(
  VideoInfo info, {
  required int sizeBytes,
  required MediaQuality quality,
  int? maxBytes,
}) {
  if (quality == MediaQuality.original) return null;
  if (info.width <= 0 || info.height <= 0 || info.durationMs <= 0) return null;

  final (cap, full) = quality == MediaQuality.standard
      ? (1920, 5000 * 1000)
      : (1280, 2000 * 1000);
  final audio = info.hasAudio ? _audioBitrate : 0;
  var edge = math.min(cap, info.longestEdge);
  // A smaller picture needs less, though not in proportion to its pixels.
  var bitrate = (full * math.pow(edge / cap, 1.5)).round();

  final tooHeavy = maxBytes != null && sizeBytes > maxBytes;
  final current = sizeBytes * 8000 / info.durationMs;
  // Half as large again as the target, or there is nothing to gain that a
  // second round of losses is worth.
  if (!tooHeavy && current <= (bitrate + audio) * 1.5) return null;

  if (maxBytes != null) {
    // The encoder misses its target by a few percent, either way.
    final room = (maxBytes * 0.9 * 8000 / info.durationMs).floor() - audio;
    if (room < bitrate) {
      bitrate = math.max(room, _ladder.last.bitrate);
      final rung = _ladder.firstWhere(
        (r) => bitrate >= r.bitrate,
        orElse: () => _ladder.last,
      );
      edge = math.min(edge, rung.edge);
    }
  }

  final scale = edge / info.longestEdge;
  int even(int side) => math.max(2, (side * scale / 2).round() * 2);
  return VideoShrinkPlan(
    width: even(info.width),
    height: even(info.height),
    videoBitrate: bitrate,
    audioBitrate: audio,
    durationMs: info.durationMs,
  );
}

/// A photo or video could not be made smaller. Not worth trying again as it
/// is, but the full-size file can still go.
class MediaShrinkException implements Exception {
  const MediaShrinkException(this.message);

  /// For the log: a codec's words, never a file name.
  final String message;

  @override
  String toString() => 'MediaShrinkException: $message';
}
