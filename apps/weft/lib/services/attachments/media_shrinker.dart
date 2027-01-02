/// Making photos and videos smaller before they are sent.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_attachments/weft_attachments.dart';

import 'media_exporter.dart' show isNoSpace;
import 'package:weft_matrix/weft_matrix.dart';

/// The folder under application support that everything on its way out is kept
/// in: files a picker copied for Sennit, the copies of others being sent, and
/// videos made smaller.
///
/// One folder, so that a file is known to be Sennit's own to delete, and so
/// that what a crash left behind is found at the next start. Not under the
/// system's temporary folder, which it empties when it likes: what was sent
/// has to be there after a restart.
const String kOutgoingMediaFolder = 'outgoing-media';

/// Does what `planShrink` and `planVideoShrink` decide.
///
/// Photos and videos go through the system's own decoders and encoders on
/// Android, iOS and macOS (`com.bostrot.weft/media_shrink`): fast, light on the
/// battery, and the only way to read a HEIC. Windows and Linux have no such
/// channel; there `package:image` does the photos, and videos go as they are.
class MediaShrinker {
  MediaShrinker({
    MethodChannel channel = _defaultChannel,
    Future<Directory> Function() folder = getApplicationSupportDirectory,
  }) : _channel = channel,
       _folder = folder;

  static const _defaultChannel = MethodChannel('com.bostrot.weft/media_shrink');

  final MethodChannel _channel;
  final Future<Directory> Function() _folder;
  final DateTime _since = DateTime.now();

  /// Who is told how far each running video is.
  final Map<String, void Function(double fraction)> _listeners = {};

  /// Ids cancelled before the platform heard of them.
  final Set<String> _cancelled = {};

  Future<void> _photos = Future.value();
  int _nextFolder = 0;

  /// The folder was taken out of the device backup in this run.
  bool _excluded = false;

  static bool get _native =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// Whether this platform can make a video smaller.
  bool get shrinksVideos => _native;

  /// [bytes] made smaller as [plan] says; null to send the picture as it is.
  ///
  /// One after the other: twenty photos picked at once are decoded in turn
  /// rather than all held in memory as pixels.
  Future<ShrunkImage?> photo(Uint8List bytes, ShrinkPlan plan) {
    final result = _photos.then((_) => _photo(bytes, plan));
    _photos = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<ShrunkImage?> _photo(Uint8List bytes, ShrinkPlan plan) async {
    // A PNG or WebP has to be looked at first — is it a screenshot, is any of
    // it transparent — and the Dart encoder does that. So it does everything
    // the platform turned down.
    final mimeType = sniffMimeType(
      AttachmentSource(filename: '', sizeBytes: bytes.length, header: bytes),
    );
    if (_native &&
        (mimeType == 'image/jpeg' || kUncommonPhotoTypes.contains(mimeType))) {
      try {
        final shrunk = await _channel.invokeMethod<Uint8List>('photo', {
          'bytes': bytes,
          'edge': plan.longestEdge,
          'quality': plan.jpegQuality,
          'maxBytes': plan.maxBytes,
        });
        if (shrunk != null) {
          return ShrunkImage(bytes: shrunk, mimeType: 'image/jpeg');
        }
      } on MissingPluginException {
        // A test, or an engine without the channel.
      } on PlatformException catch (error) {
        debugPrint('weft: photo not made smaller: ${error.code}');
      }
    }
    return shrinkImage(bytes, plan);
  }

  /// What the video at [path] is, or null when the platform cannot read it.
  Future<VideoInfo?> videoInfo(String path) async {
    if (!_native) return null;
    try {
      final info = await _channel.invokeMapMethod<String, Object?>(
        'videoInfo',
        {'path': path},
      );
      if (info == null) return null;
      return VideoInfo(
        width: info['width']! as int,
        height: info['height']! as int,
        durationMs: info['durationMs']! as int,
        hasAudio: info['hasAudio'] == true,
      );
    } on Object {
      return null;
    }
  }

  /// Re-encodes [source] as [plan] says and returns the path of the result,
  /// which is the caller's to [release].
  ///
  /// [id] is what [cancel] takes. Throws a [MediaShrinkException] when the
  /// platform cannot, or was told to stop.
  Future<String> video(
    AttachmentSource source,
    VideoShrinkPlan plan, {
    required String id,
    void Function(double fraction)? onProgress,
  }) async {
    final stem = p.basenameWithoutExtension(source.basename);
    final folder = await newFolder();
    final out = p.join(folder.path, '${stem.isEmpty ? 'video' : stem}.mp4');
    _channel.setMethodCallHandler(_onCall);
    if (onProgress != null) _listeners[id] = onProgress;
    try {
      if (_cancelled.contains(id)) {
        throw const MediaShrinkException('cancelled');
      }
      await _channel.invokeMethod<void>('video', {
        'id': id,
        'path': source.filename,
        'out': out,
        'width': plan.width,
        'height': plan.height,
        'videoBitrate': plan.videoBitrate,
        'audioBitrate': plan.audioBitrate,
        'frameRate': kVideoFrameRate,
      });
      if (!File(out).existsSync()) {
        throw const MediaShrinkException('nothing was written');
      }
      return out;
    } on Object catch (error) {
      await release(out);
      throw switch (error) {
        MediaShrinkException() => error,
        PlatformException(:final code, :final message) => MediaShrinkException(
          '$code ${message ?? ''}'.trim(),
        ),
        _ => MediaShrinkException('${error.runtimeType}'),
      };
    } finally {
      _listeners.remove(id);
      _cancelled.remove(id);
    }
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'progress') return;
    final arguments = call.arguments as Map;
    _listeners[arguments['id']]?.call(
      (arguments['fraction'] as num).toDouble(),
    );
  }

