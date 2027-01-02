import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft_store/src/android_secret_saved.dart';
import 'package:weft_store/weft_store.dart';

/// Android's way of saving secrets, with a disk that is slow or full: a write
/// is answered and read back at once, and [save] is when it is saved.
class _Android extends Fake implements FlutterSecureStorage {
  _Android(this.file);

  final File file;
  final memory = <String, String>{};
  var _count = 0;

  File get backup => File('${file.path}.bak');

  /// The steps SharedPreferencesImpl.writeToFile takes.
  void beginSaving() {
    if (file.existsSync()) file.renameSync(backup.path);
    file.writeAsStringSync('');
  }

  void writeOut() => file.writeAsStringSync(
    '<map>${[for (final key in memory.keys) '<string name="prefix_$key">value${_count++}&#10;</string>'].join()}'
    '</map>',
  );

  void endSaving() {
    if (backup.existsSync()) backup.deleteSync();
  }

  void save() {
    beginSaving();
    writeOut();
    endSaving();
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => memory[key] = value!;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => memory.remove(key);
}

void main() {
  late Directory data;
  late _Android android;
  late SecretStore secrets;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    data = Directory.systemTemp.createTempSync('weft_prefs_');
    Directory(p.join(data.path, 'shared_prefs')).createSync();
    android = _Android(
      File(p.join(data.path, 'shared_prefs', 'FlutterSecureStorage.xml')),
    );
    secrets = SecretStore(storage: android)
      ..androidSecretSaved = AndroidSecretSaved(
        filesDirectory: () async => Directory(p.join(data.path, 'files')),
        patience: const Duration(milliseconds: 400),
      );
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    data.deleteSync(recursive: true);
  });

  Future<void> pause() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  /// Goes through the steps of saving and says after which the write is over.
  Future<List<bool>> writeWhileSaving() async {
    var over = false;
    final write = secrets.writeMatrixDatabaseKey('ab' * 32).then((_) {
      over = true;
    });
    final seen = <bool>[];
    for (final step in [
      () {},
      android.beginSaving,
      android.writeOut,
      android.endSaving,
    ]) {
      step();
      await pause();
      seen.add(over);
    }
    await write;
    return seen;
  }

  test('a first key counts as kept once Android has saved it', () async {
    android.memory['another_secret'] = 'x';
    android.save();
    expect(await writeWhileSaving(), [false, false, false, true]);
  });

  test('a new key is not mistaken for the old one still on disk', () async {
    android.memory['matrix_database_key'] = 'old';
    android.save();
    expect(await writeWhileSaving(), [false, false, false, true]);
  });

  test('a key that is never saved is refused, and forgotten', () async {
    await expectLater(
      secrets.writeMatrixDatabaseKey('ab' * 32),
      throwsA(isA<SecretNotSavedException>()),
    );
    expect(android.memory, isEmpty);
  });

  test('any other entry can wait until it is kept, too', () async {
    var over = false;
    final write = secrets.writeSaved('an_entry', 'x').then((_) => over = true);
    await pause();
    expect(over, isFalse);
    android.save();
    await write;

    await expectLater(
      secrets.writeSaved('an_entry', 'y'),
      throwsA(isA<SecretNotSavedException>()),
    );
  });

  test('elsewhere a write is over when the keychain says so', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await secrets.writeMatrixDatabaseKey('ab' * 32);
    expect(android.memory, hasLength(1));
  });
}
