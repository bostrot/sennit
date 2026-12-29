import 'dart:convert';

import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart'
    show kAutoReplyKey, stripNetworkTag;

/// Under what name the user took up a chat.
///
/// [name] is what the other side was called when the user first wrote to them
/// or accepted their request; null when they had none, or when the history
/// does not say. [answered] is false as long as the user has done neither:
/// having read a message is no answer, and nor is an automatic reply. It is
/// null when there is a message that could be either, because this device
/// cannot read it.
///
/// [empty] says that neither has written anything. Then the user has not
/// answered either, but not because they did not want to: a bridge may have
/// brought no history.
typedef AcceptedName = ({bool? answered, String? name, bool empty});

/// Whether [event] is an answer the user gave: a message of theirs that Sennit
/// did not write for them. Null when it cannot be read.
bool? isOwnAnswer(sdk.StrippedStateEvent event, String? ownId) =>
    event.senderId != ownId || !_messages.contains(event.type)
    ? false
    : event.type == sdk.EventTypes.Encrypted
    ? null
    : event.content[kAutoReplyKey] != true;

const Set<String> _messages = {
  sdk.EventTypes.Message,
  sdk.EventTypes.Encrypted,
  sdk.EventTypes.Sticker,
};

/// Reads out of [room]'s history under what name the user took up the chat
/// with [peerId].
///
/// Asked of the homeserver and not of this device, which may be a new one: it
/// knows what somebody is called now, not what they were called then.
/// [ownId] is the account the user writes with. With [accepted] the user
/// has said yes, at a time nobody noted down; then the first name counts.
/// [isBot] tells the bridge's own notices apart. Somebody else in the chat may
/// be the user, writing with the messenger's own app where the bridge does not
/// know them; so nothing is said for certain then.
///
/// Throws when the server cannot be asked.
Future<AcceptedName> readAcceptedName(
  sdk.Room room,
  String peerId, {
  required String ownId,
  required bool accepted,
  required bool Function(String userId) isBot,
}) async {
  DateTime? answer;
  // Something before it could have been the first answer.
  var unsure = false;
  var seen = 0;
  final own = await _read(
    room,
    sdk.Direction.f,
    {
      'types': [..._messages],
      'senders': [ownId],
    },
    limit: 10,
    enough: (events) async {
      for (; seen < events.length && answer == null; seen++) {
        final event = await _decrypted(events[seen], room);
        switch (isOwnAnswer(event, ownId)) {
          case true:
            answer = event.originServerTs;
          case null:
            unsure = true;
          case false:
            break;
        }
      }
      return answer != null;
    },
  );
  if (!own.complete) unsure = true;
  if (answer == null && !accepted) {
    if (!unsure) {
      bool somebodyElse(List<sdk.MatrixEvent> events) =>
          events.any((event) => !isBot(event.senderId));
      final others = await _read(
        room,
        sdk.Direction.f,
        {
          'types': [..._messages],
          'not_senders': [ownId, peerId],
        },
        limit: 10,
        enough: (events) async => somebodyElse(events),
      );
      unsure = !others.complete || somebodyElse(others.events);
    }
    final empty = !unsure && !await _hasWritten(room, peerId);
    return (answered: unsure || empty ? null : false, name: null, empty: empty);
  }
  if (unsure) return (answered: true, name: null, empty: false);

  final members = await _read(
    room,
    sdk.Direction.b,
    {
      'types': [sdk.EventTypes.RoomMember],
    },
    limit: 100,
    enough: (_) async => false,
  );
  // What came before the part that was read could be another name.
  if (!members.complete) return (answered: true, name: null, empty: false);
  final names = [
    for (final event in members.events)
      if (event.stateKey == peerId && event.content['membership'] == 'join')
        event,
  ].reversed;
  String? name;
  for (final (index, event) in names.indexed) {
    // A bridge fills a new chat with messages from before it was made.
    if (index > 0 &&
        (answer == null || event.originServerTs.isAfter(answer!))) {
      break;
    }
    final said = event.content['displayname'];
    name = said is String ? said : null;
  }
  return (
    answered: true,
    name: name == null ? null : stripNetworkTag(name),
    empty: false,
  );
}

/// Whether there is a message of [peerId] in [room].
Future<bool> _hasWritten(sdk.Room room, String peerId) async {
  final last = room.lastEvent;
  if (last?.senderId == peerId && _messages.contains(last?.type)) return true;
  final theirs = await _read(
    room,
    sdk.Direction.f,
    {
      'types': [..._messages],
      'senders': [peerId],
    },
    limit: 1,
    enough: (events) async => events.isNotEmpty,
  );
  return theirs.events.isNotEmpty;
}

/// [event] as this device can read it.
Future<sdk.Event> _decrypted(sdk.MatrixEvent event, sdk.Room room) async {
  final read = sdk.Event.fromMatrixEvent(event, room);
  if (read.type != sdk.EventTypes.Encrypted) return read;
  return await room.client.encryption?.decryptRoomEvent(read) ?? read;
}

/// Whether [accepted] is what they are still called.
bool isStillCalled(AcceptedName accepted, String? now) {
  String plain(String? name) =>
      (name ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final then = plain(accepted.name);
  return accepted.answered == true && then.isNotEmpty && then == plain(now);
}

Future<({List<sdk.MatrixEvent> events, bool complete})> _read(
  sdk.Room room,
  sdk.Direction direction,
  Map<String, Object?> filter, {
  required int limit,
  required Future<bool> Function(List<sdk.MatrixEvent> events) enough,
}) async {
  // A server may answer with an empty page while it is still looking.
  const pages = 10;
  final events = <sdk.MatrixEvent>[];
  String? from;
  for (var page = 0; page < pages; page++) {
    final answer = await room.client.getRoomEvents(
      room.id,
      direction,
      from: from,
      limit: limit,
      filter: jsonEncode(filter),
    );
    events.addAll(answer.chunk);
    if (await enough(events)) return (events: events, complete: true);
    if (answer.end == null || answer.end == from) {
      return (events: events, complete: true);
    }
    from = answer.end;
  }
  return (events: events, complete: false);
}
