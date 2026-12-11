import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

/// The matrix.to link to [message], or null when it has none worth copying.
///
/// Only a message in a plain Matrix room has one. On a bridged leg the link
/// would point at the bridge's copy of a WhatsApp or Signal message, which
/// nobody on that network can open; and a message still being sent, or one
/// that failed, has only a local id that no other client knows.
///
/// The link asks the reader's own server and the sender's for the room —
/// both are in it — because a room id alone says nothing about where the
/// room lives.
String? messageLinkFor(WeftMessage message, {String? ownUserId}) {
  if (message.network != ChatNetwork.matrix) return null;
  if (message.redacted) return null;
  if (message.eventId.length < 2 || !message.eventId.startsWith(r'$')) {
    return null;
  }
  if (message.deliveryState == DeliveryState.sending ||
      message.deliveryState == DeliveryState.failed) {
    return null;
  }
  return messagePermalink(
    message.roomId,
    message.eventId,
    via: [
      if (ownUserId != null) _serverOf(ownUserId),
      _serverOf(message.senderId),
    ],
  );
}

/// The server half of a Matrix user id, or '' when there is none.
String _serverOf(String userId) {
  final colon = userId.indexOf(':');
  return colon < 0 ? '' : userId.substring(colon + 1);
}
