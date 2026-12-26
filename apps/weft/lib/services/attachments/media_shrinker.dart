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
import 'package:weft_matrix/weft_matrix.dart';

/// The folder under the system's temporary one that everything on its way out
/// is kept in: files a picker copied for Sennit, and videos made smaller.
///
/// One folder, so that a file is known to be Sennit's own to delete, and so
/// that what a crash left behind is found at the next start.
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
    Future<Directory> Function() temporaryFolder = getTemporaryDirectory,
  }) : _channel = channel,
       _temporaryFolder = temporaryFolder;

  static const _defaultChannel = MethodChannel('com.bostrot.weft/media_shrink');

  final MethodChannel _channel;
  final Future<Directory> Function() _temporaryFolder;
  final DateTime _since = DateTime.now();

  /// Who is told how far each running video is.
  final Map<String, void Function(double fraction)> _listeners = {};

  /// Ids cancelled before the platform heard of them.
  final Set<String> _cancelled = {};

  Future<void> _photos = Future.value();
  int _nextFolder = 0;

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
  /// while something was on its way out.
  Future<void> sweep() async {
    try {
      final root = await _root();
      if (!root.existsSync()) return;
      await for (final entry in root.list()) {
        final changed = entry.statSync().modified;
        if (changed.isBefore(_since)) await entry.delete(recursive: true);
      }
    } on Object catch (error) {
      debugPrint('weft: outgoing media not swept: ${error.runtimeType}');
    }
  }

  Future<Directory> _root({bool create = false}) async {
    final root = Directory(
      p.join((await _temporaryFolder()).path, kOutgoingMediaFolder),
    );
    return create ? root.create(recursive: true) : root;
  }
}

/// The app's one [MediaShrinker].
final mediaShrinkerProvider = Provider<MediaShrinker>((ref) {
  final shrinker = MediaShrinker();
  unawaited(shrinker.sweep());
  return shrinker;
});
