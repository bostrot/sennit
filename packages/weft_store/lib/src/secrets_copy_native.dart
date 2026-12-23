import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A second copy of the file Windows keeps the app's secrets in, encrypted by
/// the system exactly as the original is.
class SecretsCopy {
  SecretsCopy({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;

  /// The storage plugin's file name.
  static const String fileName = 'flutter_secure_storage.dat';

  Future<(File, File)> _files() async {
    final root = (await _directory()).path;
    return (
      File(p.join(root, fileName)),
      File(p.join(root, 'weft', 'secrets.copy')),
    );
  }

  /// Copies the original. Only called after it has just been read, so a
  /// damaged original never replaces a good copy. Best effort: the original
  /// is what counts.
  Future<void> refresh() async {
    try {
      final (original, copy) = await _files();
      if (!original.existsSync()) return;
      final bytes = await original.readAsBytes();
      await copy.parent.create(recursive: true);
      final part = File('${copy.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(copy.path);
    } on FileSystemException {
      // The next read tries again.
    }
  }

  /// Puts the copy in the original's place, only where there is no original.
  /// Returns whether it did.
  Future<bool> restoreIfMissing() async {
    try {
      final (original, copy) = await _files();
      if (original.existsSync() || !copy.existsSync()) return false;
      await copy.copy(original.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> delete() async {
    try {
      final (_, copy) = await _files();
      if (copy.existsSync()) await copy.delete();
    } on FileSystemException {
      // Replaced by the next refresh.
    }
  }
}
