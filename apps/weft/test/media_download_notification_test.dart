import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/models/background_transport.dart';
import 'package:weft/services/models/model_transport.dart';

/// Records what the transport asks of the plugin, and finishes every download.
class _FakeDownloader implements FileDownloader {
  final List<DownloadTask> tasks = [];

  /// Groups configured through `configureNotificationForGroup`, with whether
  /// any notification was given.
  final Map<String, bool> groupNotifications = {};

  /// Whether the default (every-task) notification was configured.
  bool defaultConfigured = false;

  /// What the system has under way, by id.
  final Map<String, DownloadTask> known = {};
  final List<String> resumed = [];
  void Function(TaskStatusUpdate update)? onStatus;

  @override
  FileDownloader registerCallbacks({
    String group = FileDownloader.defaultGroup,
    TaskStatusCallback? taskStatusCallback,
    TaskProgressCallback? taskProgressCallback,
    TaskNotificationTapCallback? taskNotificationTapCallback,
  }) {
    onStatus = taskStatusCallback;
    return this;
  }

  @override
  Future<bool> resumeFromBackground() async => true;

  @override
  Future<Task?> taskForId(String taskId) async => known[taskId];

  @override
  Future<bool> resume(DownloadTask task) async {
    resumed.add(task.taskId);
    return false;
  }

  @override
  Future<bool> enqueue(Task task) async {
    tasks.add(task as DownloadTask);
    known[task.taskId] = task;
    return true;
  }

  @override
  Future<bool> cancelTaskWithId(String taskId) async {
    final task = known.remove(taskId);
    if (task != null) {
      onStatus?.call(TaskStatusUpdate(task, TaskStatus.canceled));
    }
    return true;
  }

  @override
  FileDownloader configureNotificationForGroup(
    String group, {
    TaskNotification? running,
    TaskNotification? complete,
    TaskNotification? error,
    TaskNotification? paused,
    TaskNotification? canceled,
    bool progressBar = false,
    bool tapOpensFile = false,
    String groupNotificationId = '',
  }) {
    groupNotifications[group] =
        running != null ||
        complete != null ||
        error != null ||
        paused != null ||
        canceled != null;
    return this;
  }

  @override
  FileDownloader configureNotification({
    TaskNotification? running,
    TaskNotification? complete,
    TaskNotification? error,
    TaskNotification? paused,
    TaskNotification? canceled,
    bool progressBar = false,
    bool tapOpensFile = false,
    String groupNotificationId = '',
  }) {
    defaultConfigured = true;
    return this;
  }

  @override
  Future<TaskStatusUpdate> download(
    DownloadTask task, {
    void Function(TaskStatus)? onStatus,
    void Function(double)? onProgress,
    void Function(Duration)? onElapsedTime,
    Duration? elapsedTimeInterval,
  }) async {
    tasks.add(task);
    return TaskStatusUpdate(task, TaskStatus.complete);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late Directory support;

  setUp(() => support = Directory.systemTemp.createTempSync('media-notify'));
  tearDown(() => support.deleteSync(recursive: true));

  Future<void> fetch(BackgroundModelDownloadTransport transport) =>
      transport.download(
        url: Uri.parse('https://hs.example/_matrix/client/v1/media/download/x'),
        target: File(p.join(support.path, 'media', r'$event', 'image.jpg.enc')),
        expectedBytes: 1000,
        displayName: 'image.jpg',
      );

  test('opening a photo stages it without a download notification', () async {
    final files = _FakeDownloader();
    await fetch(
      BackgroundModelDownloadTransport.media(
        downloader: files,
        supportDirectory: () async => support,
        supported: true,
      ),
    );

    expect(files.tasks, hasLength(1));
    expect(files.tasks.single.group, kMediaDownloadGroup);
    expect(
      files.groupNotifications,
      isEmpty,
      reason: 'the plugin refuses a configuration without a notification',
    );
    expect(
      files.defaultConfigured,
      isFalse,
      reason: 'the model downloads\' "Download finished" is not set up here',
    );
    expect(
      files.tasks.single.baseDirectory,
      BaseDirectory.applicationSupport,
      reason: 'a staged file stays in app storage, never in Downloads',
    );
  });

  test('the media store stages through the silent transport', () {
    final transport = MediaFileStore.defaultTransport();
    expect(
      transport,
      isA<BackgroundModelDownloadTransport>().having(
        (t) => t.group,
        'group',
        kMediaDownloadGroup,
      ),
    );
  });

  group('a model on an iPhone', () {
    late _FakeDownloader files;
    late File target;

    setUp(() {
      files = _FakeDownloader();
      target = File(p.join(support.path, 'models', 'small', 'model.gguf'));
    });

    Future<void> fetch({Future<bool> Function()? shouldContinue}) =>
        BackgroundModelDownloadTransport(
          downloader: files,
          supportDirectory: () async => support,
          supported: true,
        ).download(
          url: Uri.parse('https://models.example/model.gguf'),
          target: target,
          expectedBytes: 4,
          displayName: 'Small',
          shouldContinue: shouldContinue,
        );

    Future<void> until(bool Function() done) async {
      while (!done()) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    void land(DownloadTask task) {
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync([1, 2, 3, 4]);
      files.known.remove(task.taskId);
    }

    test('is handed over once, without a plugin notification', () async {
      final done = fetch();
      await until(() => files.tasks.isNotEmpty);
      final task = files.tasks.single;
      expect(task.group, kModelDownloadGroup);
      expect(files.groupNotifications, isEmpty);
      expect(files.defaultConfigured, isFalse);
      land(task);
      files.onStatus!(TaskStatusUpdate(task, TaskStatus.complete));
      await done;
    });

    test('is found again by the next start of the app', () async {
      unawaited(fetch());
      await until(() => files.tasks.isNotEmpty);
      final task = files.tasks.single;

      // The app was ended; the system still has the task.
      final again = fetch();
      await until(() => files.resumed.isNotEmpty);
      expect(files.tasks, hasLength(1), reason: 'not begun a second time');
      expect(files.resumed.single, task.taskId);
      land(task);
      files.onStatus!(TaskStatusUpdate(task, TaskStatus.complete));
      await again;
    });

    test('is whole even when nobody was told', () async {
      final done = fetch();
      await until(() => files.tasks.isNotEmpty);
      land(files.tasks.single);
      await done;
    });

    test('a leftover part of an older download is replaced', () async {
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync([9]);
      final done = fetch();
      await until(() => files.tasks.isNotEmpty);
      expect(target.existsSync(), isFalse);
      land(files.tasks.single);
      await done;
    });

    test('a cancel reaches the system', () async {
      final done = fetch(shouldContinue: () async => false);
      await expectLater(done, throwsA(isA<DownloadCancelled>()));
      expect(files.known, isEmpty);
    });
  });
}
