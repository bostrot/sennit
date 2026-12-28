import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'secrets_unavailable.dart';

/// The one file Windows keeps all of the app's secrets in, and a second copy
/// of it, encrypted by the system exactly as the original is.
///
/// The storage plugin takes a file it cannot read for an empty one. A virus
/// scanner or a backup holding the file for a moment then looks like every
/// secret being gone, and the next write replaces them all with the one it
/// writes. So the plugin never touches the file itself: [use] reads it, lets
/// the plugin work on what was read, and puts the result back.
class SecretsFile {
  SecretsFile({
    Future<Directory> Function()? directory,
    this.patience = const Duration(seconds: 3),
    @visibleForTesting this.beforeAccess,
  }) : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;

  /// How long a file somebody else holds is waited for.
  final Duration patience;

  /// Called with each file about to be read or replaced; one that throws
  /// stands in for a program holding it.
  final void Function(File file)? beforeAccess;

  /// The storage plugin's file name.
  static const String fileName = 'flutter_secure_storage.dat';

  /// One at a time, whichever instance asks: each reads, changes and replaces
  /// the whole file.
  static Future<void> _last = Future.value();

  Future<T> _alone<T>(Future<T> Function() action) {
    final next = _last.then((_) => action());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<File> _file(List<String> parts) async =>
      File(p.joinAll([(await _directory()).path, ...parts]));

  Future<File> _original() => _file(const [fileName]);
  Future<File> _copy() => _file(const ['weft', 'secrets.copy']);

  /// Runs [action], a call to the storage plugin, on the file.
  ///
  /// Throws [SecretsBusy] when the file is there and cannot be read or
  /// replaced; it is then as it was. One the plugin finds damaged is moved
  /// aside, where the plugin would delete it.
  Future<T> use<T>(Future<T> Function() action) => _alone(() async {
    final original = await _original();
    final before = await _read(original);
    final memory = _MemoryFile(original.path, before);
    final T result;
    try {
      result = await _over(memory, action);
    } on Object {
      if (before != null && memory.bytes == null) await _setAside(original);
      rethrow;
    }
    final after = memory.bytes;
    if (identical(after, before)) return result;
    if (after == null) {
      await _patiently(original, original.delete);
    } else {
      await _replace(original, after);
    }
    return result;
  });

  Future<void> _setAside(File original) async {
    final aside = await _file(const ['weft', 'secrets.damaged']);
    await aside.parent.create(recursive: true);
    await _patiently(original, () => original.rename(aside.path));
  }

  /// Runs [action] on the copy without changing it. Null when there is no
  /// copy or it is damaged; throws [SecretsBusy] when it cannot be read.
  Future<T?> inCopy<T extends Object>(Future<T> Function() action) =>
      _alone(() => _inCopy(action));

  Future<T?> _inCopy<T extends Object>(Future<T> Function() action) async {
    final bytes = await _read(await _copy());
    if (bytes == null) return null;
    try {
      return await _over(_MemoryFile((await _original()).path, bytes), action);
    } on Object catch (error) {
      debugPrint('weft: keychain: the copy is damaged: ${error.runtimeType}');
      return null;
    }
  }

  /// Copies the original. Only called after it has just been read, so a
  /// damaged original never replaces a good copy. Best effort: the original
  /// is what counts.
  Future<void> refreshCopy() => _alone(() async {
    try {
      final bytes = await _read(await _original());
      if (bytes != null) await _replace(await _copy(), bytes);
    } on SecretsBusy {
      // The next read tries again.
    } on FileSystemException {
      // Likewise.
    }
  });

  /// Puts the copy in the original's place, only where there is no original.
  /// Returns whether it did.
  Future<bool> restoreIfMissing() => _alone(() async {
    final original = await _original();
    if (await _read(original) != null) return false;
    final bytes = await _read(await _copy());
    if (bytes == null) return false;
    await _replace(original, bytes);
    return true;
  });

  Future<T> _over<T>(_MemoryFile memory, Future<T> Function() action) =>
      IOOverrides.runWithIOOverrides(action, _OneFile(memory));

  /// What is in [file], or null when there is no such file.
  Future<Uint8List?> _read(File file) async {
    try {
      return await _patiently(file, file.readAsBytes);
    } on PathNotFoundException {
      return null;
    }
  }

  /// In one step, so a stop halfway leaves the old file or the new one.
  Future<void> _replace(File file, Uint8List bytes) async {
    final part = await _file(['weft', '${p.basename(file.path)}.part']);
    await part.parent.create(recursive: true);
    await part.writeAsBytes(bytes, flush: true);
    try {
      await _patiently(file, () => part.rename(file.path));
    } on SecretsBusy {
      await part.delete();
      rethrow;
    }
  }

  Future<T> _patiently<T>(File file, Future<T> Function() access) async {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        beforeAccess?.call(file);
        return await access();
      } on PathNotFoundException {
        rethrow;
      } on FileSystemException catch (error) {
        if (waited.elapsed >= patience) {
          debugPrint(
            'weft: keychain: ${p.basename(file.path)} is held: '
            '${error.osError?.errorCode}',
          );
          throw const SecretsBusy();
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Gives whoever opens the secrets file [_file] instead.
base class _OneFile extends IOOverrides {
  _OneFile(this._file);

  final _MemoryFile _file;

  // By name: the plugin writes the path in lower case.
  @override
  File createFile(String path) =>
      p.basename(path).toLowerCase() == SecretsFile.fileName
      ? _file
      : super.createFile(path);
}

/// A file that exists only here, with the calls a storage plugin makes. Any
/// other fails, which leaves the real file as it is.
class _MemoryFile implements File {
  _MemoryFile(this.path, this.bytes);

  @override
  final String path;

  /// Null when there is no file.
  Uint8List? bytes;

  Uint8List get _there =>
      bytes ??
      (throw PathNotFoundException(path, const OSError('No such file', 2)));

  @override
  bool existsSync() => bytes != null;

  @override
  Future<bool> exists() async => existsSync();

  @override
  Uint8List readAsBytesSync() => _there;

  @override
  Future<Uint8List> readAsBytes() async => _there;

  @override
  void createSync({bool recursive = false, bool exclusive = false}) =>
      bytes ??= Uint8List(0);

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    createSync();
    return this;
  }

  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => this.bytes = Uint8List.fromList(bytes);

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    writeAsBytesSync(bytes);
    return this;
  }

  @override
  void deleteSync({bool recursive = false}) {
    _there;
    bytes = null;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    deleteSync();
    return this;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'The secrets file does not know ${invocation.memberName}',
  );
}
