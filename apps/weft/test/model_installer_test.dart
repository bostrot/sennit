/// The download state machine behind every on-device model: not installed →
/// downloading → installed, or failed, or back to not installed on a cancel;
/// resuming what is on disk; deleting; and the Wi-Fi-only switch reaching the
/// transport.
library;

import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart'
    show DownloadTask, FileDownloader, Task;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/models/model_catalog.dart';
import 'package:weft/services/models/model_installer.dart';
import 'package:weft/services/models/model_transport.dart';

/// Writes [chunks] bytes in [chunks] steps, unless told to fail or until
/// cancelled; holds before the last step while [hold] is pending.
class _ScriptedTransport implements ModelDownloadTransport {
  _ScriptedTransport({this.fail = false});

  final int chunks = 4;
  final bool fail;
  Completer<void>? hold;

  /// Completes once every chunk before [hold] is on disk. Pumping the event
  /// queue does not wait for real file writes, so a test that cancels
  /// mid-download waits for this instead.
  final held = Completer<void>();
  final requests = <({Uri url, bool wifiOnly})>[];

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
    requests.add((url: url, wifiOnly: requiresWiFi));
    await target.parent.create(recursive: true);
    final done = target.existsSync() ? target.lengthSync() ~/ 10 : 0;
    for (var i = done + 1; i <= chunks; i++) {
      if (i == chunks) {
        if (!held.isCompleted) held.complete();
        await hold?.future;
      }
      if (shouldContinue != null && !await shouldContinue()) {
        throw const DownloadCancelled();
      }
      if (fail && i == chunks) throw const DownloadFailure('server said 500');
      await target.writeAsBytes(List.filled(10, i), mode: FileMode.append);
      onBytes?.call(expectedBytes * i ~/ chunks);
    }
  }

  @override
  void dispose() {}
}

/// Breaks off [failures] times, after ten bytes each with [progress].
class _FlakyTransport implements ModelDownloadTransport {
  _FlakyTransport({
    required this.failures,
    required this.failure,
    this.progress = true,
  });

  int failures;
  final DownloadFailure failure;
  final bool progress;
  final startedAt = <int>[];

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
    final have = target.existsSync() ? target.lengthSync() : 0;
    startedAt.add(have);
    final breaks = failures-- > 0;
    if (breaks && !progress) throw failure;
    final upTo = breaks ? have + 10 : _written.length;
    await target.writeAsBytes(
      _written.sublist(have, upTo),
      mode: FileMode.append,
    );
    onBytes?.call(upTo);
    if (breaks) throw failure;
  }

  @override
  void dispose() {}
}

/// What the plugin still has from an earlier version.
class _OlderDownloads implements FileDownloader {
  _OlderDownloads(this.tasks);

  final List<Task> tasks;
  bool wasReset = false;

  @override
  Future<List<Task>> allTasks({
    String group = FileDownloader.defaultGroup,
    bool includeTasksWaitingToRetry = true,
    bool allGroups = false,
  }) async => wasReset ? const [] : tasks;

