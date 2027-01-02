import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'detect.dart';

/// How much of a photo or video goes out when it is sent.
enum MediaQuality {
  /// What people do not notice on a phone: photos up to 2560 pixels, videos
  /// in 1080p. The default.
  ///
  /// The ids are older than the names. They stay, because a device that has
  /// not updated reads the same synced setting.
  standard('high', 2560, 85),

  /// Saves data: photos up to 1280 pixels, videos in 720p.
  smaller('data_saver', 1280, 72),

  /// The file as it is, byte for byte.
  original('original', null, 92);

  const MediaQuality(this.id, this.longestEdge, this.jpegQuality);

  /// Stable identifier, as stored in the settings table.
  final String id;

  /// The longest edge a photo is scaled to fit, or null for no cap.
  final int? longestEdge;

  /// The JPEG quality a re-encoded photo starts at.
  final int jpegQuality;

  /// The stored [id] back as a quality; [standard] when nothing was chosen.
  static MediaQuality fromId(String? id) => MediaQuality.values.firstWhere(
    (q) => q.id == id,
    orElse: () => MediaQuality.standard,
  );
}

/// What a messenger takes for one kind of attachment.
@immutable
class MediaLimit {
  const MediaLimit({this.maxBytes, this.mimeTypes});

  /// The largest file, or null when none is known.
  final int? maxBytes;

  /// The types it takes, `image/*` and `*/*` included, or null when it did
  /// not say.
  final Set<String>? mimeTypes;

  bool accepts(String mimeType) {
    final types = mimeTypes;
    if (types == null) return true;
    final group = '${mimeType.split('/').first}/*';
    return types.contains(mimeType) ||
        types.contains(group) ||
        types.contains('*/*');
  }

  @override
  String toString() => 'MediaLimit($maxBytes, $mimeTypes)';
}

/// What a room takes for an attachment of [kind].
///
/// [features] are the contents of the room's feature state events, in which a
/// bridge says what it carries: `{file: {m.image: {max_size, mime_types}}}`.
/// The bridge knows its network better than any table here, so its word wins;
/// the table is for rooms whose bridge says nothing.
MediaLimit mediaLimitFor(
  ChatNetwork network,
  MessageKind kind, {
  Iterable<Map<String, Object?>> features = const [],
}) {
  final msgtype = switch (kind) {
    MessageKind.image => 'm.image',
    MessageKind.video => 'm.video',
    MessageKind.audio || MessageKind.voice => 'm.audio',
    _ => 'm.file',
  };
  for (final content in features) {
    final files = content['file'];
    final entry = files is Map ? files[msgtype] : null;
    if (entry is! Map) continue;
    final size = entry['max_size'];
    final types = entry['mime_types'];
    return MediaLimit(
      maxBytes: size is num && size > 0
          ? size.toInt()
          : _byteLimitFor(network, kind),
      // `rejected` is written below zero, or by its name.
      mimeTypes: types is Map && types.isNotEmpty
          ? {
              for (final MapEntry(:key, :value) in types.entries)
                if (key is String &&
                    value != 'rejected' &&
                    !(value is num && value < 0))
                  key,
            }
          : null,
    );
  }
  return MediaLimit(maxBytes: _byteLimitFor(network, kind));
}

/// The networks' own published limits, where their bridge names none. A file
/// over them fails on the far side, after Sennit has shown it as sent.
int? _byteLimitFor(ChatNetwork network, MessageKind kind) => switch (kind) {
  MessageKind.image => switch (network) {
    ChatNetwork.bluesky => 1000 * 1000,
    ChatNetwork.twitter => 5 * _mb,
    ChatNetwork.instagram || ChatNetwork.messenger => 8 * 1000 * 1000,
    ChatNetwork.discord || ChatNetwork.telegram => 10 * _mb,
    ChatNetwork.whatsapp => 16 * _mb,
    ChatNetwork.steam => 30 * _mb,
    _ => null,
  },
  MessageKind.video => switch (network) {
    ChatNetwork.discord => 10 * _mb,
    ChatNetwork.instagram || ChatNetwork.messenger => 25 * 1000 * 1000,
    ChatNetwork.steam => 30 * _mb,
    ChatNetwork.signal => 100 * _mb,
    _ => null,
  },
  _ => null,
};

const int _mb = 1024 * 1024;

/// The lower of two limits, where 0 and null both mean "none known".
int? lowerLimit(int? a, int? b) {
  final known = [if (a != null && a > 0) a, if (b != null && b > 0) b];
  if (known.isEmpty) return null;
  return known.reduce((x, y) => x < y ? x : y);
}

/// Pictures the system can open but most messengers cannot show. They always
/// go out as JPEG unless the original was asked for.
const Set<String> kUncommonPhotoTypes = {
  'image/heic',
  'image/heif',
  'image/avif',
  'image/tiff',
};

/// Still-image formats a photo can be re-encoded from.
const Set<String> _shrinkable = {
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/bmp',
  ...kUncommonPhotoTypes,
};

