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
  test('deleteAll forgets the credentials but never the database key, '
      'not even for a moment', () async {
    final storage = _RecordingStorage({
      SecretStore.matrixDatabaseKey: 'database-key',
      SecretStore.llmApiKey: 'llm',
      SecretStore.personMemory: 'notes',
      'app_lock.pin': 'pin',
    });
    final secrets = SecretStore(storage: storage);

    await secrets.deleteAll();

    expect(await storage.readAll(), {
      SecretStore.matrixDatabaseKey: 'database-key',
    });
    expect(storage.databaseKeyPresentAfterEachChange, isNotEmpty);
    expect(storage.databaseKeyPresentAfterEachChange, everyElement(isTrue));
  });

  test('deleteAll without a database key empties the store', () async {
    final storage = _RecordingStorage({SecretStore.llmApiKey: 'llm'});

    await SecretStore(storage: storage).deleteAll();

    expect(await storage.readAll(), isEmpty);
  });
}