  @override
  Future<int> reset({String group = FileDownloader.defaultGroup}) async {
    wasReset = true;
    return tasks.length;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// What the scripted transport writes: ten 1s, ten 2s, ten 3s, ten 4s.
final _written = [for (var i = 1; i <= 4; i++) ...List.filled(10, i)];

/// A model of the catalogue, by id, with one small file of digest [digest].
ModelSpec _specWith(String digest) => ModelSpec(
  id: ModelCatalog.ternaryBonsai2b.id,
  displayName: 'Small',
  description: '',
  maker: 'Someone',
  repo: 'someone/small',
  revision: '0123456789abcdef0123456789abcdef01234567',
  capability: ModelCapability.chat,
  memoryBytes: 0,
  files: [
    ModelFile(
      path: ModelCatalog.ternaryBonsai2b.files.single.name,
      sizeBytes: _written.length,
      sha256: digest,
    ),
  ],
);

final _spec = _specWith(sha256.convert(_written).toString());

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('weft-models-'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<(ModelInstaller, List<ModelPhase>)> installer(
    ModelDownloadTransport transport,
  ) async {
    final installer = ModelInstaller(transport: transport, rootOverride: root);
    final phases = <ModelPhase>[];
    installer.updates.listen((id) {
      if (id != _spec.id) return;
      final phase = installer.stateOf(_spec).phase;
      if (phases.isEmpty || phases.last != phase) phases.add(phase);
    });
    return (installer, phases);
  }

  test('downloads, reports progress, and ends installed', () async {
    final transport = _ScriptedTransport();
    final (models, phases) = await installer(transport);
    final progress = <int>[];
    models.updates.listen(
      (_) => progress.add(models.stateOf(_spec).receivedBytes),
    );

    expect(models.stateOf(_spec).phase, ModelPhase.notInstalled);
    await models.install(_spec);
    await pumpEventQueue();

    expect(phases, [ModelPhase.downloading, ModelPhase.installed]);
    expect(await models.isInstalled(_spec), isTrue);
    expect(progress.where((b) => b > 0), isNotEmpty);
    expect(progress.reduce((a, b) => a > b ? a : b), _spec.totalBytes);
    expect(
      transport.requests.single.url.toString(),
      'https://huggingface.co/someone/small/resolve/'
      '0123456789abcdef0123456789abcdef01234567/${_spec.files.single.name}',
    );
  });

  test('Wi-Fi only reaches the transport, and is off unless asked', () async {
    final transport = _ScriptedTransport();
    final (models, _) = await installer(transport);
    await models.install(_spec, wifiOnly: true);
    await models.delete(_spec);
    await models.install(_spec);
    expect(transport.requests.map((r) => r.wifiOnly), [true, false]);
  });

  test(
    'a cancel goes back to not installed and keeps the partial file',
    () async {
      final transport = _ScriptedTransport()..hold = Completer<void>();
      final (models, phases) = await installer(transport);
      final running = models.install(_spec);
      await transport.held.future;
      expect(models.stateOf(_spec).phase, ModelPhase.downloading);

      models.cancel(_spec);
      transport.hold!.complete();
      await running;
      await pumpEventQueue();

      expect(phases, [ModelPhase.downloading, ModelPhase.notInstalled]);
      expect(await models.isInstalled(_spec), isFalse);
      final partial = await models.fileFor(_spec, _spec.files.single.name);
      expect(partial.existsSync(), isTrue, reason: 'installing again resumes');
      expect(models.stateOf(_spec).isPartial, isTrue);
    },
  );

  test(
    'an unfinished download is found again, and deleted on request',
    () async {
      final (first, _) = await installer(_ScriptedTransport(fail: true));
      await first.install(_spec);
      expect(first.stateOf(_spec).isPartial, isTrue);

      // The next start of the app.
      final (later, _) = await installer(_ScriptedTransport());
      await later.refresh();
      expect(later.stateOf(_spec).phase, ModelPhase.notInstalled);
      expect(later.stateOf(_spec).isPartial, isTrue);
      final file = await later.fileFor(_spec, _spec.files.single.name);
      expect(file.lengthSync(), 30, reason: 'nothing is deleted by itself');

      await later.delete(_spec);
      expect(file.existsSync(), isFalse);
      await later.refresh();
      expect(later.stateOf(_spec).isPartial, isFalse);

      // Neither a model that was never begun nor one that is there has parts.
      await later.install(_spec);
      await later.refresh();
      expect(later.stateOf(_spec).phase, ModelPhase.installed);
      expect(later.stateOf(_spec).isPartial, isFalse);
    },
  );

  test('a failure is reported and a retry finishes the download', () async {
    final (models, phases) = await installer(_ScriptedTransport(fail: true));
    await models.install(_spec);
    await pumpEventQueue();
    expect(models.stateOf(_spec).phase, ModelPhase.failed);
    expect(models.stateOf(_spec).error, 'server said 500');

    final (retry, _) = await installer(_ScriptedTransport());
    await retry.install(_spec);
    expect(retry.stateOf(_spec).phase, ModelPhase.installed);
    expect(phases.first, ModelPhase.downloading);
  });

  test('a second install while one runs is ignored', () async {
    final transport = _ScriptedTransport()..hold = Completer<void>();
    final (models, _) = await installer(transport);
    final first = models.install(_spec);
    await pumpEventQueue();
    await models.install(_spec);
    transport.hold!.complete();
    await first;
    expect(transport.requests, hasLength(1));
  });

  test('delete removes the files and the installed state', () async {
    final (models, _) = await installer(_ScriptedTransport());
    await models.install(_spec);
    await models.delete(_spec);
    expect(models.stateOf(_spec).phase, ModelPhase.notInstalled);
    expect(await models.isInstalled(_spec), isFalse);
    expect((await models.directoryFor(_spec)).existsSync(), isFalse);
  });

  test('refresh finds a model installed in an earlier run', () async {
    final (first, _) = await installer(_ScriptedTransport());
    await first.install(_spec);
    final (later, _) = await installer(_ScriptedTransport());
    expect(later.stateOf(_spec).phase, ModelPhase.notInstalled);
    await later.refresh();
    expect(later.stateOf(_spec).phase, ModelPhase.installed);
  });

  group('a download that was interrupted', () {
    ModelInstaller plain(
      ModelDownloadTransport transport, {
      Future<bool> Function()? metered,
      bool systemDownloads = false,
    }) => ModelInstaller(
      transport: transport,
      rootOverride: root,
      metered: metered,
      systemDownloads: systemDownloads,
      retryAfter: const Duration(milliseconds: 10),
    );

    File wanted() => File('${root.path}/${_spec.id}/.wanted');

    // [resumeWanted] looks through the real catalogue, whose model this
    // stands in for: what counts is what was asked for, not the check.
    test('goes on with the next start, unless it was cancelled', () async {
      final transport = _ScriptedTransport()..hold = Completer<void>();
      final first = plain(transport);
      final run = first.install(_spec, wifiOnly: true);
      await transport.held.future;
      expect(wanted().readAsStringSync(), 'wifi');
      first.suspend();
      transport.hold!.complete();
      await run;
      expect(first.stateOf(_spec).phase, ModelPhase.notInstalled);
      expect(wanted().existsSync(), isTrue);

      final next = _ScriptedTransport();
      await plain(next).resumeWanted();
      expect(next.requests.single.wifiOnly, isTrue);

      final third = _ScriptedTransport()..hold = Completer<void>();
      final cancelled = plain(third);
      final again = cancelled.install(_spec);
      await third.held.future;
      cancelled.cancel(_spec);
      third.hold!.complete();
      await again;
      expect(wanted().existsSync(), isFalse);
      final none = _ScriptedTransport();
      await plain(none).resumeWanted();
      expect(none.requests, isEmpty);
    });

    test('waits for the network and keeps what it has', () async {
      final transport = _FlakyTransport(
        failures: 3,
        failure: const DownloadFailure('gone', offline: true),
      );
      final models = plain(transport);
      final waits = <ModelWait>{};
      models.updates.listen((_) => waits.add(models.stateOf(_spec).wait));
      await models.install(_spec);
      expect(models.stateOf(_spec).phase, ModelPhase.installed);
      expect(waits, contains(ModelWait.network));
      expect(transport.startedAt, [0, 10, 20, 30]);
      expect(wanted().existsSync(), isFalse);
    });

    test('gives up on a server that keeps refusing', () async {
      final transport = _FlakyTransport(
        failures: 100,
        progress: false,
        failure: const DownloadFailure('503', temporary: true),
      );
      final models = plain(transport);
      await models.install(_spec);
      expect(models.stateOf(_spec).phase, ModelPhase.failed);
      expect(transport.startedAt, hasLength(5));
      expect(wanted().existsSync(), isFalse);
    });

    test('waits for Wi-Fi where it was asked to', () async {
      final transport = _ScriptedTransport();
      final models = plain(transport, metered: () async => true);
      final run = models.install(_spec, wifiOnly: true);
      while (models.stateOf(_spec).wait != ModelWait.wifi) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(transport.requests, isEmpty);
      models.cancel(_spec);
      await run;
      expect(models.stateOf(_spec).phase, ModelPhase.notInstalled);
    });

    test('of an earlier version goes on by itself', () async {
      final older = _OlderDownloads([
        for (final (id, wifi) in [
          (ModelCatalog.ternaryBonsai2b.id, true),
          ('no-longer-there', false),
        ])
          DownloadTask(
            url: 'https://example.org/model',
            directory: 'models/$id',
            requiresWiFi: wifi,
          ),
      ]);
      final transport = _ScriptedTransport(fail: true);
      final (models, _) = await installer(transport);
      await models.adoptOlder(older);
      expect(older.wasReset, isTrue);
      await models.resumeWanted();
      expect(transport.requests.single.wifiOnly, isTrue);
      expect(
        transport.requests.single.url,
        ModelCatalog.ternaryBonsai2b.urlOf(
          ModelCatalog.ternaryBonsai2b.files.single,
        ),
      );
    });

    test('cancelled in one window is not begun again by another', () async {
      final transport = _ScriptedTransport()..hold = Completer();
      final (first, _) = await installer(transport);
      final running = first.install(_spec);
      await transport.held.future;
      final other = _ScriptedTransport();
      final (second, _) = await installer(other);
      final waiting = second.install(_spec);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      first.cancel(_spec);
      transport.hold!.complete();
      await running;
      await waiting;
      expect(other.requests, isEmpty);
      expect(second.stateOf(_spec).phase, ModelPhase.notInstalled);
    });

    test('is never fetched by two at once', () async {
      final transport = _ScriptedTransport()..hold = Completer<void>();
      final app = plain(transport);
      final first = app.install(_spec);
      await transport.held.future;

      final other = _ScriptedTransport();
      final headless = plain(other);
      final second = headless.install(_spec);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(other.requests, isEmpty);

      transport.hold!.complete();
      await Future.wait([first, second]);
      expect(other.requests, isEmpty, reason: 'the first one finished it');
      expect(headless.stateOf(_spec).phase, ModelPhase.installed);
    });
  });

  group('a pinned digest', () {
    test('that matches installs the model', () async {
      final spec = _spec;
      final (models, _) = await installer(_ScriptedTransport());
      await models.install(spec);
      expect(models.stateOf(spec).phase, ModelPhase.installed);
      expect(await models.isInstalled(spec), isTrue);
    });

    test('that does not match fails and removes the file', () async {
      final spec = _specWith(sha256.convert([0]).toString());
      final (models, _) = await installer(_ScriptedTransport());
      await models.install(spec);
      expect(models.stateOf(spec).phase, ModelPhase.failed);
      // No English text of its own: the card shows its localised failure.
      expect(models.stateOf(spec).error, isNull);
      expect(await models.isInstalled(spec), isFalse);
      expect(
        (await models.fileFor(spec, spec.files.single.name)).existsSync(),
        isFalse,
      );
    });
  });

  test('every model is pinned to a commit and a digest', () {
    for (final spec in ModelCatalog.all) {
      expect(spec.repo, matches(RegExp(r'^[\w.-]+/[\w.-]+$')));
      expect(spec.revision, matches(RegExp(r'^[0-9a-f]{40}$')));
      expect(spec.maker, isNotEmpty);
      expect(spec.licence, isNotNull);
      for (final file in spec.files) {
        expect(file.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(file.sizeBytes, greaterThan(0));
      }
      expect(ModelCatalog.byId(spec.id), same(spec));
    }
    expect(ModelCatalog.bonsai8b.totalBytes, 1158654496);
  });

  test('models installed by earlier versions are still found', () {
    // The folder is the id and the file its name: neither may change.
    expect(
      {
        for (final spec in ModelCatalog.all)
          spec.id: [for (final file in spec.files) file.name],
      },
      {
        'minilm-l6-v2': ['model_quantized.onnx', 'vocab.txt'],
        'cohere-transcribe-2-nano-q5k': ['cohere-transcribe-2-nano-q5_k.gguf'],
        'whisper-small-q5': ['ggml-small-q5_1.bin'],
        'whisper-base-q5': ['ggml-base-q5_1.bin'],
        'bonsai-8b-q1': ['Bonsai-8B-Q1_0.gguf'],
        'ternary-bonsai-2-2b-q2': ['Ternary-Bonsai-2-2B-Q2_0.gguf'],
      },
    );
  });
}
