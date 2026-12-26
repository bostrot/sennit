/// Windows only; see `secrets_copy_native.dart`.
class SecretsCopy {
  Future<void> refresh() async {}

  Future<bool> restoreIfMissing() async => false;

  Future<void> delete() async {}
}
