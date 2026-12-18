/// Materialising a received attachment as a real file on disk.
///
/// The viewer needs this three times over and for three different reasons: a
/// video player wants a path rather than a `Uint8List`, the OS share sheet wants
/// a file it can hand to another app, and Save wants something to copy. Doing it
/// once and caching under app support is what keeps tapping Share after Save
/// from downloading a 200 MB film twice.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../data/chat_repository.dart';
import '../models/background_transport.dart';
import '../models/model_transport.dart';

/// Thrown when an attachment's bytes cannot be produced at all.
///
/// Distinct from a download *failure*: this is the undecryptable photo, the
/// redacted event, the demo fixture that never had bytes. [message] is written
/// for the user, because the only thing the viewer can do with it is say so.
class MediaUnavailableException implements Exception {
  const MediaUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A name to write [message]'s attachment under.
///
/// A sender who wrote [WeftMessage.attachmentName] said what the file is called,
/// and that is the answer — the whole reason MSC2530 splits the key. It is still
/// run through [_sanitise] and [p.basename] rather than trusted onto the disk:
/// the name arrives from whatever client or bridge sent the event, and
/// `../../.bashrc` is a perfectly well-formed `filename`.
///
/// Without one there is no filename field at all — for an attachment the *body*
/// is the filename, which is exactly why `attachmentCaption` exists to hide it
/// under the picture. Here it is wanted rather than hidden, but it cannot be
/// trusted: a bridge writes "Forwarded", a caption-carrying client writes a
/// sentence, and either would become a file called `Forwarded` in the user's
/// Downloads.
///
/// So the body is used only when [looksLikeFilename] says so — the same rule the
/// caption heuristic reads the other way round — and otherwise the event id
/// becomes one, with an extension derived from [mimeType] when there is a known
/// one. Path separators are stripped whatever the source: a body of
/// `../../.bashrc` must not decide where the file lands.
String attachmentFileName(WeftMessage message, {String? mimeType}) {
  final declared = message.attachmentName?.trim();
  if (declared != null && declared.isNotEmpty) {
    final named = _sanitise(p.basename(declared));
    // A declared name that sanitises to nothing usable falls through to the
    // event id rather than becoming the literal word "attachment", which is
    // what `_sanitise` returns for an empty result and which would collide
    // across every such file in one folder.
    if (named != 'attachment') return named;
  }

  final body = message.body.trim();
  final candidate = body.isEmpty ? '' : p.basename(body);
  if (looksLikeFilename(candidate)) return _sanitise(candidate);

  final stem = 'weft-${_sanitise(message.eventId)}';
  final extension = mimeType == null ? null : extensionForMimeType(mimeType);
  return extension == null ? stem : '$stem.$extension';
}

/// Everything a file system might object to, flattened to `_`.
///
/// Matrix event ids start with `$` and contain `:` and `/`, none of which belong
/// in a path component on every platform Sennit runs on.
String _sanitise(String value) {
  final cleaned = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return cleaned.isEmpty ? 'attachment' : cleaned;
}

/// Copies [message]'s attachment into [directory] and returns the file.
///
/// **The fork is the point.** A plain attachment has a fetchable URL, so it
/// goes through [transport] — the background download service on mobile,
/// streaming HTTP with range-resume elsewhere — and never exists in memory as
/// a whole. An encrypted one goes through the same transport as ciphertext,
/// into a `.enc` file that survives an interrupted attempt, and is decrypted
/// only once complete; that one step holds the file in memory, which is the
/// honest cost of a hash over the whole file. Only when the repository has no
/// location at all does it come back through [ChatRepository.attachmentBytes].
///
/// Downloads land on a `.part` file and are renamed on success, so the presence
/// of the final name means the bytes are all there. Without that a cancelled
/// save would leave a half file that every later Share happily handed on.
Future<File> stageAttachment(
  WeftMessage message, {
  required ChatRepository repository,
  required ModelDownloadTransport transport,
  required Directory directory,
  void Function(int received)? onBytes,
  Future<bool> Function()? shouldContinue,
  bool viaRepository = false,
}) async {
  // Its own folder per event: two photos from different senders are both
  // `image.jpg`, and a flat staging directory would serve the first one for
  // both of them.
  final folder = Directory(p.join(directory.path, _sanitise(message.eventId)));
  final name = attachmentFileName(message);
  final target = File(p.join(folder.path, name));
  if (target.existsSync() && target.lengthSync() > 0) return target;

  await folder.create(recursive: true);
  final part = File('${target.path}.part');

  // [viaRepository] skips the transport for the timeline's own small fetches —
  // a GIF to loop, a poster frame to pull. Those must not raise a download
  // notification for every bubble scrolled past, and they are capped small
  // enough that holding one in memory is no hardship.
  final location = viaRepository
      ? null
      : await repository.attachmentLocation(message.roomId, message.eventId);

  final decrypt = location?.decrypt;
  if (location != null && decrypt != null) {
    // The ciphertext goes to a file of its own and stays there between
    // attempts, so a dropped connection resumes from the last byte (a Range
    // request) rather than from zero. Nothing is decrypted until all of it is
    // there: the hash covers the whole file, and a partial one cannot be
    // checked.
    final cipher = File('${target.path}.enc');
    await transport.download(
      url: location.url,
      target: cipher,
      // AES-CTR keeps the length, so the plaintext size is the ciphertext's.
      expectedBytes: message.mediaSizeBytes ?? 0,
      displayName: name,
      headers: location.headers,
      onBytes: onBytes,
      shouldContinue: shouldContinue,
    );
    final plain = await decrypt(await cipher.readAsBytes());
    // Either way the ciphertext has done its job: a match is written out, and
    // a mismatch is a bad download that resuming would only extend.
    await cipher.delete();
    if (plain == null) {
      throw const MediaUnavailableException(
        'This attachment could not be downloaded.',
      );
    }
    await part.writeAsBytes(plain, flush: true);
  } else if (location != null) {
    await transport.download(
      url: location.url,
      target: part,
      // A hint for the progress bar, not a contract — `info.size` is frequently
      // absent, and 0 simply means the transport reports bytes without a total.
      expectedBytes: message.mediaSizeBytes ?? 0,
      displayName: name,
      headers: location.headers,
      onBytes: onBytes,
      shouldContinue: shouldContinue,
    );
  } else {
    final bytes = await repository.attachmentBytes(
      message.roomId,
      message.eventId,
      // The full-size original: the thumbnail is what the bubble already shows,
      // and saving a 96-pixel crop of the photo the user asked for would be a
      // silent substitution.
      thumbnail: false,
    );
    if (bytes == null) {
      throw const MediaUnavailableException(
        'This attachment could not be downloaded.',
      );
    }
    await part.writeAsBytes(bytes, flush: true);
    onBytes?.call(bytes.length);
  }

  await part.rename(target.path);
  return target;
}

/// [stageAttachment] with the transport and the staging directory already
/// resolved.
///
/// A class rather than a function because both of those are things a widget test
/// cannot have: `path_provider` is a method channel, and the background download
/// service is a foreground service on Android. Overriding
/// [mediaFileStoreProvider] replaces the pair in one move.
class MediaFileStore {
  MediaFileStore({
    ModelDownloadTransport? transport,
    Future<Directory> Function()? directory,
  }) : _transport = transport ?? defaultTransport(),
       _directory = directory ?? _defaultDirectory;

