/// Windows only; see `secrets_file_native.dart`.
class SecretsFile {
  Future<T> use<T>(Future<T> Function() action) => action();

  Future<T?> inCopy<T extends Object>(Future<T> Function() action) async =>
      null;

  Future<void> refreshCopy() async {}

  Future<bool> restoreIfMissing() async => false;
}
