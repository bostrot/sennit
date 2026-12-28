import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'file_lock.dart';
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
  final void Function(File file, {required bool replacing})? beforeAccess;

  /// The storage plugin's file name.
  static const String fileName = 'flutter_secure_storage.dat';

  /// One at a time in this isolate, whichever instance asks; [_changing] keeps
  /// others out.
  static Future<void> _last = Future.value();

  Future<T> _alone<T>(Future<T> Function() action) {
    final next = _last.then((_) => action());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<File> _file(List<String> parts) async =>
      File(p.joinAll([(await _directory()).path, ...parts]));

  Future<File> _original() => _file(const [fileName]);
  Future<File> _damaged() => _file(const ['weft', 'secrets.damaged']);
  Future<File> _copy() => _file(const ['weft', 'secrets.copy']);

  /// How long another process is waited for.
  static const Duration _lockPatience = Duration(seconds: 5);

  /// How long a damaged file is kept when nothing has replaced it.
  static const Duration _keepDamaged = Duration(days: 7);

  /// Runs [change] while no other process changes the file. Each of them
  /// replaces it whole, so what one wrote in between would be lost.
  Future<T> _changing<T>(Future<T> Function() change) async {
    final lock = await _file(const ['weft', 'secrets.lock']);
    try {
      await lock.parent.create(recursive: true);
      return await withFileLock(lock.path, change, patience: _lockPatience);
    } on SqliteException catch (error) {
      debugPrint('weft: keychain: no lock: ${error.extendedResultCode}');
      throw const SecretsBusy();
    }
  }

  /// Runs [action], a call to the storage plugin, on the file. Set [writes]
  /// for one that changes it.
  ///
  /// Throws [SecretsBusy] when the file is there and cannot be read or
  /// replaced; it is then as it was. One the plugin finds damaged is moved
  /// aside, where the plugin would delete it.
  Future<T> use<T>(Future<T> Function() action, {bool writes = false}) =>
      _alone(
        () => writes
            ? _changing(() => _use(action, locked: true))
            : _use(action, locked: false),
      );

  Future<T> _use<T>(Future<T> Function() action, {required bool locked}) async {
    final original = await _original();
    final before = await _read(original);
    final memory = _MemoryFile(original.path, before);
    // Under the lock, from the start: the file may be another one by then.
    Future<T> again() => _changing(() => _use(action, locked: true));
    final T result;
    try {
      result = await _over(memory, action);
    } on Object {
      if (before != null && memory.bytes == null) {
        if (!locked) return again();
        await _setAside(original);
      }
      rethrow;
    }
    final after = memory.bytes;
    if (identical(after, before)) return result;
    if (!locked) return again();
    if (after == null) {
      await _patiently(original, original.delete);
    } else {
      await _replace(original, after);
    }
    return result;
  }

  Future<void> _setAside(File original) async {
    final aside = await _damaged();
    await aside.parent.create(recursive: true);
    await _patiently(original, () => original.rename(aside.path));
    // Its age counts from here.
    await aside.setLastModified(DateTime.now());
  }

  /// Brings the file and its copy together: a file that is gone or damaged is
  /// replaced by the copy, one that lacks an entry of [keep] gets it from
  /// there, and then the copy is brought up to date.
  ///
  /// Nothing in Sennit removes an entry of [keep]. Any other the copy has and
  /// the file does not may be one the user deleted.
  ///
  /// [readAll] and [write] are the plugin's. Throws [SecretsBusy] when the
  /// copy cannot be read or the file not be completed from it, and what
  /// [readAll] throws for a damaged file without a usable copy.
  Future<void> align({
    required Set<String> keep,
    required Future<Map<String, String>> Function() readAll,
    required Future<void> Function(String key, String value) write,
  }) => _alone(
    () => _changing(() async {
      try {
        await _align(keep, readAll, write);
      } on FileSystemException catch (error) {
        debugPrint('weft: keychain: not aligned: ${error.osError?.errorCode}');
        throw const SecretsBusy();
      }
    }),
  );

  Future<void> _align(
    Set<String> keep,
    Future<Map<String, String>> Function() readAll,
    Future<void> Function(String key, String value) write,
  ) async {
    final original = await _original();
    final copy = await _copy();
    final kept = await _read(copy);
    Map<String, String>? inCopy;
    if (kept != null) {
      try {
        inCopy = await _over(_MemoryFile(original.path, kept), readAll);
      } on Object catch (error) {
        debugPrint('weft: keychain: the copy is damaged: ${error.runtimeType}');
      }
    }

    Object? damage;
    try {
      await _use(readAll, locked: true);
    } on SecretsUnavailable {
      rethrow;
    } on FileSystemException {
      rethrow;
    } on Object catch (error) {
      damage = error;
    }
    if (inCopy != null && await _read(original) == null) {
      debugPrint('weft: keychain: the secrets file is back from its copy');
      await _replace(original, kept!);
      damage = null;
    }
    if (damage != null) Error.throwWithStackTrace(damage, StackTrace.current);

    final there = await _use(() async {
      final there = await readAll();
      for (final name in keep) {
        final value = inCopy?[name] ?? '';
        if (value.isEmpty || (there[name]?.isNotEmpty ?? false)) continue;
        debugPrint('weft: keychain: $name is back from the copy');
        await write(name, value);
        there[name] = value;
      }
      return there;
    }, locked: true);

    // What follows can wait for another time.
    try {
      final bytes = await _read(original);
      if (bytes != null && !listEquals(bytes, kept)) {
        await _replace(copy, bytes);
      }
      await _forgetDamaged(replaced: keep.any(there.containsKey));
    } on SecretsBusy {
      // Held; the original is what counts.
    } on FileSystemException {
      // Likewise.
    }
  }

  /// Removes the damaged file once a good one is in its place, and otherwise
  /// after [_keepDamaged]: until then it may be all there is.
  Future<void> _forgetDamaged({required bool replaced}) async {
    final damaged = await _damaged();
    if (!damaged.existsSync()) return;
    final age = DateTime.now().difference(damaged.lastModifiedSync());
    if (replaced || age > _keepDamaged) await damaged.delete();
  }

  /// Removes what is left of secrets outside the file, after they were
  /// deleted there. The copy stays only as one of the file as it is now.
  Future<void> forgetLeftovers() => _alone(
    () => _changing(() async {
      final bytes = await _read(await _original());
      final copy = await _copy();
      if (bytes != null) await _replace(copy, bytes);
      for (final file in [
        await _damaged(),
        if (bytes == null) copy,
        await _file(const ['weft', '$fileName.part']),
        await _file(const ['weft', 'secrets.copy.part']),
      ]) {
        if (file.existsSync()) await _patiently(file, file.delete);
      }
    }),
  );

  Future<T> _over<T>(_MemoryFile memory, Future<T> Function() action) =>
      IOOverrides.runWithIOOverrides(action, _OneFile(memory));

  /// What is in [file], or null when there is no such file.
  Future<Uint8List?> _read(File file) async {
    try {
      return await _patiently(file, file.readAsBytes, replacing: false);
    } on PathNotFoundException {
      return null;
    }
  }

  /// In one step, so a stop halfway leaves the old file or the new one.
  Future<void> _replace(File file, Uint8List bytes) async {
    final part = await _file(['weft', '${p.basename(file.path)}.part']);
    await part.parent.create(recursive: true);
    try {
      await part.writeAsBytes(bytes, flush: true);
      await _patiently(file, () => part.rename(file.path));
    } on Object {
      if (part.existsSync()) await part.delete();
      rethrow;
    }
  }

  Future<T> _patiently<T>(
    File file,
    Future<T> Function() access, {
    bool replacing = true,
  }) async {
    final waited = Stopwatch()..start();
    while (true) {
      try {
        beforeAccess?.call(file, replacing: replacing);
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