  final ModelDownloadTransport _transport;

  /// What [stage] downloads through unless told otherwise: the background
  /// service, without a notification. Opening a photo is not a download the
  /// user asked to be told about.
  @visibleForTesting
  static ModelDownloadTransport defaultTransport() =>
      BackgroundModelDownloadTransport.media();
  final Future<Directory> Function() _directory;

  /// Stagings still in flight, by event id. The bubble pulling a poster frame
  /// and the viewer opened on the same video share one download, rather than
  /// both writing the same `.part` file at once.
  final Map<String, Future<File>> _inFlight = {};

  /// Under application support rather than a temp directory, and not by taste:
  /// `background_downloader` silently falls back to plain HTTP for any target
  /// outside it, which on mobile is the difference between a download that
  /// survives the app being backgrounded and one that dies with it.
  static Future<Directory> _defaultDirectory() async {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'media'));
  }

  Future<File> stage(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool viaRepository = false,
  }) {
    return _inFlight[message.eventId] ??= _stageOnce(
      message,
      repository: repository,
      onBytes: onBytes,
      shouldContinue: shouldContinue,
      viaRepository: viaRepository,
    );
  }

  Future<File> _stageOnce(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    required bool viaRepository,
  }) async {
    try {
      return await stageAttachment(
        message,
        repository: repository,
        transport: _transport,
        directory: await _directory(),
        onBytes: onBytes,
        shouldContinue: shouldContinue,
        viaRepository: viaRepository,
      );
    } finally {
      // The removed value is the future this call is inside; only the key
      // needed clearing.
      _inFlight.remove(message.eventId)?.ignore();
    }
  }

  /// The finished file for [message] when one is already on disk, without
  /// fetching anything.
  ///
  /// What lets a file bubble say "downloaded" for a PDF opened last week: the
  /// staged copy is the download, and a `.part` beside it is not.
  Future<File?> staged(WeftMessage message) async {
    final target = File(
      p.join(
        (await _directory()).path,
        _sanitise(message.eventId),
        attachmentFileName(message),
      ),
    );
    return target.existsSync() && target.lengthSync() > 0 ? target : null;
  }

  /// The staging of [eventId] still in flight, if any — so a bubble scrolled
  /// back into view picks up the download it started rather than starting a
  /// second one, or showing a download button for a file already coming.
  Future<File>? staging(String eventId) => _inFlight[eventId];

  /// Deletes everything staged for [eventId].
  ///
  /// The other half of a retention sweep: dropping the message's row deletes
  /// what was *said*, and a photo, a voice note or a video is the message
  /// itself — bytes sitting in application support, reachable by every file
  /// browser and copied by every device backup, long after the bubble is gone.
  ///
  /// Silent when there is nothing staged, which is the normal case: an
  /// attachment is only written here once somebody has opened or saved it.
  Future<void> purge(String eventId) async {
    final folder = Directory(
      p.join((await _directory()).path, _sanitise(eventId)),
    );
    if (!folder.existsSync()) return;
    // Recursive: the folder holds the file under its own name, and a `.part`
    // beside it whenever a download was interrupted.
    await folder.delete(recursive: true);
  }

  void dispose() => _transport.dispose();
}

/// The staging store the media viewer fetches through.
final mediaFileStoreProvider = Provider<MediaFileStore>((ref) {
  final store = MediaFileStore();
  ref.onDispose(store.dispose);
  return store;
});
