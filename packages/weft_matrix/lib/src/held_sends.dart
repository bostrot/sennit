import 'package:matrix/matrix.dart' as sdk;
import 'package:meta/meta.dart';

/// A message waits: its room is encrypted and the client cannot encrypt yet,
/// or what the room is has not been synced.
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
  const ClientClosedException({this.unsent = '', this.after});

  /// What was not taken of the text.
  final String unsent;

  /// The id of the part before it, which the next client may have to send.
  final String? after;

  @override
  String toString() => 'ClientClosedException';
}

/// Holds messages until they can go out as their room wants them.
///
/// Everything that puts an event into a room, calls and [sdk.Room.sendEvent]
/// included, goes through [sendMessage], so this is the one place to hold it.
/// State events and redactions have calls of their own and are never
/// encrypted.
mixin HeldSends on sdk.Client {
  bool _closing = false;

  /// How long messages wait for a room to be joined and synced.
  @visibleForTesting
  Duration get roomSyncWait => const Duration(minutes: 5);

  /// The messages that came this far. The database has each of them.
  final _taken = <String>{};

  /// Rooms the server has said are not encrypted. By object: a room left and
  /// joined again is a new one.
  final _plain = Expando<bool>();

  /// Since when messages wait for a room to be joined and synced.
  final _unsynced = Expando<DateTime>();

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
    _taken.add(txnId);
    _refuseWhenClosing();
    if (eventType != sdk.EventTypes.Encrypted) {
      if (!_ready(roomId, body)) throw const EncryptionNotReadyException();
      if (getRoomById(roomId) case final room?) await _askServer(room);
      // Either may have changed meanwhile.
      _refuseWhenClosing();
      if (!_ready(roomId, body)) throw const EncryptionNotReadyException();
    }
    return super.sendMessage(roomId, eventType, txnId, body);
  }

  void _refuseWhenClosing() {
    if (!_closing) return;
    // The kind the SDK does not try again.
    throw sdk.MatrixException.fromJson({
      'errcode': 'M_UNKNOWN',
      'error': 'The client is closed',
    });
  }

  /// Makes sure that [room] is not encrypted when nothing here says it is.
  ///
  /// An invitation need not mention it, and a room just joined is in the list
  /// before its state is. Membership does not tell either: the SDK marks a
  /// room as joined when a message is written in it. So the server is asked,
  /// once per room.
  Future<void> _askServer(sdk.Room room) async {
    if (room.encrypted || _plain[room] == true) return;
    try {
      final state = await getRoomStateWithKey(
        room.id,
        sdk.EventTypes.Encryption,
        '',
      );
      _plain[room] = state['algorithm'] is! String;
    } on sdk.MatrixException catch (error) {
      switch (error.error) {
        case sdk.MatrixError.M_NOT_FOUND:
          _plain[room] = true;
        case sdk.MatrixError.M_FORBIDDEN:
          // Not joined yet.
          _plain[room] = false;
        default:
          rethrow;
      }
    }
    if (_plain[room] == true) {
      _unsynced[room] = null;
      return;
    }
    _unsynced[room] ??= DateTime.now();
    throw const EncryptionNotReadyException();
  }

  bool _waitsForSync(sdk.Room room) {
    final since = _unsynced[room];
    return since != null &&
        !room.encrypted &&
        DateTime.now().difference(since) < roomSyncWait;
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

/// Whether [client] was given the message [txnId]. It is in the database then,
/// and the next client sends it if this one could not.
bool hasTaken(sdk.Client client, String txnId) =>
    client is HeldSends && client._taken.contains(txnId);

/// Whether a message for [room] waits, because its client is closing or
/// cannot encrypt it yet, or because the room is not synced. The last ends
/// after [HeldSends.roomSyncWait].
bool holdsSends(sdk.Room room) {
  final client = room.client;
  return client is HeldSends &&
      (client._closing ||
          (room.encrypted && !client.encryptionEnabled) ||
          client._waitsForSync(room));
}

/// Whether a file for [room] has to be encrypted, once that is certain.
///
/// Throws [EncryptionNotReadyException] while the room is not joined or not
/// synced, and what the request threw when the server gave no answer.
Future<bool> encryptsFiles(sdk.Room room) async {
  final client = room.client;
  if (client is HeldSends) {
    if (client._closing) throw const ClientClosedException();
    try {
      await client._askServer(room);
    } on EncryptionNotReadyException {
      // The state may have come before the answer.
      if (!room.encrypted) rethrow;
    }
  }
  return room.encrypted;
}

/// [holdsSends], asking the server again about a room that was not joined.
Future<bool> stillHoldsSends(sdk.Room room) async {
  final client = room.client;
  if (client is HeldSends && !client._closing && client._waitsForSync(room)) {
    try {
      await client._askServer(room);
    } on Object {
      // Not yet, or no answer.
    }
  }
  return holdsSends(room);
}
