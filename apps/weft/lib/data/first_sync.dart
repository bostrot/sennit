/// Whether this device is still receiving the account for the first time.
///
/// A narrow interface for the reason `ThreadReader` is one: the many fakes
/// that `implements ChatRepository` should not each grow a member they have
/// no use for.
abstract interface class FirstSyncState {
  /// True from signing in until the first sync is stored. Until then a chat
  /// that is not here may simply not have arrived yet.
  bool get receivingFirstSync;
}
