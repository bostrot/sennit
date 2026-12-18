import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/models/background_transport.dart';

/// Records what the transport asks of the plugin, and finishes every download.
class _FakeDownloader implements FileDownloader {
  final List<DownloadTask> tasks = [];

  /// Groups configured through `configureNotificationForGroup`, with whether
  /// any notification was given.
  final Map<String, bool> groupNotifications = {};

  /// Whether the default (every-task) notification was configured.
  bool defaultConfigured = false;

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
      {kMediaDownloadGroup: false},
      reason: 'the media group is configured, and with no notification',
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
      isA<BackgroundModelDownloadTransport>()
          .having((t) => t.group, 'group', kMediaDownloadGroup)
          .having((t) => t.notifies, 'notifies', isFalse),
    );
  });

  test('a model download keeps its notifications', () async {
    final files = _FakeDownloader();
    final transport = BackgroundModelDownloadTransport(
      downloader: files,
      supportDirectory: () async => support,
      supported: true,
    );
    // The permission prompt is the plugin's; the fake has none, and the
    // transport carries on without it.
    await fetch(transport);

    expect(transport.notifies, isTrue);
    expect(files.defaultConfigured, isTrue);
    expect(files.tasks.single.group, FileDownloader.defaultGroup);
  });
}
