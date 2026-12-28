import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:weft_store/src/device_storage.dart';
import 'package:weft_store/src/index_key.dart';
import 'package:weft_store/src/secrets_file_native.dart';
import 'package:weft_store/weft_store.dart';

/// What `flutter_secure_storage_windows` 4.2.2 does, call for call: one file
/// for every entry, taken for empty when it cannot be read, deleted when it
/// cannot be decrypted, and written whole.
class _WindowsPlugin extends FlutterSecureStorage {
  _WindowsPlugin(this.directory);

  final Directory directory;

  static const _seal = 'sealed:';

  File get _file =>
      File(p.join(directory.path, SecretsFile.fileName).toLowerCase());

  Future<Map<String, String>> _load() async {
    final file = _file;
    if (!file.existsSync()) return {};
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException {
      return {};
    }
    final text = utf8.decode(bytes);
    if (!text.startsWith(_seal)) {
      await file.delete();
      throw const FormatException('damaged');
    }
    return (jsonDecode(text.substring(_seal.length)) as Map)
        .cast<String, String>();
  }

  Future<void> _save(Map<String, String> values) async => (await _file.create(
    recursive: true,
  )).writeAsBytes(sealed(values), flush: true);

  static List<int> sealed(Map<String, String> values) =>
      utf8.encode('$_seal${jsonEncode(values)}');

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => (await _load())[key];

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _load();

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
  }) async => _save({...await _load(), key: value!});

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _save({...await _load()}..remove(key));

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (_file.existsSync()) await _file.delete();
  }
}

SecretStore _inIsolate(String path) {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  return SecretStore(
    storage: DeviceStorage(
      _WindowsPlugin(Directory(path)),
      file: SecretsFile(directory: () async => Directory(path)),
    ),
  );
}

Future<void> _writeMany(String path, String who, int count) async {
  final secrets = _inIsolate(path);
  for (var i = 0; i < count; i++) {
    await secrets.write('$who$i', 'value');
  }
}

Future<void> _writeMatrixKey(String path, String key) =>
    _inIsolate(path).writeMatrixDatabaseKey(key);

