import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Tells when a secret written on Android has reached the disk.
///
/// The storage plugin answers a write while Android is still saving it in the
/// background, and reads come from memory, so reading a key back proves
/// nothing about the next start. Android offers no call for it that a
/// background start could reach. But it saves a whole preferences file at a
/// time: the old one is set aside as `.bak`, the new one written and flushed,
/// then the `.bak` deleted. The entry changed and no `.bak` there means saved,
/// and with it whatever was written before it, such as the key the entry
/// itself is encrypted with.
class AndroidSecretSaved {
  AndroidSecretSaved({
    Future<Directory> Function()? filesDirectory,
    this.patience = const Duration(seconds: 5),
  }) : _filesDirectory = filesDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _filesDirectory;
  final Duration patience;

  /// Where the plugin keeps entries that were given no area of their own.
  static const String fileName = 'FlutterSecureStorage.xml';

  /// Runs [write], which stores the entry [key], and comes back when it is on
  /// the disk. Throws [SecretNotSavedException] when it does not get there: on
  /// a full disk, mostly.
  Future<void> during(String key, Future<void> Function() write) async {
    final file = File(
      p.join((await _filesDirectory()).parent.path, 'shared_prefs', fileName),
    );
    // The encrypted value: a new one differs even for the same secret.
    final before = _entry(file, key);
    await write();
    final waited = Stopwatch()..start();
    while (true) {
      final now = _entry(file, key);
      if (now != null &&
          now != before &&
          !File('${file.path}.bak').existsSync()) {
        return;
      }
      if (waited.elapsed > patience) throw const SecretNotSavedException();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  String? _entry(File file, String key) {
    try {
      return RegExp(
        '<string name="[^"]*_${RegExp.escape(key)}">([^<]*)</string>',
      ).firstMatch(file.readAsStringSync())?.group(1);
    } on FileSystemException {
      return null;
    }
  }
}

/// A secret the system took and did not save.
class SecretNotSavedException implements Exception {
  const SecretNotSavedException();

  @override
  String toString() => 'the secret was not saved';
}
