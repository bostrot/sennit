import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_store/src/device_storage.dart';
import 'package:weft_store/src/index_key.dart';
import 'package:weft_store/src/secret_service_native.dart';
import 'package:weft_store/src/secrets_file_native.dart';
import 'package:weft_store/weft_store.dart';

/// The plugin over a keyring that can refuse.
class _LinuxPlugin extends FlutterSecureStorage {
  final values = <String, String>{};
  PlatformException? refusal;
  int asked = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    asked++;
    if (refusal case final refusal?) throw refusal;
    return values[key];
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
  }) async {
    asked++;
    if (refusal case final refusal?) throw refusal;
    values[key] = value!;
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (refusal case final refusal?) throw refusal;
    return {...values};
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (refusal case final refusal?) throw refusal;
    values.remove(key);
  }
}

/// A bus with services it would start when asked.
class _Bus extends DBusServer {
  _Bus(this._activatable);

  final List<String> _activatable;

  @override
  List<String> get activatableNames => _activatable;
}

void main() {
  late _LinuxPlugin plugin;
  bool? there;
  late int lookups;
  late SecretStore secrets;
  late Directory directory;

  final locked = PlatformException(code: 'KeyringLocked');
  final failed = PlatformException(code: 'Libsecret error', message: 'any');

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    plugin = _LinuxPlugin();
    there = true;
    lookups = 0;
    directory = Directory.systemTemp.createTempSync('linux-secrets');
    secrets = SecretStore(
      storage: DeviceStorage(
        plugin,
        file: SecretsFile(directory: () async => directory),
        serviceThere: () async {
          lookups++;
          return there;
        },
      ),
    );
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    directory.deleteSync(recursive: true);
  });

  Future<WeftDatabase> open() => WeftDatabase.open(
    directoryOverride: directory.path,
    keys: secrets.indexKeys,
  );

  test('a missing service is told without asking the plugin', () async {
    there = false;
    await expectLater(
      secrets.read('any'),
      throwsA(isA<SecretServiceMissing>()),
    );
    expect(plugin.asked, 0);
  });

  test('a locked or failing service is there', () async {
    for (final refusal in [locked, failed]) {
      plugin.refusal = refusal;
      await expectLater(secrets.read('any'), throwsA(isA<SecretsBusy>()));
    }
    there = null;
    plugin.refusal = locked;
    await expectLater(secrets.read('any'), throwsA(isA<SecretsBusy>()));
  });

  test('without a bus the plugin decides', () async {
    there = null;
    expect(await secrets.read('any'), isNull);
    plugin.refusal = failed;
    await expectLater(
      secrets.read('any'),
      throwsA(isA<SecretServiceMissing>()),
    );
  });

  test('damaged contents stay the error they are', () async {
    plugin.refusal = PlatformException(code: 'StorageError');
    await expectLater(secrets.read('any'), throwsA(isA<PlatformException>()));
  });

  test('entries read together look for the service once', () async {
    await Future.wait([for (var i = 0; i < 9; i++) secrets.read('$i')]);
    expect(lookups, 1);
    await secrets.read('later');
    expect(lookups, 2);
  });

  test('without a service the index opens and says it is not '
      'encrypted', () async {
    there = false;
    var db = await open();
    expect(db.encryption, IndexEncryption.noKeyStore);
    SettingsStore(db).setString('kept', 'yes');
    db.dispose();
    db = await open();
    addTearDown(db.dispose);
    expect(db.encryption, IndexEncryption.noKeyStore);
    expect(SettingsStore(db).getString('kept'), 'yes');
  });

  test('an encrypted index waits for its key whether the service is missing '
      'or locked', () async {
    (await open()).dispose();
    there = false;
    await expectLater(open(), throwsA(isA<IndexKeyUnavailableException>()));
    there = true;
    plugin.refusal = locked;
    await expectLater(open(), throwsA(isA<IndexKeyUnavailableException>()));
    plugin.refusal = null;
    final db = await open();
    addTearDown(db.dispose);
    expect(db.encrypted, isTrue);
  });

  test('a key gone from a service that answers is lost', () async {
    (await open()).dispose();
    plugin.values.clear();
    await expectLater(open(), throwsA(isA<IndexUnreadableException>()));
  });

  group('erasing everything', () {
    late String key;

    setUp(() async {
      key = newIndexKey();
      await secrets.indexKeys.write(key);
      await secrets.writeMatrixDatabaseKey('matrix');
      await secrets.write(SecretStore.llmApiKey, 'a token');
    });

    test('leaves the database keys', () async {
      await secrets.deleteAll();
      expect(plugin.values.values, {key, 'matrix'});
      await secrets.write(SecretStore.llmApiKey, 'new');
      expect(await secrets.read(SecretStore.llmApiKey), 'new');
    });

    for (final (what, refuse) in [
      ('missing', () => there = false),
      ('locked', () => plugin.refusal = locked),
    ]) {
      test('with the keyring $what is finished when it is back', () async {
        refuse();
        await expectLater(
          secrets.deleteAll(),
          throwsA(isA<SecretsUnavailable>()),
        );
        there = true;
        plugin.refusal = null;
        expect(await secrets.read(SecretStore.llmApiKey), isNull);
        // As every start does first.
        expect(await secrets.indexKeys.read(), key);
        expect(plugin.values.values, {key, 'matrix'});
      });

      test('with the keyring $what spares what is written after', () async {
        refuse();
        await expectLater(
          secrets.deleteAll(),
          throwsA(isA<SecretsUnavailable>()),
        );
        there = true;
        plugin.refusal = null;
        await secrets.write('other', 'new');
        expect(await secrets.indexKeys.read(), key);
        expect(plugin.values.values, {key, 'matrix', 'new'});
      });
    }
  });

  group('on a real bus', () {
    // The package signs in to a bus on Linux only; CI runs these.
    final noBus = Platform.isLinux ? false : 'needs Linux';
    late Directory socket;

    setUp(() => socket = Directory('/tmp').createTempSync('bus'));
    tearDown(() => socket.deleteSync(recursive: true));

    Future<String> listen(List<String> activatable) async {
      final bus = _Bus(activatable);
      addTearDown(bus.close);
      final address = await bus.listenAddress(
        DBusAddress('unix:path=${socket.path}/bus'),
      );
      return address.value;
    }

    test('without the service', () async {
      expect(await secretServiceOn(await listen(['org.a11y.Bus'])), isFalse);
    }, skip: noBus);

    test('with one that starts when asked', () async {
      expect(
        await secretServiceOn(await listen(['org.freedesktop.secrets'])),
        isTrue,
      );
    }, skip: noBus);

    test('with one that runs', () async {
      final address = await listen(const []);
      final keyring = DBusClient(DBusAddress(address));
      addTearDown(keyring.close);
      await keyring.requestName('org.freedesktop.secrets');
      expect(await secretServiceOn(address), isTrue);
    }, skip: noBus);

    test('that is not there', () async {
      expect(await secretServiceOn('unix:path=${socket.path}/none'), isNull);
      expect(await secretServiceOn('nonsense'), isNull);
    });
  });
}