/// The secrets on Windows, where all of them share one file that other
/// programs can hold.
void main() {
  late Directory directory;
  late File file;
  late File copy;
  late SecretStore secrets;

  /// The files another program holds.
  late Set<String> held;

  /// Lets go of them after so many refused attempts; null for never.
  int? refusals;

  /// Whether they can still be read, only not replaced.
  late bool onlyReplacing;

  SecretStore start({
    Duration patience = Duration.zero,
    Duration lockPatience = const Duration(milliseconds: 200),
  }) => SecretStore(
    storage: DeviceStorage(
      _WindowsPlugin(directory),
      file: SecretsFile(
        directory: () async => directory,
        patience: patience,
        lockPatience: lockPatience,
        beforeAccess: (file, {required replacing}) {
          if (onlyReplacing && !replacing) return;
          if (!held.contains(p.basename(file.path))) return;
          if (refusals case final left?) {
            if (left == 0) return held.clear();
            refusals = left - 1;
          }
          throw FileSystemException(
            'Cannot open file',
            file.path,
            const OSError('The process cannot access the file', 32),
          );
        },
      ),
    ),
  );

  Map<String, String> entries(File file) =>
      (jsonDecode(file.readAsStringSync().substring('sealed:'.length)) as Map)
          .cast<String, String>();

  void put(File file, Map<String, String> values) =>
      file.writeAsBytesSync(_WindowsPlugin.sealed(values));

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    directory = Directory.systemTemp.createTempSync('windows-secrets');
    file = File(p.join(directory.path, SecretsFile.fileName));
    copy = File(p.join(directory.path, 'weft', 'secrets.copy'));
    held = {};
    refusals = null;
    onlyReplacing = false;
    secrets = start();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    directory.deleteSync(recursive: true);
  });

  group('while another program holds the file', () {
    late String indexKey;
    late List<int> before;

    setUp(() async {
      indexKey = newIndexKey();
      await secrets.writeMatrixDatabaseKey('matrix');
      await secrets.write(SecretStore.llmApiKey, 'llm');
      await secrets.indexKeys.write(indexKey);
      before = file.readAsBytesSync();
      held.add(SecretsFile.fileName);
    });

    test('nothing in it reads as gone', () async {
      await expectLater(secrets.indexKeys.read(), throwsA(isA<SecretsBusy>()));
      await expectLater(
        secrets.readMatrixDatabaseKey(),
        throwsA(isA<SecretsBusy>()),
      );
      await expectLater(
        secrets.read(SecretStore.llmApiKey),
        throwsA(isA<SecretsBusy>()),
      );
      expect(file.readAsBytesSync(), before);

      held.clear();
      expect(await secrets.indexKeys.read(), indexKey);
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
      expect(await secrets.read(SecretStore.llmApiKey), 'llm');
    });

    test('nothing is written over it or deleted', () async {
      final busy = throwsA(isA<SecretsBusy>());
      await expectLater(secrets.write('other', 'value'), busy);
      await expectLater(secrets.indexKeys.write(newIndexKey()), busy);
      await expectLater(secrets.delete(SecretStore.llmApiKey), busy);
      await expectLater(secrets.deleteAll(), busy);
      expect(file.readAsBytesSync(), before);
    });

    test('a moment of it is not noticed', () async {
      refusals = 2;
      final patient = start(patience: const Duration(seconds: 30));
      expect(await patient.indexKeys.read(), indexKey);
      held.add(SecretsFile.fileName);
      refusals = 2;
      await patient.write('other', 'value');
      expect(entries(file), containsPair('other', 'value'));
      expect(entries(file), containsPair(KeychainIndexKeys.entry, indexKey));
    });

    test(
      'a write that finds it held only at the end changes nothing',
      () async {
        held.clear();
        final late = SecretStore(
          storage: DeviceStorage(
            _WindowsPlugin(directory),
            file: SecretsFile(
              directory: () async => directory,
              patience: Duration.zero,
              // Read, and held by the time it is to be replaced.
              beforeAccess: (_, {required replacing}) =>
                  replacing ? throw const FileSystemException('held') : null,
            ),
          ),
        );
        await expectLater(
          late.write('other', 'value'),
          throwsA(isA<SecretsBusy>()),
        );
        expect(file.readAsBytesSync(), before);
        expect(copy.parent.listSync().map((f) => p.basename(f.path)).toSet(), {
          'secrets.copy',
          'secrets.lock',
        });
      },
    );

    test('an encrypted index waits, and opens afterwards', () async {
      held.clear();
      final index = p.join(directory.path, 'index');
      Future<WeftDatabase> open() =>
          WeftDatabase.open(directoryOverride: index, keys: secrets.indexKeys);
      (await open()).dispose();

      held.add(SecretsFile.fileName);
      await expectLater(open(), throwsA(isA<IndexKeyUnavailableException>()));
      expect(file.readAsBytesSync(), before);
      held.clear();
      final db = await open();
      addTearDown(db.dispose);
      expect(db.encrypted, isTrue);
    });

    test('an index without encryption is not told to need a keyring', () async {
      final db = await WeftDatabase.open(
        directoryOverride: p.join(directory.path, 'index'),
        keys: secrets.indexKeys,
      );
      addTearDown(db.dispose);
      expect(db.encryption, IndexEncryption.pending);
      expect(file.readAsBytesSync(), before);
    });
  });

  group('the copy gives back', () {
    test('a damaged file', () async {
      final key = newIndexKey();
      await secrets.indexKeys.write(key);
      file.writeAsStringSync('torn');
      expect(await secrets.indexKeys.read(), key);
      expect(entries(file), {KeychainIndexKeys.entry: key});
    });

    test('a deleted file', () async {
      final key = newIndexKey();
      await secrets.indexKeys.write(key);
      file.deleteSync();
      expect(await secrets.indexKeys.read(), key);
      expect(file.existsSync(), isTrue);
    });

    test('the index key a file lacks, and leaves the rest of it', () async {
      final key = newIndexKey();
      await secrets.write(SecretStore.llmApiKey, 'old');
      await secrets.indexKeys.write(key);
      put(file, {SecretStore.llmApiKey: 'new', 'pin': '1'});
      expect(await secrets.indexKeys.read(), key);
      final expected = {
        SecretStore.llmApiKey: 'new',
        'pin': '1',
        KeychainIndexKeys.entry: key,
      };
      expect(entries(file), expected);
      expect(entries(copy), expected);
    });

    test('the Matrix key a file lacks, though it has the index key', () async {
      final key = newIndexKey();
      await secrets.writeMatrixDatabaseKey('matrix');
      await secrets.indexKeys.write(key);
      put(file, {KeychainIndexKeys.entry: key});
      expect(await secrets.indexKeys.read(), key);
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
      expect(entries(copy), containsPair('matrix_database_key', 'matrix'));
    });

    test('no entry the user removed', () async {
      final key = newIndexKey();
      await secrets.write(SecretStore.llmApiKey, 'llm');
      await secrets.indexKeys.write(key);
      put(file, {'pin': '1'});
      await secrets.indexKeys.read();
      expect(entries(file).keys, {'pin', KeychainIndexKeys.entry});
    });

    test('the key, once it can be read itself', () async {
      final key = newIndexKey();
      await secrets.indexKeys.write(key);
      put(file, {'pin': '1'});
      held.add('secrets.copy');
      await expectLater(secrets.indexKeys.read(), throwsA(isA<SecretsBusy>()));
      expect(entries(file), {'pin': '1'});
      held.clear();
      expect(await secrets.indexKeys.read(), key);
    });
  });

  group('a key that is really lost is told as lost:', () {
    late String index;

    Future<WeftDatabase> open() =>
        WeftDatabase.open(directoryOverride: index, keys: secrets.indexKeys);

    setUp(() async {
      index = p.join(directory.path, 'index');
      (await open()).dispose();
    });

    final lost = throwsA(
      isA<IndexUnreadableException>().having(
        (e) => e.keyMissing,
        'keyMissing',
        isTrue,
      ),
    );

    test('no file and no copy', () async {
      file.deleteSync();
      copy.deleteSync();
      await expectLater(open(), lost);
    });

    test('a file and a copy without it', () async {
      put(file, {'pin': '1'});
      put(copy, {'pin': '1'});
      await expectLater(open(), lost);
      expect(entries(file), {'pin': '1'});
    });

    test('a file and a copy that no longer decrypt', () async {
      file.writeAsStringSync('torn');
      copy.writeAsStringSync('torn');
      // The first look finds the damage, the next one that nothing is left.
      await expectLater(open(), throwsA(isA<IndexKeyUnavailableException>()));
      await expectLater(open(), lost);
      expect(copy.readAsStringSync(), 'torn');
    });
  });

  group('the Matrix key', () {
    late String key;

    setUp(() async {
      key = newIndexKey();
      await secrets.indexKeys.write(key);
      await secrets.writeMatrixDatabaseKey('matrix');
    });

    test('comes back from the copy without the index having been '
        'opened', () async {
      put(file, {'pin': '1'});
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
      expect(entries(file), containsPair('matrix_database_key', 'matrix'));
      expect(entries(file), containsPair('pin', '1'));
    });

    test('is not none while the copy that has it is held', () async {
      put(file, {KeychainIndexKeys.entry: key});
      held.add('secrets.copy');
      // The index has its key and opens.
      expect(await secrets.indexKeys.read(), key);
      await expectLater(
        secrets.readMatrixDatabaseKey(),
        throwsA(isA<SecretsBusy>()),
      );
      held.clear();
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
    });

    test('is not none when neither key can be put back', () async {
      put(file, {'pin': '1'});
      // Free to be read, held when it is to be replaced.
      onlyReplacing = true;
      held.add(SecretsFile.fileName);
      await expectLater(secrets.indexKeys.read(), throwsA(isA<SecretsBusy>()));
      await expectLater(
        secrets.readMatrixDatabaseKey(),
        throwsA(isA<SecretsBusy>()),
      );
      expect(entries(file), {'pin': '1'});
      held.clear();
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
      expect(await secrets.indexKeys.read(), key);
    });

    test('is not none when there is no room to put it back', () async {
      put(file, {'pin': '1'});
      // Where the new file is written first, before it takes its place.
      final part = Directory(
        p.join(directory.path, 'weft', '${SecretsFile.fileName}.part'),
      )..createSync();
      await expectLater(
        secrets.readMatrixDatabaseKey(),
        throwsA(isA<SecretsBusy>()),
      );
      part.deleteSync();
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
    });

    test('is in the copy as soon as it is written', () async {
      expect(entries(copy), {
        KeychainIndexKeys.entry: key,
        'matrix_database_key': 'matrix',
      });
      file.writeAsStringSync('torn');
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
      expect(await secrets.indexKeys.read(), key);
    });

    test('is none when neither the file nor the copy has it', () async {
      put(file, {KeychainIndexKeys.entry: key});
      put(copy, {KeychainIndexKeys.entry: key});
      expect(await secrets.readMatrixDatabaseKey(), isNull);
    });
  });

  group('a damaged file', () {
    List<File> damaged() => [
      for (final file in copy.parent.listSync().whereType<File>())
        if (p.basename(file.path).startsWith('secrets.damaged')) file,
    ];

    test('goes once the copy has given both keys back', () async {
      await secrets.indexKeys.write(newIndexKey());
      await secrets.writeMatrixDatabaseKey('matrix');
      file.writeAsStringSync('torn');
      await secrets.indexKeys.read();
      expect(file.existsSync(), isTrue);
      expect(damaged(), isEmpty);
    });

    test('stays when the copy had only one of them', () async {
      await secrets.indexKeys.write(newIndexKey());
      file.writeAsStringSync('torn');
      await secrets.indexKeys.read();
      expect(damaged().single.readAsStringSync(), 'torn');
    });

    test('without a copy stays for a week', () async {
      file
        ..writeAsStringSync('torn')
        ..setLastModifiedSync(DateTime(2020));
      await expectLater(secrets.indexKeys.read(), throwsFormatException);
      await secrets.indexKeys.read();
      damaged().single.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 8)),
      );
      await secrets.indexKeys.read();
      expect(damaged(), isEmpty);
    });

    test('from a clock that was ahead stays for a week from now', () async {
      file.writeAsStringSync('torn');
      await expectLater(secrets.indexKeys.read(), throwsFormatException);
      damaged().single.setLastModifiedSync(DateTime(2100));
      await secrets.indexKeys.read();
      final age = DateTime.now().difference(
        damaged().single.lastModifiedSync(),
      );
      expect(age.inHours, 0);
    });

    test('and a copy that do not decrypt are both kept when new keys are '
        'written', () async {
      file.writeAsStringSync('old file');
      copy
        ..createSync(recursive: true)
        ..writeAsStringSync('old copy');
      await expectLater(secrets.indexKeys.read(), throwsFormatException);
      await secrets.indexKeys.write(newIndexKey());
      await secrets.writeMatrixDatabaseKey('matrix');
      for (var starts = 0; starts < 2; starts++) {
        await start().indexKeys.read();
      }
      Set<String> kept() => {for (final f in damaged()) f.readAsStringSync()};
      expect(kept(), {'old file', 'old copy'});

      // Nor does a file that is gone, or the next damaged one, take them.
      file.deleteSync();
      await secrets.indexKeys.read();
      file.writeAsStringSync('torn');
      await secrets.indexKeys.read();
      expect(kept(), {'old file', 'old copy'});
    });

    test('is moved away only under the lock', () async {
      await secrets.indexKeys.write(newIndexKey());
      file.writeAsStringSync('torn');
      final other = sqlite3.open(p.join(copy.parent.path, 'secrets.lock'))
        ..execute('BEGIN EXCLUSIVE');
      addTearDown(other.close);
      await expectLater(
        start().read(SecretStore.llmApiKey),
        throwsA(isA<SecretsBusy>()),
      );
      expect(file.readAsStringSync(), 'torn');
    });
  });

  group('erasing everything', () {
    late String key;

    setUp(() async {
      key = newIndexKey();
      await secrets.write(SecretStore.llmApiKey, 'a token');
      await secrets.writeMatrixDatabaseKey('matrix');
      await secrets.indexKeys.write(key);
    });

    void expectNoToken() {
      for (final left in directory.listSync(recursive: true)) {
        if (left is! File) continue;
        expect(
          String.fromCharCodes(left.readAsBytesSync()),
          isNot(contains('a token')),
          reason: left.path,
        );
      }
    }

    Future<void> expectKeys(SecretStore secrets) async {
      expect(await secrets.indexKeys.read(), key);
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');
    }

    test('leaves no secret in any file but the database keys', () async {
      for (final name in ['secrets.damaged.1', 'secrets.copy.part']) {
        File(p.join(directory.path, 'weft', name)).writeAsStringSync('a token');
      }
      await secrets.deleteAll();
      expectNoToken();
      await expectKeys(secrets);
      // It is over: what is written now stays.
      await secrets.write(SecretStore.llmApiKey, 'new');
      expect(await start().read(SecretStore.llmApiKey), 'new');
    });

    test('brings nothing back from the copy of a file that is '
        'gone', () async {
      file.deleteSync();
      await secrets.deleteAll();
      expectNoToken();
      await expectKeys(secrets);
    });

    test('of files that do not decrypt leaves none of them', () async {
      file.writeAsStringSync('a token');
      copy.writeAsStringSync('a token');
      await secrets.deleteAll();
      expectNoToken();
    });

    for (final name in ['secrets.copy', SecretsFile.fileName]) {
      group('while $name is held', () {
        setUp(() async {
          held.add(name);
          await expectLater(secrets.deleteAll(), throwsA(isA<SecretsBusy>()));
        });

        test('leaves nothing that reads as there', () async {
          for (final secrets in [secrets, start()]) {
            expect(await secrets.read(SecretStore.llmApiKey), isNull);
          }
          held.clear();
          expect(await secrets.read(SecretStore.llmApiKey), isNull);
        });

        test('is finished by the next start', () async {
          held.clear();
          final next = start();
          expect(await next.indexKeys.read(), key);
          expectNoToken();
          await expectKeys(next);
        });

        test('is finished before the next secret is written, and spares '
            'it', () async {
          await expectLater(
            secrets.write(SecretStore.llmApiKey, 'new'),
            throwsA(isA<SecretsBusy>()),
          );
          held.clear();
          await secrets.write(SecretStore.llmApiKey, 'new');
          expectNoToken();
          for (final secrets in [secrets, start()]) {
            await expectKeys(secrets);
            expect(await secrets.read(SecretStore.llmApiKey), 'new');
          }
        });
      });
    }

    test('for good is done once it is noted, and only then', () async {
      held.add(SecretsFile.fileName);
      await secrets.eraseAll();
      expect(await secrets.read(SecretStore.llmApiKey), isNull);
      held.clear();
      await expectKeys(start());
      expectNoToken();

      await secrets.write(SecretStore.llmApiKey, 'a token');
      held.add(SecretsFile.fileName);
      // A directory in its place: the note cannot be made.
      final note = p.join(directory.path, 'weft', 'secrets.erase');
      Directory(note).createSync();
      await expectLater(secrets.eraseAll(), throwsA(anything));
    });

    test('that somebody else has finished is not done again', () async {
      await secrets.deleteAll();
      var again = false;
      await SecretsFile(
        directory: () async => directory,
      ).finishErasing(() async => again = true);
      expect(again, isFalse);
    });

    test('whose note cannot be removed lets nobody write', () async {
      held.add('secrets.erase');
      await expectLater(secrets.deleteAll(), throwsA(isA<SecretsBusy>()));
      expectNoToken();
      await expectLater(
        secrets.write(SecretStore.llmApiKey, 'new'),
        throwsA(isA<SecretsBusy>()),
      );
      held.clear();
      await secrets.write(SecretStore.llmApiKey, 'new');
      expect(await start().read(SecretStore.llmApiKey), 'new');
    });

    test('during a sign-in elsewhere spares what that writes', () async {
      final path = directory.path;
      final other = Isolate.run(() => _writeMany(path, 'new', 60));
      // Its first entries are from before, and may go.
      while (!entries(file).containsKey('new0')) {
        await Future<void>.delayed(Duration.zero);
      }
      final written = entries(file).keys.where((k) => k.startsWith('new'));
      final before = written.length;
      // The other one leaves the lock free only for moments.
      await start(lockPatience: const Duration(minutes: 1)).deleteAll();
      await other;
      final left = entries(file).keys.where((k) => k.startsWith('new')).toSet();
      expect(entries(file).values, isNot(contains('a token')));
      // One erasing takes a run of the first, and none after them.
      final first = 60 - left.length;
      expect(first, greaterThanOrEqualTo(before));
      expect(left, {for (var i = first; i < 60; i++) 'new$i'});
    });
  });

  test('two processes writing at once lose nothing', () async {
    const each = 60;
    final path = directory.path;
    await Future.wait([
      for (final who in ['a', 'b', 'c'])
        Isolate.run(() => _writeMany(path, who, each)),
    ]);
    expect(entries(file), {
      for (final who in ['a', 'b', 'c'])
        for (var i = 0; i < each; i++) '$who$i': 'value',
    });
  });

  test('a key put back does not replace one written meanwhile', () async {
    await secrets.writeMatrixDatabaseKey('old');
    put(file, {});
    final path = directory.path;
    // Both look, one with a new key and one with what the copy has.
    await Future.wait([
      Isolate.run(() => _writeMatrixKey(path, 'new')),
      secrets.indexKeys.read(),
    ]);
    expect(await secrets.readMatrixDatabaseKey(), 'new');
  });

  test('an index whose key could not be written is not told to need a '
      'keyring', () async {
    onlyReplacing = true;
    held.add(SecretsFile.fileName);
    final db = await WeftDatabase.open(
      directoryOverride: p.join(directory.path, 'index'),
      keys: secrets.indexKeys,
    );
    addTearDown(db.dispose);
    expect(db.encryption, IndexEncryption.pending);
  });

  test('a file that never had a key has none', () async {
    expect(await secrets.indexKeys.read(), isNull);
    file.writeAsStringSync('torn');
    await expectLater(secrets.indexKeys.read(), throwsFormatException);
    expect(await secrets.indexKeys.read(), isNull);
  });
}
