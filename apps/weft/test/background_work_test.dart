import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/attachments/background_upload.dart';
import 'package:weft/services/background/background_work.dart';
import 'package:weft_attachments/weft_attachments.dart';

/// Records what [BackgroundWork] asked the platform for.
class _FakeHost implements BackgroundWorkHost {
  final List<BackgroundWorkStatus?> calls = [];
  bool failNext = false;

  /// Whether the system agrees to keep the app running.
  bool allowed = true;
  final told = <(String, String?, String?)>[];
  final planned = <(bool, bool)>[];
  late void Function(int job) onAction;
  late void Function() onStopped;
  late void Function() onAllowed;

  bool get showing => calls.isNotEmpty && calls.last != null;

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    if (failNext) {
      failNext = false;
      throw StateError('foreground service refused');
    }
    if (!allowed) return false;
    calls.add(status);
    return true;
  }

  @override
  Future<void> stop() async => calls.add(null);

  @override
  Future<void> tell(String title, {String? body, String? link}) async =>
      told.add((title, body, link));

  @override
  Future<void> resumeLater({
    required bool pending,
    required bool wifiOnly,
  }) async => planned.add((pending, wifiOnly));

  @override
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  }) {
    this.onAction = onAction;
    this.onStopped = onStopped;
    this.onAllowed = onAllowed;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeHost host;
  late BackgroundWork work;

  setUp(() {
    host = _FakeHost();
    work = BackgroundWork(host: host, showAfter: Duration.zero);
  });

  UploadTask upload(
    String id,
    UploadState state,
    double progress, {
    int size = 96000,
  }) => UploadTask(
    id: id,
    roomId: '!room:example.org',
    plan:
        planUpload(
              AttachmentSource(
                filename: '$id.jpg',
                sizeBytes: size,
                header: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xE0]),
              ),
              encrypted: false,
              maxUploadBytes: 0,
            )
            as UploadPlan,
    state: state,
    progress: progress,
  );

  test('a job shows a notification and takes it down when it ends', () async {
    final job = work.begin('Backing up your chats');
    job.update(fraction: 0.25);
    await work.settled;

    expect(host.showing, isTrue);
    expect(host.calls.last!.title, 'Backing up your chats');
    expect(host.calls.last!.percent, 25);

    job.end();
    await work.settled;
    expect(host.calls.last, isNull);
    expect(work.current, isNull);
  });

  test(
    'progress that does not move a whole percent is not re-posted',
    () async {
      final job = work.begin('Restoring a backup', fraction: 0);
      for (var i = 0; i < 100; i++) {
        job.update(fraction: 0.1 + i / 100000);
      }
      await work.settled;

      // Begin at 0%, then 10% once — not a hundred re-posts of the same bar.
      expect(host.calls.map((s) => s!.percent), [0, 10]);
    },
  );

  test('indeterminate progress has no percent', () async {
    final job = work.begin('Restoring a backup', fraction: 0.5);
    job.update(indeterminate: true);
    await work.settled;
    expect(host.calls.last!.fraction, isNull);
    expect(host.calls.last!.percent, isNull);
  });

  test('several jobs share one notification until the last ends', () async {
    final backup = work.begin('Backing up your chats', fraction: 0.2);
    final search = work.begin('Preparing', fraction: 0.6, onStop: () {});
    await work.settled;
    expect(host.calls.last!.title, '2 tasks are running');
    expect(host.calls.last!.lines, [
      'Backing up your chats · 20%',
      'Preparing · 60%',
    ]);
    expect(host.calls.last!.percent, 40);
    expect(host.calls.last!.action, isNull, reason: 'whose would it be?');

    backup.end();
    await work.settled;
    expect(host.calls.last!.title, 'Preparing');
    expect(host.calls.last!.lines, isEmpty);
    expect(host.calls.last!.action!.label, 'Cancel');

    search.end();
    await work.settled;
    expect(host.calls.last, isNull);
  });

  test('one that cannot say how far it is leaves no bar for all', () async {
    work
      ..begin('Backing up your chats', fraction: 0.2)
      ..begin('Restoring');
    await work.settled;
    expect(host.calls.last!.percent, isNull);
  });

  test('the button stops the job it belongs to', () async {
    var stopped = 0;
    final job = work.begin('Backing up', onStop: () => stopped++);
    await work.settled;
    host.onAction(host.calls.last!.action!.job + 7);
    expect(stopped, 0);
    host.onAction(host.calls.last!.action!.job);
    expect(stopped, 1);
    job.end();
  });

  test('a download says what it waits for', () async {
    final job = work.beginModelDownload('Small', onStop: () {});
    job.updateDownload(fraction: 0.1, waiting: true);
    await work.settled;
    expect(host.calls.last!.detail, 'Waiting for the network');
    job.updateDownload(fraction: 0.1, waiting: true, forWifi: true);
    await work.settled;
    expect(host.calls.last!.detail, 'Waiting for Wi-Fi');
    job.updateDownload(fraction: 0.2, waiting: false);
    await work.settled;
    expect(host.calls.last!.detail, isNull);
    job.end();
  });

  group('in front and away', () {
    late ValueNotifier<bool> inFront;

    setUp(() {
      inFront = ValueNotifier(true);
      work = BackgroundWork(
        host: host,
        inFront: inFront,
        showAfter: const Duration(milliseconds: 60),
      );
    });
    tearDown(() {
      work.dispose();
      inFront.dispose();
    });

    test('a short job in front shows and says nothing', () async {
      final job = work.begin('Backing up', doneText: 'Done');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      job.end(BackgroundWorkEnd.done);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      await work.settled;
      expect(host.calls, isEmpty);
      expect(host.told, isEmpty);
    });

    test('a longer one is shown after a while', () async {
      final job = work.begin('Backing up', doneText: 'Done');
      await Future<void>.delayed(const Duration(milliseconds: 90));
      await work.settled;
      expect(host.showing, isTrue);
      expect(host.calls.last!.brief, isFalse);
      job.end(BackgroundWorkEnd.done);
      await work.settled;
      expect(host.showing, isFalse);
      expect(host.told, isEmpty, reason: 'the app is open and says it');
    });

    test('leaving asks at once, and says when it is brief', () async {
      work.begin('Backing up');
      inFront.value = false;
      await work.settled;
      expect(host.calls.single!.brief, isTrue);
    });

    test('done is said when the app is away, failed always', () async {
      final job = work.begin('A', doneText: 'A done', link: 'weft://backup');
      final other = work.begin('B', failedText: 'B failed');
      await Future<void>.delayed(const Duration(milliseconds: 90));
      other.end(BackgroundWorkEnd.failed);
      inFront.value = false;
      job.end(BackgroundWorkEnd.done);
      await work.settled;
      expect(host.told, [
        ('B failed', null, null),
        ('A done', null, 'weft://backup'),
      ]);
    });

    test('time ended by the system is said once and asked for again with '
        'the app', () async {
      final job = work.begin('Backing up', tellsPause: true);
      work.begin('Preparing');
      inFront.value = false;
      await work.settled;
      expect(work.keepsRunning, isTrue);

      host.onStopped();
      host.onStopped();
      job.update(fraction: 0.5);
      await work.settled;
      expect(work.keepsRunning, isFalse);
      expect(host.calls, hasLength(1), reason: 'not asked again out there');
      expect(host.told, [
        ('Backing up', 'Paused. Open Sennit to go on.', null),
      ]);

      inFront.value = true;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      await work.settled;
      expect(host.showing, isTrue);
    });

    test('a refusal counts as time ended', () async {
      host.allowed = false;
      work.begin('Preparing');
      inFront.value = false;
      await work.settled;
      expect(work.keepsRunning, isFalse);
      host
        ..allowed = true
        ..onAllowed();
      await work.settled;
      expect(host.showing, isTrue);
      expect(work.keepsRunning, isTrue);
    });

    test('one the system does itself is not shown, only told', () async {
      final job = work.beginModelDownload(
        'Small',
        onStop: () {},
        hosted: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 90));
      inFront.value = false;
      job.end(BackgroundWorkEnd.done);
      await work.settled;
      expect(host.calls, isEmpty);
      expect(host.told.single.$1, 'Small is ready to use');
      expect(host.told.single.$3, 'weft://models');
    });
  });

  test('run ends the job when the body throws', () async {
    await expectLater(
      work.run('Backing up your chats', (_) async => throw StateError('disk')),
      throwsStateError,
    );
    await work.settled;
    expect(work.current, isNull);
    expect(host.calls.last, isNull);
  });

  test(
    'ending a handle twice, or updating it after, changes nothing',
    () async {
      final first = work.begin('Backing up your chats');
      final second = work.begin('Restoring a backup');
      first.end();
      first.end();
      first.update(fraction: 0.9);
      await work.settled;
      expect(work.current!.title, 'Restoring a backup');
      second.end();
    },
  );

  test('a host that fails does not break the job', () async {
    host.failNext = true;
    final result = await work.run('Backing up your chats', (job) async {
      job.update(fraction: 0.5);
      return 'archive';
    });
    await work.settled;
    expect(result, 'archive');
    expect(host.calls.last, isNull);
  });

  test('without a host nothing is posted and jobs still run', () async {
    final bare = BackgroundWork();
    expect(await bare.run('Backing up your chats', (_) async => 7), 7);
    expect(bare.current, isNull);
  });

  group('uploads', () {
    test('one job while anything is unfinished, its bar the average', () async {
      work.reflectUploads([
        upload('a', UploadState.uploading, 0.5),
        upload('b', UploadState.queued, 0),
        upload('c', UploadState.cancelled, 1),
      ]);
      await work.settled;
      expect(host.calls.last!.title, 'Sending 2 attachments');
      expect(host.calls.last!.percent, 25);

      // Uploaded, but its message is not out yet.
      work.reflectUploads([
        upload('a', UploadState.sent, 1),
        upload('b', UploadState.uploading, 0.8),
      ]);
      await work.settled;
      expect(host.calls.last!.title, 'Sending 2 attachments');
      expect(host.calls.last!.percent, 90);

      work.reflectMessages(messages: {'a': true}, offline: false);
      work.reflectUploads([upload('b', UploadState.uploading, 0.8)]);
      await work.settled;
      expect(host.calls.last!.title, 'Sending 1 attachment');
      expect(host.calls.last!.percent, 80);
    });

    test('ends once every upload is sent, failed or cancelled', () async {
      work.reflectUploads([upload('a', UploadState.uploading, 0.1)]);
      await work.settled;
      expect(host.showing, isTrue);

      work.reflectUploads([
        upload('a', UploadState.failed, 0.1),
        upload('b', UploadState.cancelled, 0),
      ]);
      await work.settled;
      expect(host.calls.last, isNull);
    });

    test('a pause is not said while the system sends a large one', () async {
      final inFront = ValueNotifier(false);
      addTearDown(inFront.dispose);
      work = BackgroundWork(
        host: host,
        inFront: inFront,
        showAfter: Duration.zero,
        sentBySystem: NativeBackgroundUploader.isLargeAndSending,
      );
      const film = kBackgroundUploadMinBytes;

      // Still being made ready, which only the app can do.
      work.reflectUploads([upload('a', UploadState.hashing, 0, size: film)]);
      await work.settled;
      host.onStopped();
      await work.settled;
      expect(host.told, hasLength(1));

      host.onAllowed();
      work.reflectUploads([
        upload('a', UploadState.uploading, 0.3, size: film),
        upload('b', UploadState.queued, 0),
      ]);
      await work.settled;
      host.onStopped();
      await work.settled;
      expect(host.told, hasLength(1), reason: 'it goes on without the app');

      host.onAllowed();
      work.reflectUploads([
        upload('a', UploadState.sent, 1, size: film),
        upload('b', UploadState.uploading, 0.1),
      ]);
      await work.settled;
      host.onStopped();
      await work.settled;
      expect(host.told, hasLength(2));
    });

    test('an empty queue starts nothing', () async {
      work.reflectUploads(const []);
      await work.settled;
      expect(host.calls, isEmpty);
    });
  });

  group('IosBackgroundWorkHost', () {
    const channel = MethodChannel(IosBackgroundWorkHost.channelName);
    late List<MethodCall> log;

    setUp(() {
      log = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            log.add(call);
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('begins once however often the status changes, then ends', () async {
      final ios = IosBackgroundWorkHost();
      await ios.show(const BackgroundWorkStatus(title: 'Backing up'));
      await ios.show(
        const BackgroundWorkStatus(title: 'Backing up', fraction: 1),
      );
      await ios.stop();
      await ios.stop();

      expect(log.map((c) => c.method), ['begin', 'update', 'end']);
      expect(log.first.arguments, {
        'title': 'Backing up',
        'detail': '',
        'percent': null,
      });
      expect((log[1].arguments as Map)['percent'], 100);
    });
  });
}
