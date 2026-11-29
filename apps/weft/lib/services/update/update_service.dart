import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_update.dart';

/// Reads the release page.
class UpdateChecker {
  UpdateChecker({http.Client? client, this.api = kReleasesApi})
    : _client = client ?? http.Client();

  final http.Client _client;
  final String api;

  /// Every release, newest first. Throws on a network or server failure.
  Future<List<UpdateRelease>> releases() async {
    final response = await _client
        .get(
          Uri.parse(api),
          headers: const {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException('releases: ${response.statusCode}');
    }
    return parseReleases(jsonDecode(response.body));
  }

  /// The App Store's version of the iPhone and Mac app, from Apple's public
  /// lookup, or null when it has none.
  Future<({AppVersion version, Uri page})?> appStoreVersion() async {
    final response = await _client
        .get(
          Uri.parse(
            'https://itunes.apple.com/lookup?bundleId=com.bostrot.weft',
          ),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException('lookup: ${response.statusCode}');
    }
    final results = (jsonDecode(response.body) as Map)['results'];
    if (results is! List || results.isEmpty) return null;
    final first = results.first as Map;
    final version = AppVersion.tryParse('${first['version']}');
    final page = first['trackViewUrl'];
    if (version == null || page is! String) return null;
    return (version: version, page: Uri.parse(page));
  }
}

/// Why an update stopped.
enum UpdateError {
  /// GitHub could not be reached, or the download broke off.
  network,

  /// The file was not what the release said it was, and was deleted.
  checksum,

  /// The release has nothing for this platform or architecture.
  noAsset,

  /// Android needs "install unknown apps" allowed for Sennit first.
  permission,

  /// Sennit cannot write where it is installed; the download was opened
  /// for the user to move instead.
  notWritable,

  /// The installer or the replacement failed.
  install,
}

class UpdateException implements Exception {
  const UpdateException(this.error, [this.detail = '']);
  final UpdateError error;
  final String detail;

