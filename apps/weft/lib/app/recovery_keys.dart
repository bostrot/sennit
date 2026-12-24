import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'localisation.dart';

/// The recovery key Sennit made on this device, in the platform keychain
/// until the user has saved it.
///
/// Outside the settings on purpose: those are synced between devices and go
/// into backups, and this key opens every message of the account. Signing out
/// leaves it, so that signing in again finds it; emptying the app does not.
class KeychainRecoveryKeys implements RecoveryKeyStore {
  KeychainRecoveryKeys([SecretStore? secrets])
    : _secrets = secrets ?? SecretStore();

  final SecretStore _secrets;

  static String _entry(String userId) =>
      '${SecretStore.recoveryKeyPrefix}$userId';

  @override
  Future<KeptRecoveryKey?> read(String userId) async =>
      KeptRecoveryKey.decode(await _secrets.read(_entry(userId)));

  @override
  Future<void> write(String userId, KeptRecoveryKey key) =>
      _secrets.write(_entry(userId), key.encode());

  @override
  Future<void> delete(String userId) => _secrets.delete(_entry(userId));
}

/// What to tell the user about a failed step with their encryption keys.
String keyErrorText(AppL10n l10n, Object error) {
  final problem = error is KeyBackupException ? error.problem : null;
  return switch (problem) {
    KeyBackupProblem.unavailable => l10n.keyProblemUnavailable,
    KeyBackupProblem.alreadySetUp => l10n.keyProblemAlreadySetUp,
    KeyBackupProblem.notChecked => l10n.keyProblemNotChecked,
    KeyBackupProblem.refused => l10n.keyProblemRefused,
    KeyBackupProblem.incomplete => l10n.keyProblemIncomplete,
    KeyBackupProblem.noRecoveryKey => l10n.keyProblemNoKey,
    KeyBackupProblem.wrongKey => l10n.keyProblemWrongKey,
    KeyBackupProblem.notConfirmed => l10n.keyProblemNotConfirmed,
    null => switch (error) {
      KeyBackupException(:final message) => message,
      _ => l10n.unlockFailed,
    },
  };
}
