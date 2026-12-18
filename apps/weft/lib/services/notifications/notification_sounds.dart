import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_foundation/path_provider_foundation.dart';

import '../audio/voice_player.dart' show MediaKitAudioBackend;

/// How a platform plays a sound file the user picked for notifications.
enum CustomSoundSupport {
  /// Android: a notification channel of its own whose sound is the file,
  /// served to the system by `NotificationSoundProvider`. A channel's sound is
  /// fixed when it is made, so each file gets its own channel.
  channel,

  /// iOS and macOS: the file in a `Library/Sounds` folder the system looks in,
  /// named on the notification. The service extension names it too, for a
  /// message that arrives while Sennit is closed.
  named,

  /// Windows and Linux: the notification is posted without a sound and Sennit
  /// plays the file itself. A Windows toast plays only files inside an MSIX
  /// package, and Linux notification daemons mostly ignore a sound file; the
  /// desktop app is running whenever it posts, so playing it itself is the
  /// reliable way.
  inApp,

  /// No custom sounds: the web.
  none,
}

/// How this platform plays a custom notification sound.
CustomSoundSupport get customSoundSupport {
  if (kIsWeb) return CustomSoundSupport.none;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => CustomSoundSupport.channel,
    TargetPlatform.iOS || TargetPlatform.macOS => CustomSoundSupport.named,
    TargetPlatform.windows || TargetPlatform.linux => CustomSoundSupport.inApp,
    TargetPlatform.fuchsia => CustomSoundSupport.none,
  };
}

/// Whether the user can pick a sound file on this platform.
bool get canChooseSoundFile => customSoundSupport != CustomSoundSupport.none;

/// The content provider authority Android plays a custom sound from; see
/// `NotificationSoundProvider.kt` and the manifest.
const String kNotificationSoundAuthority = 'com.bostrot.weft.sounds';

/// The App Group the iOS app shares with its notification service extension.
/// Sounds go in its `Library/Sounds`, where iOS looks for a named sound for
/// either of them.
const String kAppGroupId = 'group.com.bostrot.weft';

/// The longest sound accepted. iOS and macOS play the default sound for a
/// longer one, and a notification that plays for a minute is not one anybody
/// wants, so it is the limit everywhere.
const Duration kMaxNotificationSoundLength = Duration(seconds: 30);

/// The largest file accepted.
const int kMaxNotificationSoundBytes = 5 * 1024 * 1024;

/// The file types this platform plays as a notification sound. iOS and macOS
/// play only Linear PCM, IMA4, µ-law and a-law in a WAV, AIFF or CAF file.
List<String> get notificationSoundExtensions =>
    customSoundSupport == CustomSoundSupport.named
    ? const ['wav', 'aiff', 'aif', 'caf']
    : const ['mp3', 'wav', 'ogg', 'm4a', 'aac', 'flac'];

/// A sound file kept in Sennit's sound folder, and where it is.
@immutable
class NotificationSoundFile {
  const NotificationSoundFile({required this.name, required this.path});

  /// The file's name in the folder: the picked file's name made safe, a hash
  /// of its bytes, the extension — `bell-1a2b3c4d.wav`. The hash makes a new
  /// file a new name, which on Android is a new channel.
  final String name;

  final String path;

  /// What the user sees: the picked file's name without the hash.
  String get label => notificationSoundLabel(name);

  /// The Android channel messages with this sound are posted on.
  String get androidChannelId => '$kSoundChannelPrefix$name';

  /// The URI Android's notification service plays it from.
  String get androidUri => 'content://$kNotificationSoundAuthority/$name';

  @override
  bool operator ==(Object other) =>
      other is NotificationSoundFile &&
      other.name == name &&
      other.path == path;

  @override
  int get hashCode => Object.hash(name, path);

  @override
  String toString() => 'NotificationSoundFile($name)';
}

/// Prefix of the Android channels for custom sounds.
const String kSoundChannelPrefix = 'weft.sound.';

/// [name] as the user should see it: `bell-1a2b3c4d.wav` → `bell`.
String notificationSoundLabel(String name) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final hashed = RegExp(r'^(.+)-[0-9a-f]{8}$').firstMatch(stem);
  return (hashed?.group(1) ?? stem).replaceAll('_', ' ');
}