/// Whether [source] is a photo that can be made smaller at all: a still
/// picture. A GIF or an animated WebP or PNG is not — a still JPEG of its
/// first frame is not what was sent.
bool isShrinkablePhoto(AttachmentSource source) =>
    _shrinkable.contains(sniffMimeType(source)) &&
    !isAnimatedImage(source.header);

/// Formats without losses, used for screenshots and drawings: whether one of
/// these may become a JPEG depends on what is in the picture.
const Set<String> _lossless = {'image/png', 'image/bmp'};

/// What to do to a photo before it is uploaded.
@immutable
class ShrinkPlan {
  const ShrinkPlan({
    required this.longestEdge,
    required this.jpegQuality,
    required this.maxBytes,
    this.keepGraphics = false,
    this.mustConvert = false,
  });

  /// The longest edge to fit, or null to keep the size and only re-encode.
  final int? longestEdge;

  /// The JPEG quality to start at.
  final int jpegQuality;

  /// The size the result must come in under, or null for no limit.
  final int? maxBytes;

  /// Leave the picture alone when it turns out to be a screenshot or a
  /// drawing: scaled down or as a JPEG its text goes soft.
  final bool keepGraphics;

  /// The result goes out even when it is no smaller, because the format the
  /// picture came in cannot be shown everywhere.
  final bool mustConvert;

  @override
  bool operator ==(Object other) =>
      other is ShrinkPlan &&
      other.longestEdge == longestEdge &&
      other.jpegQuality == jpegQuality &&
      other.maxBytes == maxBytes &&
      other.keepGraphics == keepGraphics &&
      other.mustConvert == mustConvert;

  @override
  int get hashCode => Object.hash(
    longestEdge,
    jpegQuality,
    maxBytes,
    keepGraphics,
    mustConvert,
  );

  @override
  String toString() =>
      'ShrinkPlan($longestEdge px, q$jpegQuality, $maxBytes'
      '${keepGraphics ? ', keeps graphics' : ''}'
      '${mustConvert ? ', converts' : ''})';
}

/// Below this a photo is small already, whatever its shape.
const int kSmallPhotoBytes = 300 * 1024;

/// A photo inside the size cap is still worth re-encoding from this many
/// bytes per pixel up: a camera's own JPEG is about 0.4, and what Sennit
/// writes at [MediaQuality.standard] about 0.25.
const double _heavyBytesPerPixel = 0.6;

/// Whether the photo [source] has to be made smaller before it is sent at
/// [quality], and how; null to send it as it is.
///
/// [limit] is what the room's messenger takes and [maxUploadBytes] what the
/// server does, 0 when it did not say.
///
/// [MediaQuality.original] is never touched, with one exception: a format the
/// messenger refuses outright is turned into a JPEG of the same size, since
/// the untouched file would not arrive at all.
ShrinkPlan? planShrink(
  AttachmentSource source, {
  required MediaQuality quality,
  MediaLimit limit = const MediaLimit(),
  int maxUploadBytes = 0,
}) {
  if (source.asFile || !isShrinkablePhoto(source)) return null;
  final mimeType = sniffMimeType(source);
  final maxBytes = lowerLimit(limit.maxBytes, maxUploadBytes);
  final uncommon = kUncommonPhotoTypes.contains(mimeType);

  if (quality == MediaQuality.original) {
    if (!uncommon || limit.accepts(mimeType)) return null;
    return ShrinkPlan(
      longestEdge: null,
      jpegQuality: quality.jpegQuality,
      maxBytes: null,
      mustConvert: true,
    );
  }

  final edge = quality.longestEdge!;
  final dimensions = probeImageDimensions(source.header);
  // Unknown dimensions are treated as over the cap: a decoder that can read
  // the file finds out, and one that is already small comes back as it is.
  final tooWide = dimensions == null || dimensions.longestEdge > edge;
  final tooHeavy = maxBytes != null && source.sizeBytes > maxBytes;
  final heavy =
      dimensions != null &&
      source.sizeBytes >
          dimensions.width * dimensions.height * _heavyBytesPerPixel;
  final small = source.sizeBytes <= kSmallPhotoBytes;
  if (!uncommon && !tooHeavy && (small || (!tooWide && !heavy))) return null;

  return ShrinkPlan(
    longestEdge: edge,
    jpegQuality: quality.jpegQuality,
    maxBytes: maxBytes,
    // Over the limit it has to give something up, or it does not go at all.
    keepGraphics: _lossless.contains(mimeType) && !tooHeavy,
    mustConvert: uncommon,
  );
}

/// Whether a re-encoded photo of [newBytes] is worth sending instead of the
/// [oldBytes] it came from: a tenth less at least, or the picture was made
/// worse for nothing.
bool isWorthShrinking({
  required int oldBytes,
  required int newBytes,
  required ShrinkPlan plan,
}) {
  if (plan.mustConvert) return true;
  final max = plan.maxBytes;
  if (max != null && oldBytes > max) return newBytes <= max;
  return newBytes <= oldBytes * 0.9;
}
