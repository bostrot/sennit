import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// What one media stream in a call is for (MSC3077).
///
/// A call carries one camera-and-microphone stream and, while somebody shares
/// their screen, a second stream with only video in it. The SDP says neither:
/// both are just `m=video` sections, so `sdp_stream_metadata` names each
/// stream's purpose by its stream id.
enum StreamPurpose {
  usermedia('m.usermedia'),
  screenshare('m.screenshare');

  const StreamPurpose(this.wire);

  final String wire;

  static StreamPurpose? fromWire(String value) {
    for (final purpose in StreamPurpose.values) {
      if (purpose.wire == value) return purpose;
    }
    return null;
  }
}

/// One entry of `sdp_stream_metadata`: a stream's purpose and whether its
/// sender has muted its audio or video.
///
/// Muting is said here rather than shown by the media: a muted track sends
/// silence and black frames, which the far end cannot tell from a dropped
/// connection or a camera pointed at a wall. Element draws the avatar and a
/// muted microphone from these flags, and so does Sennit.
@immutable
class StreamMetadata {
  const StreamMetadata({
    required this.purpose,
    this.audioMuted = false,
    this.videoMuted = false,
  });

  final StreamPurpose purpose;
  final bool audioMuted;
  final bool videoMuted;

  @override
  bool operator ==(Object other) =>
      other is StreamMetadata &&
      other.purpose == purpose &&
      other.audioMuted == audioMuted &&
      other.videoMuted == videoMuted;

  @override
  int get hashCode => Object.hash(purpose, audioMuted, videoMuted);

  @override
  String toString() =>
      'StreamMetadata(${purpose.wire}'
      '${audioMuted ? ', audio muted' : ''}'
      '${videoMuted ? ', video muted' : ''})';
}

/// `sdp_stream_metadata`: stream id → [StreamMetadata].
typedef SdpStreamMetadata = Map<String, StreamMetadata>;

/// Equality for [SdpStreamMetadata], for the value types that hold one.
const sdpStreamMetadataEquality = MapEquality<String, StreamMetadata>();

/// The stream ids an SDP blob names, in order, from its `a=msid:` lines.
///
/// This is the key the far end looks streams up by: the stream id in
/// `a=msid:<stream> <track>` is the `MediaStream.id` its `ontrack` sees. The
/// SDK behind Element **ignores a remote stream that has metadata for other
/// ids but none for its own**, so a key that is merely plausible would make
/// our audio vanish on the far end. `-` is WebRTC's "no stream" and is skipped.
List<String> sdpStreamIds(String sdp) {
  final ids = <String>[];
  for (final raw in sdp.split('\n')) {
    final line = raw.trimRight();
    if (!line.startsWith('a=msid:')) continue;
    final id = line.substring('a=msid:'.length).split(' ').first;
    if (id.isEmpty || id == '-' || ids.contains(id)) continue;
    ids.add(id);
  }
  return ids;
}