/// Why a picked file was not taken.
enum SoundImportError {
  /// Not one of [notificationSoundExtensions].
  unsupportedType,

  /// Over [kMaxNotificationSoundBytes].
  tooLarge,

  /// Longer than [kMaxNotificationSoundLength].
  tooLong,

  /// Unreadable, empty, or not audio this platform can play.
  unreadable,
}

/// What importing a file came to: the kept file, or why there is none.
typedef SoundImportResult = ({
  NotificationSoundFile? sound,
  SoundImportError? error,
});

/// How long the audio in [path] plays; null when it cannot be played.
typedef SoundDurationProbe = Future<Duration?> Function(String path);

/// The folder of sounds the user picked, and the only way files get in or out.
///
/// The policy keeps a file *name*; this resolves it to a file, and to null
/// when the file is gone — a restore from a backup without it, storage cleared
/// — so the notification falls back to the default sound rather than to none.
class NotificationSoundLibrary {
  NotificationSoundLibrary(this.directory, {SoundDurationProbe? probe})
    : _probe = probe ?? probeSoundDuration;

  final Directory directory;
  final SoundDurationProbe _probe;

  /// The library at this platform's folder, or null where there is none.
  ///
  /// Android, Windows and Linux: `notification_sounds` in the app's support
  /// folder (Android's `filesDir`, which the content provider serves from).
  /// macOS: the app container's `Library/Sounds`. iOS: the App Group's
  /// `Library/Sounds`, which the service extension can see too.
  static Future<NotificationSoundLibrary?> open() async {
    if (!canChooseSoundFile) return null;
    try {
      final Directory dir;
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final group = await PathProviderFoundation().getContainerPath(
          appGroupIdentifier: kAppGroupId,
        );
        final base = group ?? (await getLibraryDirectory()).parent.path;
        dir = Directory('$base/Library/Sounds');
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        dir = Directory('${(await getLibraryDirectory()).path}/Sounds');
      } else {
        final support = await getApplicationSupportDirectory();
        dir = Directory('${support.path}/notification_sounds');
      }
      return NotificationSoundLibrary(dir);
    } on Object catch (error) {
      debugPrint('weft: no folder for notification sounds: $error');
      return null;
    }
  }

  /// The kept file called [name], or null when there is no such name or no
  /// such file — the default sound, then.
  NotificationSoundFile? resolve(String? name) {
    if (name == null || !isSafeSoundName(name)) return null;
    final file = File('${directory.path}/$name');
    try {
      if (!file.existsSync() || file.lengthSync() == 0) return null;
    } on FileSystemException {
      return null;
    }
    return NotificationSoundFile(name: name, path: file.path);
  }

  /// Copies the file at [sourcePath] into the folder, once it is known to be
  /// a sound this platform can play: the right type, not too large, readable
  /// and not too long. The same bytes picked twice are one file.
  Future<SoundImportResult> import(
    String sourcePath, {
    String? fileName,
  }) async {
    final source = File(sourcePath);
    final original = fileName ?? source.uri.pathSegments.last;
    final dot = original.lastIndexOf('.');
    final ext = dot < 0 ? '' : original.substring(dot + 1).toLowerCase();
    if (!notificationSoundExtensions.contains(ext)) {
      return (sound: null, error: SoundImportError.unsupportedType);
    }
    final Uint8List bytes;
    try {
      final length = await source.length();
      if (length > kMaxNotificationSoundBytes) {
        return (sound: null, error: SoundImportError.tooLarge);
      }
      if (length == 0) {
        return (sound: null, error: SoundImportError.unreadable);
      }
      bytes = await source.readAsBytes();
    } on FileSystemException {
      return (sound: null, error: SoundImportError.unreadable);
    }

    final stem = _safeStem(dot < 0 ? original : original.substring(0, dot));
    final name = '$stem-${_hash(bytes)}.$ext';
    final target = File('${directory.path}/$name');
    try {
      await directory.create(recursive: true);
      if (!target.existsSync()) await target.writeAsBytes(bytes, flush: true);
    } on FileSystemException catch (error) {
      debugPrint('weft: could not keep a notification sound: $error');
      return (sound: null, error: SoundImportError.unreadable);
    }

    final Duration? length;
    try {
      length = await _probe(target.path);
    } on Object {
      await _delete(target);
      return (sound: null, error: SoundImportError.unreadable);
    }
    if (length == null || length <= Duration.zero) {
      await _delete(target);
      return (sound: null, error: SoundImportError.unreadable);
    }
    if (length > kMaxNotificationSoundLength) {
      await _delete(target);
      return (sound: null, error: SoundImportError.tooLong);
    }
    return (
      sound: NotificationSoundFile(name: name, path: target.path),
      error: null,
    );
  }

  /// Deletes every kept sound not in [keep]: the ones no chat plays any more.
  /// Only files that look like Sennit's own are touched, since on macOS the
  /// folder is the container's `Library/Sounds`.
  Future<void> prune(Set<String> keep) async {
    try {
      if (!directory.existsSync()) return;
      await for (final entry in directory.list()) {
        if (entry is! File) continue;
        final name = entry.uri.pathSegments.last;
        if (keep.contains(name) || !_ownName.hasMatch(name)) continue;
        await _delete(entry);
      }
    } on FileSystemException catch (error) {
      debugPrint('weft: could not tidy notification sounds: $error');
    }
  }

  static final RegExp _ownName = RegExp(
    r'^[A-Za-z0-9_-]+-[0-9a-f]{8}\.[a-z0-9]+$',
  );

  static Future<void> _delete(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } on FileSystemException {
      // Gone already, or not ours to delete: either way nothing plays it.
    }
  }

  static String _safeStem(String stem) {
    final safe = stem
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^[_-]+|[_-]+$'), '');
    if (safe.isEmpty) return 'sound';
    return safe.length > 40 ? safe.substring(0, 40) : safe;
  }

  /// FNV-1a over the bytes, eight hex digits.
  static String _hash(Uint8List bytes) {
    var hash = 0x811c9dc5;
    for (final byte in bytes) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

/// Whether [name] is a bare file name, never a path.
bool isSafeSoundName(String name) =>
    name.isNotEmpty &&
    !name.startsWith('.') &&
    RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(name);

/// How long the audio in [path] plays, read by the player that would play it;
/// null when it cannot be read.
Future<Duration?> probeSoundDuration(String path) async {
  if (customSoundSupport == CustomSoundSupport.inApp &&
      !_desktopAudio.ensureReady()) {
    return null;
  }
  final player = AudioPlayer();
  try {
    return await player.setFilePath(path).timeout(const Duration(seconds: 10));
  } on Object {
    return null;
  } finally {
    unawaited(player.dispose());
  }
}

final MediaKitAudioBackend _desktopAudio = MediaKitAudioBackend();

/// Plays notification sounds in the app: the preview in the settings, and on
/// Windows and Linux the sound of a notification itself.
class NotificationSoundPlayer {
  NotificationSoundPlayer._();

  static final NotificationSoundPlayer instance = NotificationSoundPlayer._();

  AudioPlayer? _player;
  final ValueNotifier<String?> playing = ValueNotifier(null);
  DateTime? _lastAlert;

  /// Plays [path] from the start, or stops it when it is already playing.
  Future<void> toggle(String path) async {
    if (playing.value == path) return stop();
    await _play(path);
  }

  /// The sound of a notification just posted. A burst of messages plays it
  /// once, not on top of itself.
  Future<void> alert(String path) async {
    final now = DateTime.now();
    final last = _lastAlert;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _lastAlert = now;
    await _play(path);
  }

  Future<void> stop() async {
    playing.value = null;
    await _player?.stop();
  }

  Future<void> _play(String path) async {
    if (customSoundSupport == CustomSoundSupport.inApp &&
        !_desktopAudio.ensureReady()) {
      return;
    }
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.setFilePath(path);
      playing.value = path;
      unawaited(
        player.play().whenComplete(() {
          if (playing.value == path) playing.value = null;
        }),
      );
      // just_audio's play() completes when playback is paused or stopped,
      // not at the end: listen for that.
      unawaited(
        player.processingStateStream
            .firstWhere((state) => state == ProcessingState.completed)
            .then((_) {
              if (playing.value == path) playing.value = null;
            }),
      );
    } on Object catch (error) {
      // A file the player cannot play: nothing to hear, nothing to log
      // beyond the player's own message.
      debugPrint('weft: notification sound did not play: $error');
      playing.value = null;
    }
  }
}
