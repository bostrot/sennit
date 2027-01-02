import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'model_transport.dart';

/// The task group a chat attachment's download runs under.
///
/// Configured with no notification at all: opening a photo, swiping through
/// an album or loading a story stages each file through this service, and
/// before it had a group of its own every one of them left an "image.jpg —
/// Download finished" notification behind, as if it had been saved somewhere.
/// The file only ever goes into the app's own storage; the bubble and the
/// viewer show its progress, and Save says where a copy went.
const String kMediaDownloadGroup = 'media-download';

/// The task group of model downloads, likewise without a notification of the
/// plugin's: `BackgroundWork` says what is worth saying.
const String kModelDownloadGroup = 'model-download';

/// Hands the download to the operating system so it survives the app going
/// away.
///
/// On iOS a background URLSession continues while the app is suspended and
/// after the system ended it, and wakes it when the file lands. Models take
/// this path there and nowhere else; see [HttpModelDownloadTransport] for
/// Android's. Chat attachments take it on both.
class BackgroundModelDownloadTransport implements ModelDownloadTransport {
  BackgroundModelDownloadTransport({
    ModelDownloadTransport? fallback,
    this.group = kModelDownloadGroup,
    FileDownloader? downloader,
    Future<Directory> Function()? supportDirectory,
    bool? supported,
  }) : _fallback = fallback ?? HttpModelDownloadTransport(),
       _downloader = downloader,
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _supported = supported;

  /// For chat attachments: [kMediaDownloadGroup].
  BackgroundModelDownloadTransport.media({
    ModelDownloadTransport? fallback,
    FileDownloader? downloader,
    Future<Directory> Function()? supportDirectory,
    bool? supported,
  }) : this(
         fallback: fallback,
         group: kMediaDownloadGroup,
         downloader: downloader,
         supportDirectory: supportDirectory,
         supported: supported,
       );

  /// The plugin's task group.
  final String group;

  final FileDownloader? _downloader;
  final Future<Directory> Function() _supportDirectory;
  final bool? _supported;

  FileDownloader get _files => _downloader ?? FileDownloader();

  /// Used on desktop and for any target the plugin cannot address — it insists
  /// on paths relative to a known base directory, because the OS download
  /// services do too.
  final ModelDownloadTransport _fallback;

  bool _configured = false;

  /// Only mobile is handled natively. A desktop process simply keeps running,
  /// so the plain HTTP path there is both simpler and better behaved.
  static bool get isSupportedHere => Platform.isAndroid || Platform.isIOS;

  Future<void> _configure() async {
    if (_configured) return;
    _configured = true;
    // No notification is configured anywhere, so the plugin shows none.
    if (group == kMediaDownloadGroup) return;
    _files.registerCallbacks(
      group: group,
      taskStatusCallback: (update) =>
          _followed[update.task.taskId]?.status(update),
      taskProgressCallback: (update) =>
          _followed[update.task.taskId]?.progress(update.progress),
    );
    // What happened while nobody listened.
    await _files.resumeFromBackground();
  }

  /// The downloads somebody waits for, by task.
  final Map<String, _Followed> _followed = {};

