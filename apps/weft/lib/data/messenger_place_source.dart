import '../services/messenger_link/messenger_link.dart';

/// A repository that knows where a message is in its own messenger.
///
/// An interface of its own because only bridged rooms have such a place.
abstract interface class MessengerPlaceSource {
  /// Where the message is, or null when that is not known.
  ///
  /// Read from what the bridge wrote into the room and, for a number, into
  /// the person's profile on the server. The bridge itself is not asked.
  Future<MessengerPlace?> messengerPlaceOf(String roomId, String eventId);
}
