import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show IdentityGraph;

import '../data/room_history.dart';
import 'person_memory_providers.dart';

/// The direct chats in [chats] whose person was never anything but that one
/// chat, going by what this device keeps: one account, one room, and no
/// verdict about merging it, not even one that was taken back. [userId] is
/// null for a person the identity graph has not met, who cannot have been
/// merged, and whose memory no group writes to.
List<({List<String> keys, String room, String? userId})> chatsAlwaysAlone(
  IdentityGraph graph,
  Iterable<Chat> chats,
) {
  final judged = {
    for (final decision in graph.decisions) ...decision.pair.split('|'),
  };
  final perPerson = <String, int>{};
  final found = <({List<String> keys, String room, String? userId})>[];
  for (final chat in chats) {
    if (chat.isGroup) continue;
    final keys = personMemoryKeysFor(graph, chat);
    for (final key in keys) {
      perPerson[key] = (perPerson[key] ?? 0) + 1;
    }
    if (keys.length != 1 || chat.roomIds.length != 1) continue;
    final handles = chat.contactId == null
        ? const <NetworkHandle>[]
        : graph.handlesInContact(chat.contactId!);
    if (handles.any((h) => judged.contains(h.id))) continue;
    found.add((
      keys: keys,
      room: chat.roomIds.single,
      userId: handles.firstOrNull?.matrixUserId,
    ));
  }
  return [
    for (final one in found)
      if (perPerson[one.keys.single] == 1) one,
  ];
}

/// Gives the facts from before rooms were kept with them the room they must
/// have come from, where this device can prove it: the person's chat was
/// always one single room ([chatsAlwaysAlone]), and they are and were in no
/// group, since what was learned there is filed under them too. Asks the
/// homeserver who is in the groups, and no model.
///
/// [readRooms] are the rooms that were learned from, as far as that is
/// logged: one that is neither a chat any more nor a known person's may have
/// been a group with anybody in it, and then nothing is proven. [since] is
/// when this device's records begin.
///
/// Returns whether every question was answered, so it need not be asked again.
Future<bool> placeOldFacts({
  required PersonMemoryNotifier Function() memory,
  required IdentityGraph Function() graph,
  required Iterable<Chat> Function() chats,
  required RoomHistory rooms,
  required Iterable<String> readRooms,
  required DateTime since,
}) async {
  bool waiting(({List<String> keys, String room, String? userId}) one) =>
      memory().book.learned[one.keys.single]?.any(
        (f) => f.unplaced && !f.style && !f.at.isBefore(since),
      ) ??
      false;
  final candidates = chatsAlwaysAlone(graph(), chats()).where(waiting).toList();
  if (candidates.isEmpty) return true;

  final known = {
    for (final chat in chats()) ...[chat.id, ...chat.roomIds],
    for (final handle in graph().handles) ?handle.roomId,
    ...rooms.replacedRooms.keys,
  };
  const chatKey = 'room:';
  final gone = {
    for (final id in readRooms)
      if (id.startsWith('!')) id,
    for (final key in memory().book.learned.keys)
      if (key.startsWith('$chatKey!')) key.substring(chatKey.length),
  }.difference(known);
  if (gone.isNotEmpty) {
    debugPrint('weft: memory: ${gone.length} rooms read are gone, none placed');
    return true;
  }

  final asked = {for (final one in candidates) ?one.userId};
  final (:never, :complete) = asked.isEmpty
      ? (never: const <String>{}, complete: true)
      : await rooms.neverInGroup(asked);
  // As things are now: two people may have been merged while the server was
  // asked.
  final proven = [
    for (final one in chatsAlwaysAlone(graph(), chats()).where(waiting))
      if (one.userId == null || never.contains(one.userId))
        (keys: one.keys, room: one.room),
  ];
  memory().place(proven, since: since);
  debugPrint(
    'weft: memory: old facts of ${proven.length} of ${candidates.length} '
    'people with one chat placed',
  );
  return complete;
}
