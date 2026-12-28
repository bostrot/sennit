/// The device's secure storage cannot be asked. It says nothing about what is
/// in there: an entry that cannot be read is never one that is gone.
sealed class SecretsUnavailable implements Exception {
  const SecretsUnavailable();
}

/// There is a secure storage and it does not answer now: a keyring that stays
/// locked, or a file another program holds. Asking again later is the remedy.
class SecretsBusy extends SecretsUnavailable {
  const SecretsBusy();

  @override
  String toString() => 'The secure storage of this device does not answer';
}

/// This Linux session has no secret service, neither running nor one that
/// would be started when asked. There may be one again another time.
class SecretServiceMissing extends SecretsUnavailable {
  const SecretServiceMissing();

  @override
  String toString() => 'This session has no secret service';
}
