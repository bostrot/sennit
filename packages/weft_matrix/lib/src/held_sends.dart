import 'package:matrix/matrix.dart' as sdk;

/// A message waits: its room is encrypted and the client cannot encrypt yet.
///
/// The SDK tries again for a while on an error it does not know, so a client
/// that is only starting sends the message as soon as it can.
class EncryptionNotReadyException implements Exception {
  const EncryptionNotReadyException();

  @override
  String toString() => 'EncryptionNotReadyException';
}

/// The client was closed before a message was handed to it.
class ClientClosedException implements Exception {
  const ClientClosedException({this.unsent = ''});

  /// What was not taken of the text.
  final String unsent;

  @override
  String toString() => 'ClientClosedException';
}

/// Holds messages until they can go out encrypted.
///
/// Everything that puts an event into a room, calls and [sdk.Room.sendEvent]
/// included, goes through [sendMessage], so this is the one place to hold it.
/// State events and redactions have calls of their own and are never
/// encrypted.
mixin HeldSends on sdk.Client {
  bool _closing = false;

  @override
  Future<void> dispose({bool closeDatabase = true}) {
    _closing = true;
    return super.dispose(closeDatabase: closeDatabase);
  }

  /// Files for encrypted rooms are always encrypted.
  @override
  bool get fileEncryptionEnabled => true;

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    if (_closing) {
      // The kind the SDK does not try again.
      throw sdk.MatrixException.fromJson({
        'errcode': 'M_UNKNOWN',
        'error': 'The client is closed',
      });
    }
    if (eventType != sdk.EventTypes.Encrypted && !_ready(roomId, body)) {
      throw const EncryptionNotReadyException();
    }
    return super.sendMessage(roomId, eventType, txnId, body);
  }

  bool _ready(String roomId, Map<String, Object?> body) {
    final room = getRoomById(roomId);
    // Not known yet whether it is encrypted.
    if (room == null) return false;
    if (!room.encrypted) return true;
    // The SDK encrypts everything but a relation on its own, which is what a
    // reaction is.
    return encryptionEnabled &&
        body.isNotEmpty &&
        body.keys.every((key) => key == 'm.relates_to');
  }
}

/// Whether [client] is closed, or closing, and takes no more messages.
bool isClosing(sdk.Client client) => client is HeldSends && client._closing;

/// Whether a message for [room] waits, because its client is closing or
/// cannot encrypt it yet.
bool holdsSends(sdk.Room room) {
  final client = room.client;
  return client is HeldSends &&
      (client._closing || (room.encrypted && !client.encryptionEnabled));
}
