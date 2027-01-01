import 'package:flutter/foundation.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';

/// What sending one file would come to, for the preview.
@immutable
class MediaForecast {
  const MediaForecast({
    required this.sizeBytes,
    this.estimated = false,
    this.limitBytes,
    this.network,
    this.canShrink = false,
  });

  /// How large it goes out.
  final int sizeBytes;

  /// Whether [sizeBytes] is a guess, as it is for a video nobody has made
  /// smaller yet.
  final bool estimated;

  /// The most that is accepted, or null when no limit is known.
  final int? limitBytes;

  /// The messenger [limitBytes] is the limit of, or null for the server's own.
  final ChatNetwork? network;

  /// Whether a smaller version than this one can be made.
  final bool canShrink;

  bool get tooLarge => limitBytes != null && sizeBytes > limitBytes!;
}

/// Sending photos and videos at the size the user chose.
///
/// A narrow interface rather than methods on `ChatRepository`, for the reason
/// `AttachmentPreparer` gives. Where it is missing the preview shows the files
/// as they are.
abstract interface class MediaSender {
  /// Whether videos can be made smaller on this device.
  bool get shrinksVideos;

  /// How a file sent to [chatId] now would go out. For a photo this makes the
  /// smaller version, which the send then uses.
  Future<MediaForecast> forecastAttachment(
    String chatId,
    AttachmentSource source,
  );

  /// Tries a failed upload again: [smaller], when it was too large to go, or
  /// at its full size, when it could not be made smaller.
  Future<void> resendUpload(String taskId, {required bool smaller});

  /// Deletes Sennit's own copies of [sources], which are not going to be sent
  /// after all.
  void releaseAttachments(Iterable<AttachmentSource> sources);
}
