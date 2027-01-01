/// Sending what is worth nothing later: it goes out now or not at all, and
/// never waits in the send queue.
///
/// Not a member of `ChatRepository`, for the same reason as `OnceSender`.
abstract interface class TimelySender {
  /// Sends [body] to [chatId] as the message called [id], before [until].
  ///
  /// True once it is out. False when it is not, and then it never will be:
  /// nothing of it is left waiting. Null when the account was closed before
  /// that was known: [settleSend] says so later.
  Future<bool?> sendBefore(
    String chatId,
    String body, {
    required String id,
    required DateTime until,
  });

  /// What became of a [sendBefore] the app was stopped in: whether it got
  /// out. If not, it is taken back, so that it never does. It was sent after
  /// [since]; the same words before that are another message.
  Future<bool?> settleSend(
    String chatId,
    String body, {
    required String id,
    required DateTime since,
  });
}
