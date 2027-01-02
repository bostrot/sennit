/// Getting a staged attachment back out of Sennit: saved on the device, or
/// handed to another app entirely.
library;

import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' as sharing;
import 'package:weft_attachments/weft_attachments.dart';

import 'attachment_picker.dart';

/// Hands a file to the platform, either to save or to share.
///
/// An interface for the same reason [AttachmentPicker] is one — both
/// implementations behind it are method channels, and a widget test that reaches
/// one gets a `MissingPluginException` — so without the seam the viewer's whole
/// action bar would be untestable. Overriding [mediaExporterProvider] replaces
/// the file dialog and the share sheet and leaves everything else real.
abstract class MediaExporter {
  /// Whether a file can be saved on this platform at all.
  ///
  /// True everywhere but the web: desktop asks where with a save dialog,
  /// Android writes to Downloads, iOS offers the Files export sheet. The
  /// viewer reads this rather than offering a Save button that throws when
  /// tapped.
  bool get canSave;

  /// Copies [file] out of Sennit under [suggestedName]. Returns where it went,
  /// as the user would recognise it, or null if they cancelled — which is not
  /// an error and must not be reported as one.
  ///
  /// Throws [MediaSaveException] when the platform says why it could not.
  Future<String?> save(
    File file, {
    required String suggestedName,
    String? mimeType,
  });

  /// Hands [file] to the platform's share sheet.
  ///
  /// [origin] anchors the popover on iPad and macOS; without it the sheet
  /// appears in the middle of the screen with no relationship to what was
  /// tapped.
  Future<void> share(File file, {String? mimeType, String? text, Rect? origin});
}

/// Why a save did not happen, in the terms the user can act on.
enum SaveFailure {
  /// The attachment never arrived: offline, an expired link, refused by the
  /// server, or bytes that would not decrypt.
  download,

  /// The device is full.
  noSpace,

  /// The bytes were here but the destination would not take them.
  storage,

  /// Anything else.
  unknown,
}

/// A save the platform refused, with the reason it gave.
class MediaSaveException implements Exception {
  const MediaSaveException(this.reason, [this.detail]);

  final SaveFailure reason;

  /// For the log: an error code or class name, never a path or a file name.
  final String? detail;

  @override
  String toString() =>
      'MediaSaveException(${reason.name}${detail == null ? '' : ', $detail'})';
}

/// [error] from saving an attachment, as one [SaveFailure].
///
/// [staging] says the error came from getting the attachment's bytes onto
/// the device rather than from writing them out: there, anything but a full
/// disk is a download that did not work.
SaveFailure saveFailureOf(Object error, {required bool staging}) {
  if (error is MediaSaveException) return error.reason;
  if (error is FileSystemException && _isNoSpace(error.osError)) {
    return SaveFailure.noSpace;
  }
  if (staging) return SaveFailure.download;
  if (error is FileSystemException) return SaveFailure.storage;
  return SaveFailure.unknown;
}

/// ENOSPC on Linux, Android and Apple platforms; ERROR_HANDLE_DISK_FULL and
/// ERROR_DISK_FULL on Windows.
bool _isNoSpace(OSError? error) {
  final code = error?.errorCode;
  if (code == null) return false;
  if (!kIsWeb && Platform.isWindows) return code == 39 || code == 112;
  return code == 28;
}

/// A line for the debug log about a failed save: the reason and the error's
/// kind, and nothing of the file — its name and path are the user's.
String saveFailureLogLine(Object error, SaveFailure reason) {
  final kind = switch (error) {
    MediaSaveException(:final detail) => detail ?? 'refused',
    PlatformException(:final code) => 'PlatformException($code)',
    FileSystemException(:final osError) =>
      'FileSystemException(${osError?.errorCode ?? '-'})',
    _ => error.runtimeType.toString(),
  };
  return 'weft: saving an attachment failed (${reason.name}): $kind';
}

/// Where the save dialog opens. Windows starts it in the process's working
/// directory, which is System32 for the Store package; the other desktops
/// remember the last folder themselves, so they get null.
@visibleForTesting
Future<String?> saveDialogFolder({
  Future<Directory?> Function() downloads = getDownloadsDirectory,
}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return null;
  try {
    return (await downloads())?.path;
  } on Exception catch (error) {
    debugPrint('weft: no Downloads folder: ${error.runtimeType}');
    return null;
  }
}

/// The real one: a save dialog on desktop, Downloads on Android, the Files
/// export sheet on iOS, and `share_plus` for Share everywhere.
class PlatformMediaExporter implements MediaExporter {
  const PlatformMediaExporter();

