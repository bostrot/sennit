import 'dart:async';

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
  const ClientClosedException({this.unsent = '', this.after, this.id});

  /// What was not taken of the text.
  final String unsent;

  /// The id of the part before it, which the next client may have to send.
  final String? after;

  /// The id [unsent] was begun under. Sent on as that, it stays one message
  /// even if this client had written it down after all.
  final String? id;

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
  final _closings = StreamController<void>.broadcast();

  /// How long messages wait for a room to be joined and synced.
  @visibleForTesting
  Duration get roomSyncWait => const Duration(minutes: 5);

  /// How long the server's word that a room is not encrypted holds without a
  /// sync, which would say if that changed.
  @visibleForTesting
  Duration get plainFor => const Duration(minutes: 1);

  /// The messages the database has, so that the next client can send them.
  final _taken = <String>{};

  /// Each of [_taken] as it is written.
  final _takes = StreamController<String>.broadcast(sync: true);

  void _take(String txnId) {
    if (_taken.add(txnId)) _takes.add(txnId);
  }

  /// Messages that are only to be written down.
  final _heldBack = <String>{};

  /// When the server said that a room is not encrypted. By object: a room
  /// left and joined again is a new one.
  var _plain = Expando<DateTime>();
  DateTime? _lastSync;
  StreamSubscription<sdk.SyncStatusUpdate>? _syncs;

  /// Since when messages wait for a room to be synced, or [joined] first.
  final _unsynced = Expando<({DateTime since, bool joined})>();

  @override
  Future<void> dispose({bool closeDatabase = true}) {
    _closing = true;
    _closings.add(null);
    unawaited(_syncs?.cancel());
    return super.dispose(closeDatabase: closeDatabase);
  }

  /// The SDK writes a message down through here before it tries to send it.
  @override
  Future<void> handleSync(
    sdk.SyncUpdate sync, {
    sdk.Direction? direction,
  }) async {
    await super.handleSync(sync, direction: direction);
    // The database closes only after what was begun by now. Later than that
    // it may not have been written.
    if (_closing) return;
    for (final room in sync.rooms?.join?.values ?? <sdk.JoinedRoomUpdate>[]) {
      for (final event in room.timeline?.events ?? <sdk.MatrixEvent>[]) {
        final unsigned = event.unsigned;
        if (unsigned?[sdk.messageSendingStatusKey] ==
            sdk.EventStatus.sending.intValue) {
          _take(event.eventId);
        }
      }
    }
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
    _take(txnId);
    if (_closing) throw _refusal('The client is closed');
    if (_heldBack.contains(txnId)) throw _refusal('Not yet');
    if (eventType != sdk.EventTypes.Encrypted) {
      if (!_ready(roomId, body)) throw const EncryptionNotReadyException();
      if (getRoomById(roomId) case final room?) await _askServer(room);
      // Either may have changed meanwhile.
      if (_closing) throw _refusal('The client is closed');
      if (!_ready(roomId, body)) throw const EncryptionNotReadyException();
    }
    try {
      return await super.sendMessage(roomId, eventType, txnId, body);
    } on sdk.MatrixException {
      rethrow;
    } on Object {
      // No connection. The room may be another by the time it is back.
      if (getRoomById(roomId) case final room?) _plain[room] = null;
      rethrow;
    }
  }

  /// The kind the SDK does not try again.
  static sdk.MatrixException _refusal(String why) =>
      sdk.MatrixException.fromJson({'errcode': 'M_UNKNOWN', 'error': why});

  void _onSyncStatus(sdk.SyncStatusUpdate update) {
    switch (update.status) {
      case sdk.SyncStatus.finished:
        _lastSync = DateTime.now();
      case sdk.SyncStatus.error:
        _lastSync = null;
        _plain = Expando();
      default:
        break;
    }
  }

  bool _isPlain(sdk.Room room) {
    final said = _plain[room];
    if (said == null) return false;
    final synced = _lastSync;
    final known = synced != null && synced.isAfter(said) ? synced : said;
    return DateTime.now().difference(known) < plainFor;
  }

  /// Makes sure that [room] is not encrypted when nothing here says it is.
  ///
  /// An invitation need not mention it, and a room just joined is in the list
  /// before its state is. Membership does not tell either: the SDK marks a
  /// room as joined when a message is written in it. So the server is asked,
  /// once per room while the connection holds.
  Future<void> _askServer(sdk.Room room) async {
    if (room.encrypted || _isPlain(room)) return;
    _syncs ??= onSyncStatus.stream.listen(_onSyncStatus);
    var joined = true;
    try {
      // Whatever is in it: to the SDK a room with this state is encrypted,
      // without an algorithm too.
      await getRoomStateWithKey(room.id, sdk.EventTypes.Encryption, '');
    } on sdk.MatrixException catch (error) {
      switch (error.error) {
        case sdk.MatrixError.M_NOT_FOUND:
          _plain[room] = DateTime.now();
          _unsynced[room] = null;
          return;
        case sdk.MatrixError.M_FORBIDDEN:
          joined = false;
        default:
          rethrow;
      }
    }
    final waits = _unsynced[room];
    // Joined since: its first sync has the whole time again.
    if (waits == null || joined && !waits.joined) {
      _unsynced[room] = (since: DateTime.now(), joined: joined);
    }
    throw const EncryptionNotReadyException();
  }

  bool _waitsForSync(sdk.Room room) {
    final waits = _unsynced[room];
    return waits != null &&
        !room.encrypted &&
        DateTime.now().difference(waits.since) < roomSyncWait;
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

/// When [client] begins to close.
Stream<void> closingOf(sdk.Client client) =>
    client is HeldSends ? client._closings.stream : const Stream.empty();

/// How long a file waits for its room to be joined and synced, or for the
/// server to say what the room is.
Duration roomSyncWaitOf(sdk.Client client) =>
    client is HeldSends ? client.roomSyncWait : const Duration(minutes: 5);

/// Has [client] only write the message [txnId] down when it is sent, because
/// one before it still waits. Until [release].
void holdBack(sdk.Client client, String txnId) {
  if (client is HeldSends) client._heldBack.add(txnId);
}

/// Ends [holdBack].
void release(sdk.Client client, String txnId) {
  if (client is HeldSends) client._heldBack.remove(txnId);
}

/// Whether [client] wrote the message [txnId] down. The next client sends it
/// then if this one could not.
bool hasTaken(sdk.Client client, String txnId) =>
    client is HeldSends && client._taken.contains(txnId);

/// The ids of the messages [client] writes down, each as soon as it is.
Stream<String> takenBy(sdk.Client client) =>
    client is HeldSends ? client._takes.stream : const Stream.empty();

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
