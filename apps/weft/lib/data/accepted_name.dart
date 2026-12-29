import 'dart:convert';

import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart' show stripNetworkTag;

/// Under what name the user took up a chat.
///
/// [name] is what the other side was called when the user first wrote to them
/// or accepted their request; null when they had none, or when the history
/// does not say. [answered] is false as long as the user has done neither:
/// having read a message is no answer.
typedef AcceptedName = ({bool answered, String? name});

/// Reads out of [room]'s history under what name the user took up the chat
/// with [peerId].
///
/// Asked of the homeserver and not of this device, which may be a new one: it
/// knows what somebody is called now, not what they were called then.
/// [ownId] is the account the user writes with. With [accepted] the user
/// has said yes, at a time nobody noted down; then the first name counts.
///
/// Throws when the server cannot be asked.
Future<AcceptedName> readAcceptedName(
  sdk.Room room,
  String peerId, {
  required String ownId,
  required bool accepted,
}) async {
  final answers = await _read(
    room,
    sdk.Direction.f,
    {
      'types': [
        sdk.EventTypes.Message,
        sdk.EventTypes.Encrypted,
        sdk.EventTypes.Sticker,
      ],
      'senders': [ownId],
    },
    limit: 1,
    enough: (events) => events.isNotEmpty,
  );
  final answer = answers.events.firstOrNull?.originServerTs;
  if (answer == null && !accepted) return (answered: false, name: null);

  final members = await _read(
    room,
    sdk.Direction.b,
    {
      'types': [sdk.EventTypes.RoomMember],
    },
    limit: 100,
    enough: (_) => false,
  );
  // What came before the part that was read could be another name.
  if (!members.complete) return (answered: true, name: null);
  final names = [
    for (final event in members.events)
      if (event.stateKey == peerId && event.content['membership'] == 'join')
        event,
  ].reversed;
  String? name;
  for (final (index, event) in names.indexed) {
    // A bridge fills a new chat with messages from before it was made.
    if (index > 0 && (answer == null || event.originServerTs.isAfter(answer))) {
      break;
    }
    final said = event.content['displayname'];
    name = said is String ? said : null;
  }
  return (answered: true, name: name == null ? null : stripNetworkTag(name));
}

/// Whether [accepted] is what they are still called.
bool isStillCalled(AcceptedName accepted, String? now) {
  String plain(String? name) =>
      (name ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final then = plain(accepted.name);
  return accepted.answered && then.isNotEmpty && then == plain(now);
}

Future<({List<sdk.MatrixEvent> events, bool complete})> _read(
  sdk.Room room,
  sdk.Direction direction,
  Map<String, Object?> filter, {
  required int limit,
  required bool Function(List<sdk.MatrixEvent> events) enough,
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
    if (enough(events)) return (events: events, complete: true);
    if (answer.end == null || answer.end == from) {
      return (events: events, complete: true);
    }
    from = answer.end;
  }
  return (events: events, complete: false);
}