  /// Saving on Android and iOS, which `file_selector` cannot do: it has no
  /// save dialog on either, and asking it for one throws.
  @visibleForTesting
  static const channel = MethodChannel('com.bostrot.weft/save_file');

  @override
  bool get canSave => !kIsWeb;

  @override
  Future<String?> save(
    File file, {
    required String suggestedName,
    String? mimeType,
  }) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return _saveOnAndroid(file, suggestedName, mimeType);
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      return _saveOnIos(file, suggestedName);
    }

    final location = await getSaveLocation(
      suggestedName: suggestedName,
      initialDirectory: await saveDialogFolder(),
      // The extension the file actually has, offered as the one filter, so the
      // dialog does not quietly append `.txt` to a photo on Windows.
      acceptedTypeGroups: _typeGroupsFor(suggestedName),
    );
    if (location == null) return null;

    // `copy` rather than reading and writing the bytes: the staged file may be a
    // 200 MB video, and the OS can move it without any of it passing through
    // this isolate.
    await file.copy(location.path);
    return location.path;
  }

  /// Into the shared Downloads collection through MediaStore, which needs no
  /// storage permission from Android 10 on. Older Android has no such
  /// collection without one, so there the share sheet stands in, as it did
  /// for every Save on Android before.
  Future<String?> _saveOnAndroid(
    File file,
    String name,
    String? mimeType,
  ) async {
    try {
      return await channel.invokeMethod<String>('saveToDownloads', {
        'path': file.path,
        'name': name,
        'mimeType': mimeType ?? 'application/octet-stream',
      });
    } on PlatformException catch (e) {
      if (e.code == 'unsupported') {
        await share(file, mimeType: mimeType);
        return null;
      }
      throw MediaSaveException(
        _reasonOf(e.code),
        'PlatformException(${e.code})',
      );
    }
  }

  /// The system's "Save to Files" sheet, given a copy under [name]: the
  /// staged file sits under a name sanitised for the disk, and the sheet
  /// saves under whatever name the file it is handed has.
  Future<String?> _saveOnIos(File file, String name) async {
    final folder = await Directory.systemTemp.createTemp('save');
    try {
      final named = await file.copy('${folder.path}/$name');
      return await channel.invokeMethod<String>('export', {'path': named.path});
    } on PlatformException catch (e) {
      throw MediaSaveException(
        _reasonOf(e.code),
        'PlatformException(${e.code})',
      );
    } finally {
      // The sheet copies the file before it answers, so the copy is done with.
      unawaited(folder.delete(recursive: true).then((_) {}, onError: (_) {}));
    }
  }

  static SaveFailure _reasonOf(String code) => switch (code) {
    'no_space' => SaveFailure.noSpace,
    'write_failed' || 'no_presenter' => SaveFailure.storage,
    _ => SaveFailure.unknown,
  };

  @override
  Future<void> share(
    File file, {
    String? mimeType,
    String? text,
    Rect? origin,
  }) async {
    await sharing.SharePlus.instance.share(
      sharing.ShareParams(
        files: [sharing.XFile(file.path, mimeType: mimeType)],
        text: text,
        sharePositionOrigin: origin,
      ),
    );
  }

  static List<XTypeGroup> _typeGroupsFor(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return const [];
    final extension = name.substring(dot + 1).toLowerCase();
    return [
      XTypeGroup(label: extension.toUpperCase(), extensions: [extension]),
    ];
  }
}

/// The mime type to announce for a staged file.
///
/// Sniffed from the bytes that are now actually on disk rather than guessed from
/// the name, reusing the sniffer the send path uses: a receiving app decides how
/// to open what it is given from this string, and a photo announced as
/// `application/octet-stream` lands in a file manager instead of a gallery.
/// Only [kAttachmentHeaderBytes] are read — the same slice the send path works
/// from, and the whole point of the sniffer is that it never needs more.
///
/// Synchronous, which for once is the better of the two: 64 KiB off a local file
/// is beneath noticing next to the share sheet that follows it, and an async
/// read here would sit unresolved in every widget test's fake-async zone and put
/// the Save and Share actions out of reach of `flutter test` entirely.
String stagedMimeType(File file) {
  final length = file.lengthSync();
  final wanted = length < kAttachmentHeaderBytes
      ? length
      : kAttachmentHeaderBytes;
  final handle = file.openSync();
  try {
    return sniffMimeType(
      AttachmentSource(
        filename: file.path,
        sizeBytes: length,
        header: handle.readSync(wanted),
      ),
    );
  } finally {
    handle.closeSync();
  }
}

/// The exporter the viewer's Save and Share actions run through. Overridden in
/// tests with a fake, because both plugins behind it are method channels.
final mediaExporterProvider = Provider<MediaExporter>(
  (ref) => const PlatformMediaExporter(),
);
