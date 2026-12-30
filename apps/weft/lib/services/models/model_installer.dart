import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:background_downloader/background_downloader.dart'
    show FileDownloader;
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_store/weft_store.dart' show withFileLock;

import '../background/background_work.dart';
import 'background_transport.dart';
import 'model_catalog.dart';
import 'model_transport.dart';

/// Where a model currently stands.
enum ModelPhase { notInstalled, downloading, installed, failed }

/// What a download under way is waiting for. It goes on by itself.
enum ModelWait { none, network, wifi }

class ModelState {
  const ModelState({
    required this.phase,
    this.receivedBytes = 0,
    this.error,
    this.isPartial = false,
    this.wait = ModelWait.none,
  });

  final ModelPhase phase;
  final ModelWait wait;
  final int receivedBytes;
  final String? error;

  /// Whether a download that did not finish left something on the device.
  /// Installing again goes on from there, and deleting frees the space.
  final bool isPartial;
}

/// Downloads, tracks and removes on-device models.
///
/// Installed-ness is derived from the files themselves — right name, right
/// size, on disk — rather than a registry that can drift from reality. A
/// half-finished download therefore shows as not installed, and installing
/// again resumes from the bytes already present.
///
/// That a download is still *wanted* is a file too, [_wanted]: written when
/// the user asks for the model, gone when they cancel or it is there. Whoever
/// starts next — the app, or on Android a job of the system's with the app
/// closed — goes on from it with [resumeWanted].
class ModelInstaller {
  ModelInstaller({
    ModelDownloadTransport? transport,
    Directory? rootOverride,
    BackgroundWork? work,
    bool? systemDownloads,
    Future<bool> Function()? metered,
    this.retryAfter = const Duration(seconds: 2),
    this.serviceWait = const Duration(minutes: 2),
  }) : _systemDownloads = systemDownloads ?? Platform.isIOS,
       _transport =
           transport ??
           (Platform.isIOS
               ? BackgroundModelDownloadTransport()
               : HttpModelDownloadTransport()),
       _rootOverride = rootOverride,
       _work = work,
       _metered = metered ?? (() async => false);

  final ModelDownloadTransport _transport;
  final Directory? _rootOverride;

  /// Shows the download and keeps it running when the app is left.
  final BackgroundWork? _work;

  /// Whether the system itself moves the bytes, with or without the app, and
  /// waits for a network: an iPhone. Elsewhere all of that happens here.
  final bool _systemDownloads;

  /// Whether the network costs the user per byte.
  final Future<bool> Function() _metered;

  /// The wait after a first broken connection; doubles up to a minute.
  final Duration retryAfter;

  /// How long a download without a network holds on to the foreground
  /// service. After that it waits without one.
  final Duration serviceWait;

  /// Tries for a server that answers but cannot serve, before giving up.
  static const int _serverTries = 5;

  final Map<String, ModelState> _states = {};
  final Set<String> _cancelRequested = {};

  /// Set by [suspend]: whoever runs next goes on.
  bool _suspended = false;
  final _controller = StreamController<String>.broadcast();

  /// Emits a model id whenever its state changes.
  Stream<String> get updates => _controller.stream;