  @override
  Future<void> download({
    required Uri url,
    required File target,
    required int expectedBytes,
    required String displayName,
    Map<String, String> headers = const {},
    void Function(int totalOnDisk)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool requiresWiFi = false,
  }) async {
    if (!(_supported ?? isSupportedHere)) {
      return _fallback.download(
        url: url,
        target: target,
        expectedBytes: expectedBytes,
        displayName: displayName,
        headers: headers,
        onBytes: onBytes,
        shouldContinue: shouldContinue,
      );
    }

    final support = await _supportDirectory();
    if (!p.isWithin(support.path, target.path)) {
      return _fallback.download(
        url: url,
        target: target,
        expectedBytes: expectedBytes,
        displayName: displayName,
        headers: headers,
        onBytes: onBytes,
        shouldContinue: shouldContinue,
      );
    }

    await _configure();

    final directory = p.relative(target.parent.path, from: support.path);
    final filename = p.basename(target.path);
    final task = DownloadTask(
      // The same file is the same task, so the next start of the app finds
      // the one the system still has.
      taskId: group == kMediaDownloadGroup
          ? null
          : 'model.$directory.$filename'.replaceAll(RegExp('[^\\w.-]'), '_'),
      url: url.toString(),
      filename: filename,
      directory: directory,
      baseDirectory: BaseDirectory.applicationSupport,
      group: group,
      headers: headers,
      displayName: displayName,
      updates: Updates.statusAndProgress,
      allowPause: true,
      retries: 3,
      // Waits, rather than fails, while the phone is on mobile data.
      requiresWiFi: requiresWiFi,
    );

    // The plugin owns the transfer, so cancellation cannot be a check inside a
    // byte loop — it has to be a message sent to the native side.
    var cancelling = false;
    Timer? watchdog;
    if (shouldContinue != null) {
      watchdog = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        if (cancelling || await shouldContinue()) return;
        cancelling = true;
        await _files.cancelTaskWithId(task.taskId);
      });
    }

    try {
      void onProgress(double fraction) {
        // Negative values are the plugin's way of signalling waiting,
        // failed and paused states rather than any amount of progress.
        if (fraction < 0 || expectedBytes <= 0) return;
        onBytes?.call((fraction * expectedBytes).round());
      }

      final result = group == kMediaDownloadGroup
          ? await _files.download(task, onProgress: onProgress)
          : await _follow(task, target, expectedBytes, onProgress);

      switch (result.status) {
        case TaskStatus.complete:
          return;
        case _ when cancelling:
        case TaskStatus.canceled:
          throw const DownloadCancelled();
        case TaskStatus.notFound:
          throw DownloadFailure('$displayName is no longer available (404)');
        default:
          throw DownloadFailure(
            result.exception?.description ??
                '$displayName failed (${result.status.name})',
          );
      }
    } finally {
      watchdog?.cancel();
    }
  }

  /// Runs [task], or goes on with it where the system has it already: from
  /// before the app was ended, or paused.
  Future<TaskStatusUpdate> _follow(
    DownloadTask task,
    File target,
    int expectedBytes,
    void Function(double fraction) onProgress,
  ) async {
    final followed = _followed[task.taskId] = _Followed(onProgress);
    Timer? look;
    try {
      final known = await _files.taskForId(task.taskId);
      if (known is DownloadTask) {
        // False for one that is running, which needs nothing.
        await _files.resume(known);
      } else {
        // The system moves a file here only when it is whole.
        if (target.existsSync()) {
          if (target.lengthSync() >= expectedBytes) {
            return TaskStatusUpdate(task, TaskStatus.complete);
          }
          await target.delete();
        }
        if (!await _files.enqueue(task)) {
          return TaskStatusUpdate(task, TaskStatus.failed);
        }
      }
      // An update can be lost while the app is suspended. The system knows.
      var gone = 0;
      look = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (await _files.taskForId(task.taskId) != null) {
          gone = 0;
        } else if (target.existsSync()) {
          followed.finish(TaskStatusUpdate(task, TaskStatus.complete));
        } else if (++gone >= 3) {
          followed.finish(TaskStatusUpdate(task, TaskStatus.failed));
        }
      });
      return await followed.done.future;
    } finally {
      look?.cancel();
      _followed.remove(task.taskId);
    }
  }

  @override
  void dispose() => _fallback.dispose();
}

class _Followed {
  _Followed(this.progress);

  final void Function(double fraction) progress;
  final done = Completer<TaskStatusUpdate>();

  void status(TaskStatusUpdate update) {
    if (update.status.isFinalState) finish(update);
  }

  void finish(TaskStatusUpdate update) {
    if (!done.isCompleted) done.complete(update);
  }
}
