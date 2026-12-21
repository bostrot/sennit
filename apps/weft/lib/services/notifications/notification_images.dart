import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:weft_domain/weft_domain.dart';

/// The Android authority that serves notification pictures to the system;
/// `NotificationImageProvider` in the manifest, a `FileProvider` that is not
/// exported. Android grants the notification service read access to the
/// picture a posted notification names, and nobody else can open it.
const String kNotificationImageAuthority =
    'com.bostrot.weft.notificationimages';

/// The cache folder the pictures are written to, and the path name
/// `notification_image_paths.xml` maps it under.
const String kNotificationImageDirectory = 'notification-images';

/// Largest picture a notification carries. A thumbnail is tens of kilobytes;
/// something bigger is the full file served in its place, and a shade row does
/// not need it.
const int kMaxNotificationImageBytes = 1024 * 1024;

/// How long the notification waits for a picture before it is posted with the
/// text alone.
const Duration kNotificationImageWait = Duration(seconds: 8);

/// Pictures kept in the cache, oldest dropped first.
const int kMaxCachedNotificationImages = 60;

/// One picture written for a notification.
@immutable
class NotificationImage {
  const NotificationImage({required this.path, required this.mimeType});

  /// The file on disk: what iOS and macOS attach.
  final String path;

  /// `image/jpeg`, `image/png`, `image/gif` or `image/webp`, read from the
  /// bytes. Android shows a `MessagingStyle` picture only for an `image/` type.
  final String mimeType;