  Future<Directory> _root() async {
    if (_rootOverride != null) return _rootOverride;
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'models'));
  }

  Future<Directory> directoryFor(ModelSpec spec) async =>
      Directory(p.join((await _root()).path, spec.id));

  /// Absolute path of one of the model's files, for whatever runtime loads it.
  Future<File> fileFor(ModelSpec spec, String name) async =>
      File(p.join((await directoryFor(spec)).path, name));

  ModelState stateOf(ModelSpec spec) =>
      _states[spec.id] ?? const ModelState(phase: ModelPhase.notInstalled);

  /// Checks the disk and settles each model's state. Call once at screen open.
  Future<void> refresh() async {
    for (final spec in ModelCatalog.all) {
      if (stateOf(spec).phase == ModelPhase.downloading) continue;
      if (await isInstalled(spec)) {
        _set(spec.id, const ModelState(phase: ModelPhase.installed));
      } else {
        await _setMissing(spec, ModelPhase.notInstalled);
      }
    }
  }

  /// Settles [spec], which is not installed, and says whether some of it is
  /// on the device.
  Future<void> _setMissing(
    ModelSpec spec,
    ModelPhase phase, {
    String? error,
  }) async {
    final folder = await directoryFor(spec);
    final isPartial =
        folder.existsSync() &&
        folder.listSync().any(
          (entry) =>
              entry is File &&
              !p.basename(entry.path).startsWith('.') &&
              entry.lengthSync() > 0,
        );
    _set(spec.id, ModelState(phase: phase, error: error, isPartial: isPartial));
  }

  /// Marker written once every file has landed.
  ///
  /// Installed-ness cannot be "file size equals the catalog number": those
  /// numbers are published metadata that drifts, and a single byte of
  /// disagreement would make a perfectly good model look permanently missing.
  /// The transport already knows when a transfer completed, so that verdict is
  /// recorded here instead.
  Future<File> _marker(ModelSpec spec) async =>
      File(p.join((await directoryFor(spec)).path, '.installed'));

  Future<bool> isInstalled(ModelSpec spec) async {
    if (!(await _marker(spec)).existsSync()) return false;
    for (final file in spec.files) {
      final target = await fileFor(spec, file.name);
      // Non-empty rather than exactly-sized: the marker is the authority.
      if (!target.existsSync() || target.lengthSync() == 0) return false;
    }
    return true;
  }

  /// Says that the user wants the model, until it is there or they cancel.
  /// Holds whether it waits for Wi-Fi.
  Future<File> _wanted(ModelSpec spec) async =>
      File(p.join((await directoryFor(spec)).path, '.wanted'));

  /// Takes over what a version up to 1.0.53 was downloading when it was
  /// updated. Those ran in the plugin's own group and left no [_wanted].
  ///
  /// They start again from zero: the plugin keeps the bytes in a file of its
  /// own, and one still going would write to the same file as this.
  Future<void> adoptOlder(FileDownloader files) async {
    for (final task in await files.allTasks()) {
      for (final spec in ModelCatalog.all) {
        if (task.directory != p.join('models', spec.id)) continue;
        final wanted = await _wanted(spec);
        if (wanted.existsSync() || await isInstalled(spec)) continue;
        await wanted.parent.create(recursive: true);
        await wanted.writeAsString(
          task.requiresWiFi ? 'wifi' : 'any',
          flush: true,
        );
      }
    }
    await files.reset();
  }

  /// Goes on with every download that was begun and neither finished nor
  /// cancelled, and completes when none is left running.
  Future<void> resumeWanted() async {
    final runs = <Future<void>>[];
    for (final spec in ModelCatalog.all) {
      final wanted = await _wanted(spec);
      if (!wanted.existsSync()) continue;
      if (await isInstalled(spec)) {
        _set(spec.id, const ModelState(phase: ModelPhase.installed));
        await wanted.delete();
        continue;
      }
      runs.add(install(spec, wifiOnly: wanted.readAsStringSync() == 'wifi'));
    }
    await _planLater();
    await Future.wait(runs);
  }

  /// Tells the system what is still to do, should the app not get to it.
  Future<void> _planLater() async {
    final work = _work;
    if (work == null || _systemDownloads) return;
    var pending = false;
    var wifiOnly = true;
    for (final spec in ModelCatalog.all) {
      final wanted = await _wanted(spec);
      if (!wanted.existsSync()) continue;
      pending = true;
      if (wanted.readAsStringSync() != 'wifi') wifiOnly = false;
    }
    await work.resumeLater(pending: pending, wifiOnly: pending && wifiOnly);
  }

  Future<void> _forget(ModelSpec spec) async {
    final wanted = await _wanted(spec);
    if (wanted.existsSync()) await wanted.delete();
    await _planLater();
  }

  /// Downloads [spec], resuming what is already on disk.
  ///
  /// With [wifiOnly] the download waits until the phone is on Wi-Fi; a
  /// desktop cannot tell and uses whatever network there is.
  ///
  /// Without a network it waits and goes on by itself.
  Future<void> install(ModelSpec spec, {bool wifiOnly = false}) async {
    if (stateOf(spec).phase == ModelPhase.downloading) return;
    _cancelRequested.remove(spec.id);
    _set(spec.id, const ModelState(phase: ModelPhase.downloading));

    final run = _ModelRun(
      _work,
      spec,
      hosted: !_systemDownloads,
      holdFor: serviceWait,
      onStop: () => cancel(spec),
    );
    try {
      final wanted = await _wanted(spec);
      await wanted.parent.create(recursive: true);
      await wanted.writeAsString(wifiOnly ? 'wifi' : 'any', flush: true);
      await _planLater();

      // One at a time on these files: on Android the app may be opened while
      // the system has the same download running without it.
      final folder = await directoryFor(spec);
      await withFileLock(
        p.join(folder.parent.path, '.${spec.id}.lock'),
        () => _fetchAll(spec, run, wifiOnly: wifiOnly),
        patience: const Duration(days: 1),
      );
      _set(spec.id, const ModelState(phase: ModelPhase.installed));
      await _forget(spec);
      run.end(BackgroundWorkEnd.done);
    } on _Suspended {
      await _setMissing(spec, ModelPhase.notInstalled);
      run.end(BackgroundWorkEnd.quiet);
    } on DownloadCancelled {
      // Partial files stay on disk deliberately: installing again resumes.
      await _forget(spec);
      await _setMissing(spec, ModelPhase.notInstalled);
      run.end(BackgroundWorkEnd.quiet);
    } on _ChecksumMismatch {
      // No text of its own: the card says the download failed, in the
      // reader's language, and installing again starts from zero.
      await _fail(spec, run);
    } on DownloadFailure catch (e) {
      await _fail(spec, run, error: e.message);
    } on Object catch (e) {
      // Whatever it is: a card must never say "downloading" for ever.
      await _fail(spec, run, error: '$e');
    }
  }

  Future<void> _fail(ModelSpec spec, _ModelRun run, {String? error}) async {
    await _forget(spec);
    await _setMissing(spec, ModelPhase.failed, error: error);
    run.end(BackgroundWorkEnd.failed);
  }

  Future<void> _fetchAll(
    ModelSpec spec,
    _ModelRun run, {
    required bool wifiOnly,
  }) async {
    // Whoever held the lock may have finished it.
    if (await isInstalled(spec)) return;
    // Or it was cancelled there, in another window.
    if (!(await _wanted(spec)).existsSync()) throw const DownloadCancelled();

    // Bytes already on disk from earlier files count toward progress, so a
    // resumed install does not appear to start from zero.
    var completedBytes = 0;
    void at(int bytes, {ModelWait wait = ModelWait.none}) {
      run.at(spec.totalBytes == 0 ? null : bytes / spec.totalBytes, wait);
      _set(
        spec.id,
        ModelState(
          phase: ModelPhase.downloading,
          receivedBytes: bytes,
          wait: wait,
        ),
      );
    }

    for (final file in spec.files) {
      final target = await fileFor(spec, file.name);
      if (!target.existsSync() || target.lengthSync() < file.sizeBytes) {
        await _fetch(
          spec,
          file,
          target,
          wifiOnly: wifiOnly,
          at: (bytes, wait) => at(completedBytes + bytes, wait: wait),
        );
      }
      // Also for one that was all there: the app may have been closed
      // between the last byte and the check.
      await _verify(file, target);
      completedBytes += file.sizeBytes;
      at(completedBytes);
    }

    await (await _marker(spec)).writeAsString(DateTime.now().toIso8601String());
  }

  /// Gets one file, however often the network goes away meanwhile.
  Future<void> _fetch(
    ModelSpec spec,
    ModelFile file,
    File target, {
    required bool wifiOnly,
    required void Function(int bytes, ModelWait wait) at,
  }) async {
    int onDisk() => target.existsSync() ? target.lengthSync() : 0;
    var broken = 0;
    var refused = 0;
    while (true) {
      _checkWanted(spec);
      if (!_systemDownloads && wifiOnly && await _metered()) {
        at(onDisk(), ModelWait.wifi);
        await _pause(spec, const Duration(seconds: 10));
        continue;
      }

      var leftWifi = false;
      final sinceLooked = Stopwatch()..start();
      try {
        await _transport.download(
          url: spec.urlOf(file),
          target: target,
          expectedBytes: file.sizeBytes,
          displayName: spec.displayName,
          onBytes: (received) {
            broken = refused = 0;
            at(received, ModelWait.none);
          },
          shouldContinue: () async {
            if (_suspended || _cancelRequested.contains(spec.id)) return false;
            if (_systemDownloads ||
                !wifiOnly ||
                sinceLooked.elapsed < const Duration(seconds: 5)) {
              return true;
            }
            sinceLooked.reset();
            return !(leftWifi = await _metered());
          },
          requiresWiFi: wifiOnly,
        );
        return;
      } on DownloadCancelled {
        if (!leftWifi) {
          _checkWanted(spec);
          rethrow;
        }
      } on DownloadFailure catch (e) {
        if (_systemDownloads || !(e.offline || e.temporary)) rethrow;
        if (e.temporary && ++refused >= _serverTries) rethrow;
        at(onDisk(), ModelWait.network);
        await _pause(spec, retryAfter * (1 << broken.clamp(0, 5)));
        broken++;
      }
    }
  }

  void _checkWanted(ModelSpec spec) {
    if (_suspended) throw const _Suspended();
    if (_cancelRequested.contains(spec.id)) throw const DownloadCancelled();
  }

  /// Waits [time], or until the download is no longer wanted.
  Future<void> _pause(ModelSpec spec, Duration time) async {
    const step = Duration(milliseconds: 500);
    for (var left = time; left > Duration.zero; left -= step) {
      _checkWanted(spec);
      await Future<void>.delayed(left < step ? left : step);
    }
  }

  /// Checks a finished file against its pinned digest. A mismatch deletes
  /// it, so installing again starts over rather than resuming a bad file.
  Future<void> _verify(ModelFile file, File target) async {
    final path = target.path;
    final actual = await Isolate.run(
      () async => (await sha256.bind(File(path).openRead()).first).toString(),
    );
    if (actual == file.sha256) return;
    await target.delete();
    throw const _ChecksumMismatch();
  }

  void cancel(ModelSpec spec) => _cancelRequested.add(spec.id);

  /// Stops every download where it is, still wanted, for whoever goes on.
  void suspend() => _suspended = true;

  Future<void> delete(ModelSpec spec) async {
    final dir = await directoryFor(spec);
    if (dir.existsSync()) await dir.delete(recursive: true);
    await _planLater();
    _set(spec.id, const ModelState(phase: ModelPhase.notInstalled));
  }

  void _set(String id, ModelState state) {
    _states[id] = state;
    if (!_controller.isClosed) _controller.add(id);
  }

  Future<void> dispose() async {
    _transport.dispose();
    await _controller.close();
  }
}

