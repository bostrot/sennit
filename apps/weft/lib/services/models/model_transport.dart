import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// The user cancelled; not an error.
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

class DownloadFailure implements Exception {
  const DownloadFailure(
    this.message, {
    this.offline = false,
    this.temporary = false,
  });

  final String message;

  /// The server was not reached, or the connection broke off: the same
  /// request may work once there is a network again.
  final bool offline;

  /// The server answered, and said it cannot now.
  final bool temporary;

  @override
  String toString() => message;
}

/// Moves one file from a URL to disk. Two implementations: plain HTTP for
/// desktop, and the OS download service for mobile (see
/// `background_transport.dart` for why mobile cannot just use HTTP).
abstract class ModelDownloadTransport {
  /// [headers] are sent with the request.
  ///
  /// Empty for a model file, which is a public URL on a CDN. Not empty for
  /// Matrix media since spec v1.11, which moved every download behind
  /// `Authorization: Bearer` — the media viewer's Save action reuses this
  /// transport, and without the header a saved photo would be a 401 page
  /// written to the user's Downloads folder.
  ///
  /// [requiresWiFi] holds the download until the device is on Wi-Fi, where
  /// the operating system can tell; the plain HTTP transport cannot, and
  /// runs on whatever network there is.
  Future<void> download({
    required Uri url,
    required File target,
    required int expectedBytes,
    required String displayName,
    Map<String, String> headers = const {},
    void Function(int totalOnDisk)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool requiresWiFi = false,
  });

  void dispose() {}
}

/// Streaming HTTP with range-resume.
///
/// Desktop needs no OS service — the process simply keeps running — and this
/// path also serves as the fallback anywhere the plugin cannot. Resume works
/// by asking the server for bytes from wherever the partial file ends, so a
/// killed download continues instead of starting over.
///
/// Android takes this path for models too: the bytes go straight into the
/// file they belong in, so an app the system ended loses nothing, which the
/// system's own transfer service cannot say. [BackgroundWork] keeps it
/// running there.
class HttpModelDownloadTransport implements ModelDownloadTransport {
  HttpModelDownloadTransport({http.Client? httpClient})
    : _http = httpClient ?? http.Client(),
      _ownsClient = httpClient == null;

  /// How long a connection may bring nothing before it counts as broken: a
  /// Wi-Fi network that is gone often says so to nobody.
  static const Duration silence = Duration(seconds: 60);

  /// How much may wait to be written. Without a bound, a network faster than
  /// the storage would fill the memory with the rest of the model.
  static const int _maxUnwritten = 4 * 1024 * 1024;

  final http.Client _http;
  final bool _ownsClient;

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
    await target.parent.create(recursive: true);

    // The catalog size is a hint for progress, not a contract: published
    // sizes drift, and treating a mismatch as corruption would make a good
    // download restart forever.
    final have = target.existsSync() ? target.lengthSync() : 0;
    if (have >= expectedBytes && expectedBytes > 0) return;

    // Asked beside the bytes and not only with them: on a dead connection
    // none come, and Cancel would do nothing until [silence] is over.
    final abort = Completer<void>();
    final watch = shouldContinue == null
        ? null
        : Timer.periodic(const Duration(milliseconds: 500), (_) async {
            if (abort.isCompleted || await shouldContinue()) return;
            if (!abort.isCompleted) abort.complete();
          });
    try {
      await _get(
        http.AbortableRequest('GET', url, abortTrigger: abort.future),
        target: target,
        have: have,
        displayName: displayName,
        headers: headers,
        onBytes: onBytes,
        shouldContinue: shouldContinue,
      );
    } on http.RequestAbortedException {
      throw const DownloadCancelled();
    } finally {
      watch?.cancel();
    }
  }

  Future<void> _get(
    http.Request request, {
    required File target,
    required int have,
    required String displayName,
    required Map<String, String> headers,
    required void Function(int totalOnDisk)? onBytes,
    required Future<bool> Function()? shouldContinue,
  }) async {
    request.headers.addAll(headers);
    if (have > 0) request.headers['range'] = 'bytes=$have-';

    final http.StreamedResponse response;
    try {
      response = await _http.send(request).timeout(silence);
    } on http.RequestAbortedException {
      rethrow;
    } on Exception catch (e) {
      throw DownloadFailure(
        'Could not reach the download server: $e',
        offline: true,
      );
    }

    if (response.statusCode == 416 && have > 0) {
      // Nothing after the bytes already here: an earlier attempt got all of
      // them and stopped before it could say so. Whoever checks the file next
      // (a hash, for an encrypted attachment) decides whether it is whole.
      await response.stream.drain<void>();
      onBytes?.call(have);
      return;
    }
    if (response.statusCode == 200 && have > 0) {
      // Server ignored the range; it is sending the whole file again.
      await target.delete();
      have = 0;
    } else if (response.statusCode != 200 && response.statusCode != 206) {
      throw DownloadFailure(
        '$displayName failed (${response.statusCode})',
        temporary: response.statusCode >= 500 || response.statusCode == 429,
      );
    }

    final sink = target.openWrite(mode: FileMode.append);
    var unwritten = 0;
    try {
      await for (final chunk in response.stream.timeout(silence)) {
        if (shouldContinue != null && !await shouldContinue()) {
          throw const DownloadCancelled();
        }
        sink.add(chunk);
        have += chunk.length;
        unwritten += chunk.length;
        if (unwritten >= _maxUnwritten) {
          await sink.flush();
          unwritten = 0;
        }
        onBytes?.call(have);
      }
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException catch (e) {
      throw DownloadFailure('$displayName broke off: $e', offline: true);
    } on SocketException catch (e) {
      throw DownloadFailure('$displayName broke off: $e', offline: true);
    } on HttpException catch (e) {
      throw DownloadFailure('$displayName broke off: $e', offline: true);
    } on TimeoutException {
      throw DownloadFailure('$displayName broke off', offline: true);
    } finally {
      await sink.close();
    }

    // A stream that ended without error is complete; only an empty file is
    // unambiguously wrong. Comparing against the catalog size would fail a
    // perfectly good download whenever that published number has drifted.
    if (!target.existsSync() || target.lengthSync() == 0) {
      throw DownloadFailure('$displayName produced no data. Retry to resume.');
    }
  }

  @override
  void dispose() {
    if (_ownsClient) _http.close();
  }
}
