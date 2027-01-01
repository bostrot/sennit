/// Whether the server still has an attachment.
enum MediaAvailability {
  available,

  /// The server answered that there is no such file.
  missing,

  /// The server could not be asked, or did not say.
  unknown,
}

/// A repository that can tell a missing attachment from a failed download,
/// and load it from another address.
///
/// An interface of its own because only the live Matrix repository has a
/// server to ask.
abstract interface class MissingMediaSource {
  /// Asks the server for the attachment without downloading it.
  Future<MediaAvailability> probeMedia(String roomId, String eventId);

  /// Loads the event's attachment from [mxc] from now on, if there is a file.
  ///
  /// The file at [mxc] is never encrypted, also when the event's own is.
  Future<MediaAvailability> useRecoveredMedia(
    String roomId,
    String eventId,
    String mxc,
  );
}
