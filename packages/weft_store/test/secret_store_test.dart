import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_store/weft_store.dart';

/// A keychain in memory that notes, after every change, whether the Matrix
/// database key was still there: what a database opened at that moment from
/// another isolate would have read.
class _RecordingStorage extends FlutterSecureStorage {
  _RecordingStorage(Map<String, String> values) : _values = {...values};

  final Map<String, String> _values;
  final List<bool> databaseKeyPresentAfterEachChange = [];

  void _changed() => databaseKeyPresentAfterEachChange.add(
    _values.containsKey(SecretStore.matrixDatabaseKey),
  );

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _values[key];

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => {..._values};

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
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    _changed();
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
    _values.remove(key);
    _changed();
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _values.clear();
    _changed();
  }
}

void main() {
  group('on Android', () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    late List<MethodCall> calls;
    late bool opens;
    late bool opensOnContainsKey;
    late Map<String, String?> entries;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      calls = [];
      opens = true;
      opensOnContainsKey = false;
      // Null stands for an entry that does not decrypt.
      entries = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            final key = (call.arguments as Map)['key'] as String;
            if (opensOnContainsKey && call.method == 'containsKey') {
              opens = true;
            }
            if (!opens) throw PlatformException(code: 'keystore');
            if (call.method == 'containsKey') return entries.containsKey(key);
            if (entries.containsKey(key) && entries[key] == null) {
              throw PlatformException(code: 'AEADBadTagException');
            }
            return entries[key];
          });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('no read asks the plugin to delete what it cannot read', () async {
      await SecretStore().read(SecretStore.calendarIcsUrl);
      await SecretStore().readMatrixDatabaseKey();
      for (final call in calls) {
        final options = (call.arguments as Map)['options'] as Map;
        expect(options['resetOnError'], 'false', reason: call.method);
      }
    });

    test(
      'a damaged entry is told from a keychain that does not open',
      () async {
        entries[SecretStore.calendarIcsUrl] = null;
        await expectLater(
          SecretStore().read(SecretStore.calendarIcsUrl),
          throwsA(isA<SecretDamaged>()),
        );
        opens = false;
        await expectLater(
          SecretStore().read(SecretStore.calendarIcsUrl),
          throwsA(isA<PlatformException>()),
        );
      },
    );

    test(
      'a keychain that opens a moment late has no damaged entries',
      () async {
        for (final (name, read) in [
          (
            SecretStore.calendarIcsUrl,
            () => SecretStore().read(SecretStore.calendarIcsUrl),
          ),
          (
            SecretStore.matrixDatabaseKey,
            () => SecretStore().readMatrixDatabaseKey(),
          ),
        ]) {
          entries[name] = 'kept';
          // The read finds it busy; the question whether there is an entry is
          // what opens it.
          opens = false;
          opensOnContainsKey = true;
          expect(await read(), 'kept', reason: name);
        }
      },
    );

    test(
      'the database key: damaged reads as none, not opening throws',
      () async {
        entries[SecretStore.matrixDatabaseKey] = null;
        expect(await SecretStore().readMatrixDatabaseKey(), isNull);
        opens = false;
        await expectLater(
          SecretStore().readMatrixDatabaseKey(),
          throwsA(isA<PlatformException>()),
        );
      },
    );
  });

  test('deleteAll forgets the credentials but never the database keys, '
      'not even for a moment', () async {
    final storage = _RecordingStorage({
      SecretStore.matrixDatabaseKey: 'database-key',
      KeychainIndexKeys.entry: 'index-key',
      SecretStore.llmApiKey: 'llm',
      SecretStore.personMemory: 'notes',
      'app_lock.pin': 'pin',
    });
    final secrets = SecretStore(storage: storage);

    await secrets.deleteAll();

    expect(await storage.readAll(), {
      SecretStore.matrixDatabaseKey: 'database-key',
      KeychainIndexKeys.entry: 'index-key',
    });
    expect(storage.databaseKeyPresentAfterEachChange, isNotEmpty);
    expect(storage.databaseKeyPresentAfterEachChange, everyElement(isTrue));
  });

  test('deleteAll on a Mac is over at once, and keeps the database keys, '
      'which the next databases take', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final storage = _RecordingStorage({
      SecretStore.matrixDatabaseKey: 'database-key',
      KeychainIndexKeys.entry: 'index-key',
      SecretStore.llmApiKey: 'llm',
    });
    final secrets = SecretStore(storage: storage);

    await secrets.deleteAll();

    expect(await secrets.read(SecretStore.llmApiKey), isNull);
    expect(await secrets.readMatrixDatabaseKey(), 'database-key');
    expect(await secrets.indexKeys.read(), 'index-key');
    expect(storage.databaseKeyPresentAfterEachChange, everyElement(isTrue));
  });

  test('deleteAll without a database key empties the store', () async {
    final storage = _RecordingStorage({SecretStore.llmApiKey: 'llm'});

    await SecretStore(storage: storage).deleteAll();

    expect(await storage.readAll(), isEmpty);
  });
}