  @override
  String toString() =>
      'UpdateException($error${detail.isEmpty ? '' : ': $detail'})';
}

/// Downloads a release file and keeps it only when its SHA-256 matches the
/// digest GitHub published for it.
class UpdateDownloader {
  UpdateDownloader({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// Writes [asset] into [directory], reporting `(received, total)`; returns
  /// the verified file. A mismatch deletes what was written and throws
  /// [UpdateError.checksum].
  Future<File> download(
    UpdateAsset asset,
    Directory directory, {
    void Function(int received, int total)? onProgress,
  }) async {
    if (asset.sha256 == null) {
      throw const UpdateException(UpdateError.checksum, 'no digest');
    }
    await directory.create(recursive: true);
    final target = File(p.join(directory.path, asset.name));
    final partial = File('${target.path}.part');
    final http.StreamedResponse response;
    try {
      response = await _client.send(http.Request('GET', asset.url));
    } on Object catch (error) {
      throw UpdateException(UpdateError.network, '$error');
    }
    if (response.statusCode != 200) {
      throw UpdateException(UpdateError.network, '${response.statusCode}');
    }
    final total = response.contentLength ?? asset.size;
    final digest = _DigestSink();
    final hash = sha256.startChunkedConversion(digest);
    final out = partial.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream) {
        hash.add(chunk);
        out.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
    } on Object catch (error) {
      await out.close();
      await _delete(partial);
      throw UpdateException(UpdateError.network, '$error');
    }
    await out.close();
    hash.close();
    if (!checksumMatches(asset, digest.value!)) {
      await _delete(partial);
      throw const UpdateException(UpdateError.checksum);
    }
    await _delete(target);
    return partial.rename(target.path);
  }

  static Future<void> _delete(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } on Object {
      // A stray file in the temporary directory is the OS's to clear.
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Hands a verified file to whatever installs it on this platform.
///
/// The desktop paths replace the running copy from a small script that
/// waits for this process to exit, so the files are never swapped under a
/// running app; the caller exits right after.
class DesktopUpdateInstaller {
  DesktopUpdateInstaller({
    String? executable,
    int? processId,
    this.run = Process.run,
    this.start = Process.start,
  }) : executable = executable ?? Platform.resolvedExecutable,
       processId = processId ?? pid;

  final String executable;
  final int processId;
  final Future<ProcessResult> Function(String, List<String>) run;
  final Future<Process> Function(String, List<String>, {ProcessStartMode mode})
  start;

  /// `…/Sennit.app`, for the running macOS app.
  String get macAppBundle {
    final index = executable.indexOf('.app/Contents/MacOS/');
    return index < 0 ? '' : executable.substring(0, index + 4);
  }

  /// Unpacks the macOS zip, checks that the app in it is validly signed by
  /// the same team as this one, and leaves a script ready that swaps it in
  /// once Sennit has quit. Gatekeeper checks it again on its first start:
  /// what a sandboxed app writes is quarantined.
  ///
  /// The release-page app is sandboxed, and a sandboxed app cannot write to
  /// /Applications: there the verified app is shown in Finder instead, for
  /// the user to drag over the old one, and [stagedApp] says where it is.
  Future<void> prepareMac(File zip) async {
    final stage = Directory(p.join(zip.parent.path, 'stage'));
    if (stage.existsSync()) await stage.delete(recursive: true);
    await _ok(await run('/usr/bin/ditto', ['-x', '-k', zip.path, stage.path]));
    final apps = stage.listSync().whereType<Directory>().where(
      (d) => d.path.endsWith('.app'),
    );
    if (apps.isEmpty) {
      throw const UpdateException(UpdateError.install, 'no app');
    }
    final fresh = apps.first.path;
    await _ok(
      await run('/usr/bin/codesign', ['--verify', '--deep', '--strict', fresh]),
      error: UpdateError.checksum,
    );
    final mine = await _team(macAppBundle);
    if (mine != null && mine != await _team(fresh)) {
      throw const UpdateException(UpdateError.checksum, 'team');
    }
    final target = macAppBundle;
    stagedApp = fresh;
    if (target.isEmpty || !_writable(p.dirname(target))) {
      await run('/usr/bin/open', ['-R', fresh]);
      return;
    }
    _pending = [
      '/bin/sh',
      '-c',
      'while kill -0 $processId 2>/dev/null; do sleep 0.2; done; '
          'mv ${_sh(target)} ${_sh('$target.old')} && '
          'if mv ${_sh(fresh)} ${_sh(target)}; then rm -rf ${_sh('$target.old')}; '
          'else mv ${_sh('$target.old')} ${_sh(target)}; fi; '
          'open ${_sh(target)}',
    ];
  }

  /// Unpacks the Windows zip next to it and leaves a script ready that
  /// copies it over the install folder once Sennit has quit, then starts it.
  Future<void> prepareWindows(File zip) async {
    final stage = p.join(zip.parent.path, 'stage');
    await _ok(
      await run('powershell', [
        '-NoProfile',
        '-Command',
        'Expand-Archive -LiteralPath ${_ps(zip.path)} '
            '-DestinationPath ${_ps(stage)} -Force',
      ]),
    );
    final exeName = p.basename(executable);
    if (!File(p.join(stage, exeName)).existsSync()) {
      throw const UpdateException(UpdateError.install, 'no executable');
    }
    final dir = p.dirname(executable);
    if (!_writable(dir)) {
      await run('explorer', ['/select,', zip.path]);
      throw const UpdateException(UpdateError.notWritable);
    }
    final script = File(p.join(zip.parent.path, 'update.ps1'));
    await script.writeAsString(
      'while (Get-Process -Id $processId -ErrorAction SilentlyContinue) '
      '{ Start-Sleep -Milliseconds 300 }\n'
      'Copy-Item -Path ${_ps(p.join(stage, '*'))} '
      '-Destination ${_ps(dir)} -Recurse -Force\n'
      'Remove-Item -LiteralPath ${_ps(stage)} -Recurse -Force\n'
      'Start-Process -FilePath ${_ps(executable)}\n',
    );
    _pending = [
      'powershell',
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      script.path,
    ];
  }

  /// Puts the new AppImage where the running one is. Linux lets a running
  /// file be replaced; the old one stays open until Sennit quits.
  Future<void> prepareAppImage(File image, String appImagePath) async {
    if (!_writable(p.dirname(appImagePath))) {
      throw const UpdateException(UpdateError.notWritable);
    }
    final next = File('$appImagePath.new');
    await image.copy(next.path);
    await _ok(await run('chmod', ['755', next.path]));
    await next.rename(appImagePath);
    _pending = [appImagePath];
  }

  List<String>? _pending;

  /// The verified macOS app, when [prepareMac] could not swap it in itself.
  String? stagedApp;

  /// Whether a prepared update is waiting for [restart].
  bool get ready => _pending != null;

  /// Starts the prepared script and quits, which is what lets it run.
  Future<void> restart() async {
    final command = _pending;
    if (command == null) return;
    await start(
      command.first,
      command.skip(1).toList(),
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  Future<String?> _team(String app) async {
    if (app.isEmpty) return null;
    final result = await run('/usr/bin/codesign', ['-dv', app]);
    final match = RegExp(
      r'^TeamIdentifier=(\w+)$',
      multiLine: true,
    ).firstMatch('${result.stderr}');
    return match?[1];
  }

  static Future<void> _ok(
    ProcessResult result, {
    UpdateError error = UpdateError.install,
  }) async {
    if (result.exitCode != 0) {
      throw UpdateException(error, '${result.stderr}'.trim());
    }
  }

  static bool _writable(String dir) {
    final probe = File(
      p.join(dir, '.sennit-update-${DateTime.now().microsecondsSinceEpoch}'),
    );
    try {
      probe.writeAsStringSync('');
      probe.deleteSync();
      return true;
    } on Object {
      return false;
    }
  }

  static String _sh(String value) => "'${value.replaceAll("'", r"'\''")}'";
  static String _ps(String value) => "'${value.replaceAll("'", "''")}'";
}

/// The architecture name release files use.
String releaseArch() {
  final version = Platform.version.toLowerCase();
  return version.contains('arm64') || version.contains('aarch64')
      ? 'arm64'
      : 'x64';
}

/// Whether [now] is at least [interval] after [lastMs].
bool checkDue(int? lastMs, DateTime now, Duration interval) =>
    lastMs == null ||
    now.difference(DateTime.fromMillisecondsSinceEpoch(lastMs)) >= interval;
