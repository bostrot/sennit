/// Sending and reading for something that may be asked twice.
///
/// A button pressed on a push is written down first and done afterwards, and
/// the app can be stopped in between; at the next start it is done again.
/// Not a member of [ChatRepository], for the same reason as
/// `SendQueueSource`: only the Matrix repository can tell.
abstract interface class OnceSender {
  /// Sends [body] to [chatId] unless the message called [id] was already on
  /// its way, by whichever of the chat's networks.
  ///
  /// True once it is out. False when it is in the chat as a message that
  /// waits or failed: the chat's own send queue has it from there. Throws
  /// when nothing of it was kept.
  Future<bool> sendOnce(String chatId, String body, {required String id});

  /// Marks [roomId] read up to [eventId], which this device may not have
  /// received yet, and nothing after it. Throws when the server was not
  /// reached.
  Future<void> markReadUpTo(String roomId, String eventId);
}