  /// Stops making the video with this [id] smaller. Harmless for one that is
  /// not running.
  void cancel(String id) {
    if (!_native || !_listeners.containsKey(id)) return;
    _cancelled.add(id);
    unawaited(
      _channel
          .invokeMethod<void>('cancel', {'id': id})
          .then((_) {}, onError: (Object _) {}),
    );
  }

  /// Photos and videos from the iPhone's library, each as it lies there; null
  /// where the platform's usual picker does that already.
  Future<List<String>?> pickMedia() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
    final folder = await _root(create: true);
    try {
      return await _channel.invokeListMethod<String>('pickMedia', {
            'folder': folder.path,
          }) ??
          const [];
    } on MissingPluginException {
      return null;
    }
  }

  /// A new folder of its own for one file on its way out, so that the file
  /// can keep its name.
  Future<Directory> newFolder() async {
    final root = await _root(create: true);
    final name = '${DateTime.now().microsecondsSinceEpoch}-${_nextFolder++}';
    return Directory(p.join(root.path, name)).create();
  }

  /// Moves a copy the system made for Sennit, like a photo just taken, to
  /// where [release] and [sweep] find it. Returns where it is now.
  Future<String> adopt(String path) async {
    try {
      final target = p.join((await newFolder()).path, p.basename(path));
      return (await File(path).rename(target)).path;
    } on Object {
      return path;
    }
  }

  /// Copies the file at [path] to where [release] and [sweep] find it, unless
  /// it is there already. Returns where it is, with all of it on the disk: a
  /// power cut a moment later must not cut it short.
  ///
  /// Throws a [FileSystemException] when there is no file or no room.
  Future<String> keep(String path) async {
    if (p.isWithin((await _root()).path, path)) {
      await _flush(path);
      return path;
    }
    // Before the folder is made: nothing is left behind by a missing file.
    await File(path).length();
    final folder = await newFolder();
    try {
      final copy = p.join(folder.path, p.basename(path));
      await File(path).copy(copy);
      await _flush(copy);
      return copy;
    } on Object {
      await folder.delete(recursive: true).then((_) {}, onError: (_) {});
      rethrow;
    }
  }

  /// A copy that cannot be flushed is kept all the same: a read-only file
  /// makes a read-only copy, which does not open for writing. Its size is
  /// compared before it is sent.
  Future<void> _flush(String path) async {
    // Opened to append, a missing file would be made.
    await File(path).length();
    try {
      final file = await File(path).open(mode: FileMode.append);
      try {
        await file.flush();
      } finally {
        await file.close();
      }
    } on FileSystemException catch (error) {
      if (isNoSpace(error.osError)) rethrow;
      debugPrint('weft: copy not flushed: ${error.runtimeType}');
    }
  }

  /// [path] as it can be written down: an iPhone moves the app's folder with
  /// an update. Null for a file that is not one of Sennit's own copies.
  Future<String?> nameOf(String path) async {
    final root = (await _root()).path;
    return p.isWithin(root, path) ? p.relative(path, from: root) : null;
  }

  /// Where the copy written down as [name] is now.
  Future<String> pathOf(String name) async =>
      p.join((await _root()).path, name);

  /// Deletes the file at [path] if it is one of Sennit's own copies. A file
  /// the user picked from their disk is not, and is never touched.
  Future<void> release(String path) async {
    try {
      final root = await _root();
      if (!p.isWithin(root.path, path)) return;
      final folder = File(path).parent;
      await (p.equals(folder.path, root.path) ? File(path) : folder).delete(
        recursive: true,
      );
    } on Object {
      // Gone already, or the next start's to sweep.
    }
  }

  /// Deletes what an earlier run left behind: it was closed or it crashed
  /// while something was on its way out. The files in [keep], named as by
  /// [nameOf], are still to be sent.
  Future<void> sweep({Set<String> keep = const {}}) async {
    try {
      final root = await _root();
      if (!root.existsSync()) return;
      final kept = {for (final name in keep) p.split(name).first};
      await for (final entry in root.list()) {
        if (kept.contains(p.basename(entry.path))) continue;
        final changed = entry.statSync().modified;
        if (changed.isBefore(_since)) await entry.delete(recursive: true);
      }
    } on Object catch (error) {
      debugPrint('weft: outgoing media not swept: ${error.runtimeType}');
    }
  }

  Future<Directory> _root({bool create = false}) async {
    final root = Directory(
      p.join((await _folder()).path, kOutgoingMediaFolder),
    );
    if (!create) return root;
    final isNew = !root.existsSync();
    await root.create(recursive: true);
    if (isNew || !_excluded) await _keepOutOfBackup(root);
    return root;
  }

  /// An iPhone puts everything under application support into the backup of
  /// the device. What is on its way out is of no use there.
  Future<void> _keepOutOfBackup(Directory root) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    _excluded = true;
    try {
      await _channel.invokeMethod<void>('excludeFromBackup', {
        'path': root.path,
      });
    } on Object catch (error) {
      debugPrint('weft: backup not told: ${error.runtimeType}');
    }
  }
}

/// The app's one [MediaShrinker].
///
/// What an earlier run left is swept by the repository, which knows what is
/// still to be sent.
final mediaShrinkerProvider = Provider<MediaShrinker>((ref) => MediaShrinker());

/// Deletes the folder versions up to 1.0.54 kept files on their way out in.
Future<void> deleteOldOutgoingMedia() async {
  try {
    final old = Directory(
      p.join((await getTemporaryDirectory()).path, kOutgoingMediaFolder),
    );
    if (old.existsSync()) await old.delete(recursive: true);
  } on Object {
    // The system empties it some day.
  }
}
