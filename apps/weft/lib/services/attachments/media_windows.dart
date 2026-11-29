/// A photo, video or PDF in a native window of its own, beside the chat.
///
/// Desktop only. On a phone the viewer covering the conversation is the right
/// shape; on a desktop it hides the very thing a person wants to keep typing
/// into while they look. So a desktop can lift an attachment out into a second
/// window and leave the chat where it was.
///
/// Each window is a second Flutter engine (`desktop_multi_window`) running
/// [mediaWindowArgument] instead of the app: no session, no stores, nothing
/// but the viewer and the one file it was handed. That file is the one the
/// viewer already staged, so an encrypted attachment is decrypted exactly
/// where it was before — in the media cache — and nowhere else.
library;

import 'dart:convert';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

/// The first entrypoint argument of an engine that is a media window.
///
/// `desktop_multi_window` starts every window it creates by calling `main`
/// with `[mediaWindowArgument, windowId, arguments]`.
const String mediaWindowArgument = 'multi_window';

/// The method a media window answers to close itself.
const String mediaWindowCloseMethod = 'close';

/// Whether this build can open a window of its own at all.
bool get mediaWindowsSupported =>
    !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

/// Everything a media window needs, handed over as its launch argument.
///
/// A path and some words, never bytes: the file is already staged, and a
/// second copy of a 200 MB video in a launch argument would be a second copy
/// of something that may be private, in a place nothing cleans up.
@immutable
class MediaWindowRequest {
  const MediaWindowRequest({
    required this.path,
    required this.kind,
    required this.fileName,
    required this.sender,
    required this.timestamp,
    this.mimeType,
    this.caption,
  });

  /// The staged file.
  final String path;
  final MessageKind kind;

  /// What Save suggests.
  final String fileName;

  /// Who sent it, already worded ("You" for one's own).
  final String sender;
  final DateTime timestamp;

  /// Sniffed from the staged bytes when the window was asked for.
  final String? mimeType;
  final String? caption;

  bool get isPdf => mimeType == 'application/pdf';

  String encode() => jsonEncode({
    'path': path,
    'kind': kind.name,
    'fileName': fileName,
    'sender': sender,
    'timestamp': timestamp.millisecondsSinceEpoch,
    'mimeType': mimeType,
    'caption': caption,
  });

  static MediaWindowRequest decode(String argument) {
    final json = jsonDecode(argument) as Map<String, dynamic>;
    return MediaWindowRequest(
      path: json['path'] as String,
      kind: MessageKind.values.byName(json['kind'] as String),
      fileName: json['fileName'] as String,
      sender: json['sender'] as String,
      timestamp: DateTime.fromMillisecondsSinceEpoch(json['timestamp'] as int),
      mimeType: json['mimeType'] as String?,
      caption: json['caption'] as String?,
    );
  }
}

/// Creates and closes the native windows.
///
/// An interface because both halves are method channels a widget test cannot
/// reach; overriding [mediaWindowsProvider] with a fake launcher leaves the
/// bookkeeping real.
abstract class MediaWindowLauncher {
  /// Opens a window on [request] and returns its id.
  Future<String> open(MediaWindowRequest request);

  /// Asks window [id] to close. A window the user already closed is not an
  /// error.
  Future<void> close(String id);
}

/// The real one, through `desktop_multi_window`.
class PlatformMediaWindowLauncher implements MediaWindowLauncher {
  const PlatformMediaWindowLauncher();

  @override
  Future<String> open(MediaWindowRequest request) async {
    final controller = await WindowController.create(
      WindowConfiguration(arguments: request.encode(), hiddenAtLaunch: false),
    );
    await controller.show();
    return controller.windowId;
  }

  @override
  Future<void> close(String id) async {
    try {
      await WindowController.fromWindowId(
        id,
      ).invokeMethod<void>(mediaWindowCloseMethod);
    } on Object catch (error) {
      // Already closed by hand: its channel went with it.
      debugPrint('weft: closing media window $id: $error');
    }
  }
}

/// The open media windows, by what opened them.
///
/// Keyed by an owner — a conversation's screen — so that leaving the chat
/// closes the windows it opened and nobody else's. Quitting the app takes
/// every window with it natively; this is only the chat half.
class MediaWindows {
  MediaWindows(this._launcher, {bool? supported})
    : supported = supported ?? mediaWindowsSupported;

  final MediaWindowLauncher _launcher;

  /// Whether "Open in new window" is offered at all.
  final bool supported;

  final Map<Object, Set<String>> _byOwner = {};

  /// Opens [request] in a new window, closed again with [owner].
  ///
  /// A null owner is a window nothing in particular opened; it lives until
  /// the user or the app closes it.
  Future<void> open(MediaWindowRequest request, {Object? owner}) async {
    final id = await _launcher.open(request);
    if (owner != null) (_byOwner[owner] ??= {}).add(id);
  }

  /// Closes every window [owner] opened.
  Future<void> closeFor(Object owner) async {
    final ids = _byOwner.remove(owner);
    if (ids == null) return;
    await Future.wait(ids.map(_launcher.close));
  }

  /// The windows [owner] has open, for tests.
  @visibleForTesting
  Set<String> openFor(Object owner) => {...?_byOwner[owner]};
}

final mediaWindowsProvider = Provider<MediaWindows>(
  (ref) => MediaWindows(const PlatformMediaWindowLauncher()),
);