  /// The `content://` URI Android's notification service reads it through.
  String get androidUri {
    final name = path.substring(path.lastIndexOf('/') + 1);
    return 'content://$kNotificationImageAuthority/images/$name';
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationImage &&
      other.path == path &&
      other.mimeType == mimeType;

  @override
  int get hashCode => Object.hash(path, mimeType);
}

/// Writes the picture of [message] for its notification, or null.
typedef NotificationImageLoader =
    Future<NotificationImage?> Function(WeftMessage message);

/// Whether a notification for [message] may show its picture.
///
/// Only a photo, a sticker or a GIF, and only when the text could be shown
/// too: [showPreviews] off means the shade says "New message", and a picture
/// would say more than that. [appLocked] — the app lock is on — keeps them
/// out as well: someone who locks the app does not want its photos on the
/// lock screen. A picture the sender hid as a spoiler stays hidden.
bool notificationShowsImage(
  WeftMessage message, {
  required bool showPreviews,
  required bool appLocked,
}) {
  if (!showPreviews || appLocked) return false;
  if (message.redacted || message.undecryptable || message.mediaSpoiler) {
    return false;
  }
  if (message.attachmentUrl == null) return false;
  return switch (message.kind) {
    MessageKind.image || MessageKind.sticker => true,
    MessageKind.video => message.playsAsGif,
    _ => false,
  };
}

/// The image type of [bytes] from their first bytes, or null when they are
/// not a picture Android and iOS both draw.
String? sniffImageMimeType(Uint8List bytes) {
  bool starts(List<int> magic, [int offset = 0]) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (starts(const [0xff, 0xd8, 0xff])) return 'image/jpeg';
  if (starts(const [0x89, 0x50, 0x4e, 0x47])) return 'image/png';
  if (starts(const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
      starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  return null;
}

/// Fetches, decrypts and caches the thumbnails notifications show.
///
/// [thumbnail] is `ChatRepository.attachmentBytes` with `thumbnail: true`:
/// the one place that knows how to fetch an event's thumbnail and decrypt it
/// in an encrypted room. The bytes are written under the cache directory,
/// keyed by event, so redrawing a conversation reuses the file.
///
/// Every failure is a notification without a picture, never no notification:
/// a slow homeserver is waited for [wait] at most, a file that is not a
/// picture or is too big is skipped.
class NotificationImageCache {
  NotificationImageCache({
    required Directory directory,
    required Future<Uint8List?> Function(String roomId, String eventId)
    thumbnail,
    this.wait = kNotificationImageWait,
    this.maxFiles = kMaxCachedNotificationImages,
  }) : _directory = directory,
       _thumbnail = thumbnail;

  final Directory _directory;
  final Future<Uint8List?> Function(String roomId, String eventId) _thumbnail;
  final Duration wait;
  final int maxFiles;

  Future<NotificationImage?> load(WeftMessage message) async {
    final name = _fileStem(message.eventId);
    try {
      for (final ext in _extensions.keys) {
        final cached = File('${_directory.path}/$name.$ext');
        if (cached.existsSync()) {
          return NotificationImage(
            path: cached.path,
            mimeType: _extensions[ext]!,
          );
        }
      }
      final bytes = await _within(_thumbnail(message.roomId, message.eventId));
      if (bytes == null ||
          bytes.isEmpty ||
          bytes.length > kMaxNotificationImageBytes) {
        return null;
      }
      final mime = sniffImageMimeType(bytes);
      if (mime == null) return null;
      final ext = _extensions.entries.firstWhere((e) => e.value == mime).key;
      await _directory.create(recursive: true);
      final file = File('${_directory.path}/$name.$ext');
      await file.writeAsBytes(bytes, flush: true);
      _prune();
      return NotificationImage(path: file.path, mimeType: mime);
    } on Object catch (error) {
      // The event id only: never what the picture or the message is.
      debugPrint('weft: notification picture skipped: ${error.runtimeType}');
      return null;
    }
  }

  /// [fetch]'s bytes, or null once [wait] has passed. Not `Future.timeout`:
  /// its fallback is checked against the future's own type, and a loader
  /// declared to return non-null bytes would throw instead of timing out.
  Future<Uint8List?> _within(Future<Uint8List?> fetch) {
    final done = Completer<Uint8List?>();
    final timer = Timer(wait, () {
      if (!done.isCompleted) done.complete(null);
    });
    unawaited(
      fetch
          .then(
            (bytes) {
              if (!done.isCompleted) done.complete(bytes);
            },
            onError: (Object error) {
              if (!done.isCompleted) done.completeError(error);
            },
          )
          .whenComplete(timer.cancel),
    );
    return done.future;
  }

  void _prune() {
    try {
      final files = _directory.listSync().whereType<File>().toList();
      if (files.length <= maxFiles) return;
      files.sort(
        (a, b) => a.statSync().modified.compareTo(b.statSync().modified),
      );
      for (final file in files.take(files.length - maxFiles)) {
        file.deleteSync();
      }
    } on Object {
      // A cache that could not be pruned is a cache that is a bit bigger.
    }
  }

  static const Map<String, String> _extensions = {
    'jpg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'webp': 'image/webp',
  };

  /// A file name for [eventId]: event ids carry `$`, `:` and `/`. A digest
  /// rather than a short hash, because two events sharing a name would show
  /// one chat's picture in another's notification.
  static String _fileStem(String eventId) =>
      'img_${sha256.convert(utf8.encode(eventId)).toString().substring(0, 40)}';
}

/// The notification picture cache under the app's cache directory, reading
/// thumbnails through [thumbnail] (`ChatRepository.attachmentBytes`); null
/// without a cache directory, which costs pictures and nothing else, and on
/// Linux and Windows, whose notifications here draw no picture.
Future<NotificationImageLoader?> notificationImageLoader(
  Future<Uint8List?> Function(String roomId, String eventId) thumbnail,
) async {
  if (kIsWeb || Platform.isLinux || Platform.isWindows) return null;
  try {
    final cache = await getApplicationCacheDirectory();
    return NotificationImageCache(
      directory: Directory('${cache.path}/$kNotificationImageDirectory'),
      thumbnail: thumbnail,
    ).load;
  } on Object catch (error) {
    debugPrint('weft: no cache for notification pictures: $error');
    return null;
  }
}