/// One download as a job of [BackgroundWork]'s.
///
/// Gives the job up when the network stays away for [ModelInstaller]'s
/// `serviceWait`, and takes a new one with the next byte: nothing is running
/// meanwhile that a service would have to keep alive.
class _ModelRun {
  _ModelRun(
    this._work,
    this._spec, {
    required this.hosted,
    required this.holdFor,
    required this.onStop,
  }) {
    _job = _begin();
  }

  final BackgroundWork? _work;
  final ModelSpec _spec;
  final bool hosted;
  final Duration holdFor;
  final void Function() onStop;

  BackgroundWorkHandle? _job;
  double? _fraction;
  Stopwatch? _waiting;

  BackgroundWorkHandle? _begin() => _work?.beginModelDownload(
    _spec.displayName,
    fraction: _fraction,
    onStop: onStop,
    hosted: hosted,
  );

  /// How far it is, and what it waits for.
  void at(double? fraction, ModelWait wait) {
    _fraction = fraction;
    if (wait == ModelWait.none) {
      _waiting = null;
      _job ??= _begin();
      _job?.updateDownload(fraction: fraction, waiting: false);
      return;
    }
    final waiting = _waiting ??= Stopwatch()..start();
    if (waiting.elapsed >= holdFor) {
      _job?.end();
      _job = null;
    }
    _job?.updateDownload(
      fraction: fraction,
      waiting: true,
      forWifi: wait == ModelWait.wifi,
    );
  }

  void end(BackgroundWorkEnd how) => _job?.end(how);
}

class _Suspended implements Exception {
  const _Suspended();
}

class _ChecksumMismatch implements Exception {
  const _ChecksumMismatch();
}
