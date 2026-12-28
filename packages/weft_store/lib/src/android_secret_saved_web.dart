/// The browser build runs on no Android and has no files to look at.
class AndroidSecretSaved {
  Future<void> during(String key, Future<void> Function() write) => write();
}

class SecretNotSavedException implements Exception {
  const SecretNotSavedException();
}
