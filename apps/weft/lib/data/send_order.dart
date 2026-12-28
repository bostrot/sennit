/// Lets a message wait for an earlier one.
///
/// A narrow interface rather than a method on `ChatRepository`, for the reason
/// `AttachmentPreparer` gives.
abstract interface class SendOrder {
  /// Completes when the message sent as [id] is out, or refused, or after
  /// [atMost]. At once when nothing waits under that id.
  Future<void> waitForSend(String id, {Duration atMost});
}
