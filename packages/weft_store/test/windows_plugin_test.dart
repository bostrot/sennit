import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft_store/src/device_storage.dart';
import 'package:weft_store/src/index_key.dart';
import 'package:weft_store/src/secrets_file_native.dart';
import 'package:weft_store/weft_store.dart';

/// [SecretsFile] with the plugin itself, so an update of it that reads its
/// file in another way is noticed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late File file;
  late SecretsFile secretsFile;
  const plugin = FlutterSecureStorage();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FlutterSecureStorageWindows.registerWith();
    directory = Directory.systemTemp.createTempSync('windows-plugin');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    file = File(p.join(directory.path, SecretsFile.fileName));
    secretsFile = SecretsFile(
      directory: () async => directory,
      patience: Duration.zero,
    );
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    directory.deleteSync(recursive: true);
  });

  test('the plugin gets what was read, not the file', () async {
    file.writeAsStringSync('not encrypted');
    // Without Windows it fails at decrypting, which takes having read it. A
    // plugin that looked at the disk would find nothing and answer null.
    await expectLater(
      secretsFile.use(() {
        file.deleteSync();
        return plugin.read(key: 'any');
      }),
      throwsA(anything),
    );
    expect(await secretsFile.use(() => plugin.read(key: 'any')), isNull);
  });

  test(
    'on Windows, secrets survive a file that is locked',
    () async {
      final secrets = SecretStore(
        storage: DeviceStorage(plugin, file: secretsFile),
      );
      final key = newIndexKey();
      await secrets.indexKeys.write(key);
      await secrets.writeMatrixDatabaseKey('matrix');
      final before = file.readAsBytesSync();

      final other = await file.open(mode: FileMode.append);
      await other.lock(FileLock.blockingExclusive);
      final busy = throwsA(isA<SecretsBusy>());
      await expectLater(secrets.indexKeys.read(), busy);
      await expectLater(secrets.readMatrixDatabaseKey(), busy);
      await expectLater(secrets.write('other', 'value'), busy);
      await other.unlock();
      await other.close();

      expect(file.readAsBytesSync(), before);
      expect(await secrets.indexKeys.read(), key);
      expect(await secrets.readMatrixDatabaseKey(), 'matrix');

      // Gone from the file, still in the copy.
      await plugin.delete(key: KeychainIndexKeys.entry);
      expect(await plugin.read(key: KeychainIndexKeys.entry), isNull);
      expect(await secrets.indexKeys.read(), key);
      expect(await plugin.read(key: KeychainIndexKeys.entry), key);
    },
    skip: Platform.isWindows ? false : 'needs Windows',
  );
}
