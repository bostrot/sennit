/// Where the key of the Matrix database is kept.
///
/// The database holds the session's access token, this device's encryption
/// keys and every message it has synced, so on disk it is encrypted, and its
/// key lives in the platform keychain rather than beside it. An interface so
/// this package needs no keychain plugin and tests need no keychain.
abstract interface class MatrixDatabaseKeyStore {
  /// The key, or null when none was ever stored or it is gone. Throws when
  /// the keychain cannot be asked at all.
  Future<String?> read();

  Future<void> write(String key);
}
