/// Large attachment uploads that keep going while iOS has the app suspended.
library;

import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart' as bd;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_attachments/weft_attachments.dart'
    show UploadState, UploadTask;
import 'package:weft_matrix/weft_matrix.dart';

/// From this size up an upload goes to the system's transfer service.
///
/// A photo scaled for sending is a megabyte or two and is up long before the
/// few seconds of grace iOS gives a backgrounded app run out. A video is not,
/// and it is the case this exists for.
const int kBackgroundUploadMinBytes = 8 * 1024 * 1024;

/// The task group background uploads run under. No notification is configured
/// for it: on iOS the plugin's are ordinary banners, and one per photo would
/// be noise. The bubble in the chat shows the progress.
const String kMediaUploadGroup = 'media-upload';

/// Sends large uploads through an iOS background `URLSession`.
///
/// iOS suspends a backgrounded app within seconds, and the in-process upload
/// stops with it: [BackgroundWork] borrows the half minute or so that
/// `beginBackgroundTask` grants, which is plenty for a photo and nowhere near a
/// film. A background session runs in the system's own daemon instead, carries
/// on while Sennit is suspended, and wakes it when the server has answered —
/// at which point the queue sends the event as usual.
///
/// Android is deliberately not routed here. There the upload already runs
/// under the `dataSync` foreground service [BackgroundWork] starts for the
/// queue, and that service is what keeps the *rest* of the send alive too:
/// encrypting the file before, and sending the event after. A transfer job of
/// its own would add a second notification for the same photo and keep alive
/// only the middle third of the work.
class NativeBackgroundUploader implements BackgroundUploader {
  NativeBackgroundUploader({
    bd.FileDownloader? downloader,
    Future<Directory> Function()? directory,
    int minBytes = kBackgroundUploadMinBytes,
  }) : _downloader = downloader,
       _directory = directory ?? getApplicationSupportDirectory,
       _minBytes = minBytes;

  final bd.FileDownloader? _downloader;
  final Future<Directory> Function() _directory;
  final int _minBytes;

  bd.FileDownloader get _files => _downloader ?? bd.FileDownloader();

  /// Upload ids to the plugin's task ids, while running.
  final Map<String, String> _running = {};

  /// Ids cancelled before their task existed.
  final Set<String> _cancelled = {};

  /// Whether this platform has a transfer service worth handing uploads to.
  static bool get isSupportedHere => !kIsWeb && Platform.isIOS;

  /// Whether the system is sending [task] now, with or without the app.
  static bool isSending(UploadTask task) =>
      isSupportedHere && isLargeAndSending(task);

  @visibleForTesting
  static bool isLargeAndSending(UploadTask task) =>
      task.state == UploadState.uploading &&
      task.plan.sizeBytes >= kBackgroundUploadMinBytes;

  @override
  bool handles(int length) => length >= _minBytes;

  @override
  Future<BackgroundUploadResponse> post(
    Uri url,
    List<int> bytes, {
    required Map<String, String> headers,
    required String mimeType,
    required String uploadId,
    void Function(int sent, int total)? onProgress,
  }) async {
    _cancelled.remove(uploadId);
    await (_cleared ??= _forgetEarlier());
    // The session uploads from a file, never from memory — the bytes have to
    // outlive this process being suspended.
    final support = await _directory();
    final folder = Directory(p.join(support.path, 'uploads'));
    await folder.create(recursive: true);
    final name = '${_safe(uploadId)}.bin';
    final file = File(p.join(folder.path, name));
    await file.writeAsBytes(bytes, flush: true);

    final task = bd.UploadTask(
      url: url.toString(),
      filename: name,
      directory: 'uploads',
      baseDirectory: bd.BaseDirectory.applicationSupport,
      headers: headers,
      // The body is the file and nothing else, as the media API expects.
      post: 'binary',
      mimeType: mimeType,
      group: kMediaUploadGroup,
      updates: bd.Updates.statusAndProgress,
      retries: 3,
    );
    _running[uploadId] = task.taskId;
    try {
      if (_cancelled.contains(uploadId)) throw const _Cancelled();
      final total = bytes.length;
      final result = await _files.upload(
        task,
        onProgress: (fraction) {
          // Negative values are states (waiting, failed), not progress.
          if (fraction < 0) return;
          onProgress?.call((fraction * total).round(), total);
        },
      );
      return answerFor(result);
    } finally {
      _running.remove(uploadId);
      _cancelled.remove(uploadId);
      try {
        await file.delete();
      } on FileSystemException {
        // Already gone; nothing to tidy.
      }
    }
  }

  /// Uploads of an earlier run end here: nobody hears their answer any more,
  /// and what they were sending is sent again.
  Future<void>? _cleared;

  Future<void> _forgetEarlier() async {
    try {
      final earlier = await _files.allTaskIds(group: kMediaUploadGroup);
      if (earlier.isNotEmpty) await _files.cancelTasksWithIds(earlier);
      final folder = Directory(p.join((await _directory()).path, 'uploads'));
      if (folder.existsSync()) await folder.delete(recursive: true);
    } on Object catch (error) {
      debugPrint('weft: earlier uploads not cleared: ${error.runtimeType}');
    }
  }

  @override
  void cancel(String uploadId) {
    _cancelled.add(uploadId);
    final taskId = _running[uploadId];
    if (taskId != null) unawaited(_files.cancelTaskWithId(taskId));
  }

  /// The server's answer in [result], or a throw when there was none.
  ///
  /// A failure with an HTTP status *is* an answer — the server refused — and
  /// goes back as one, so the transport can say why. Everything else, a
  /// cancel included, never reached the server's judgement.
  @visibleForTesting
  static BackgroundUploadResponse answerFor(bd.TaskStatusUpdate result) {
    switch (result.status) {
      case bd.TaskStatus.complete:
        return (
          statusCode: result.responseStatusCode ?? 200,
          body: result.responseBody ?? '',
        );
      case bd.TaskStatus.canceled:
        throw const _Cancelled();
      default:
        final exception = result.exception;
        if (exception is bd.TaskHttpException) {
          return (
            statusCode: exception.httpResponseCode,
            body: result.responseBody ?? '',
          );
        }
        throw StateError(
          exception?.description ?? 'upload ${result.status.name}',
        );
    }
  }

  static String _safe(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

class _Cancelled implements Exception {
  const _Cancelled();

  @override
  String toString() => 'cancelled';
}
