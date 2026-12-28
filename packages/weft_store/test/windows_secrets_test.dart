import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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

  SecretStore start({Duration patience = Duration.zero}) => SecretStore(
    storage: DeviceStorage(
      _WindowsPlugin(directory),
      file: SecretsFile(
        directory: () async => directory,
        patience: patience,
        beforeAccess: (file) {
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
        var asked = 0;
        final late = SecretStore(
          storage: DeviceStorage(
            _WindowsPlugin(directory),
            file: SecretsFile(
              directory: () async => directory,
              patience: Duration.zero,
              // Read, and held by the time it is to be replaced.
              beforeAccess: (_) =>
                  asked++ == 0 ? null : throw const FileSystemException('held'),
            ),
          ),
        );
        await expectLater(
          late.write('other', 'value'),
          throwsA(isA<SecretsBusy>()),
        );
        expect(file.readAsBytesSync(), before);
        expect(copy.parent.listSync().map((f) => p.basename(f.path)), [
          'secrets.copy',
        ]);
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
    test('a damaged file, which is kept aside', () async {
      final key = newIndexKey();
      await secrets.indexKeys.write(key);
      file.writeAsStringSync('torn');
      expect(await secrets.indexKeys.read(), key);
      expect(entries(file), {KeychainIndexKeys.entry: key});
      expect(
        File(
          p.join(directory.path, 'weft', 'secrets.damaged'),
        ).readAsStringSync(),
        'torn',
      );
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

  test('a file that never had a key has none', () async {
    expect(await secrets.indexKeys.read(), isNull);
    file.writeAsStringSync('torn');
    await expectLater(secrets.indexKeys.read(), throwsFormatException);
    expect(await secrets.indexKeys.read(), isNull);
  });
}
