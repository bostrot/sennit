/// Windows only; see `secrets_file_native.dart`.
class SecretsFile {
  Future<T> use<T>(Future<T> Function() action, {bool writes = false}) =>
      action();

  Future<void> align({
    required Set<String> keep,
    required Future<Map<String, String>> Function() readAll,
    required Future<void> Function(String key, String value) write,
  }) async {}

  Future<bool> get eraseOwed async => false;

  Future<void> erase(Future<void> Function() body) async {}

  Future<void> finishErasing(Future<void> Function() body) async {}

  Future<void> eraseEntries({
    required Set<String> keep,
    required Future<Map<String, String>> Function() readAll,
    required Future<void> Function(String key, String value) write,
    required Future<void> Function() deleteAll,
  }) async {}
}
