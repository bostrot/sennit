import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart' show bridgeStateEventTypes;

/// The other person in a room, read from its member events: the one member
/// besides the user (and the bridge bot) who has joined or been invited.
///
/// Null when there is nobody else, or more than one — that is a group. An
/// invited member counts because a chat the user has just started is a
/// conversation with that person before they ever accept.
String? peerFromMembers(
  Iterable<({String userId, Object? membership})>? members, {
  required String? ownId,
  String? bot,
}) {
  String? peer;
  for (final member
      in members ?? const <({String userId, Object? membership})>[]) {
    if (member.userId.isEmpty || member.userId == ownId) continue;
    if (member.userId == bot) continue;
    if (member.membership != 'join' && member.membership != 'invite') continue;
    if (peer != null) return null;
    peer = member.userId;
  }
  return peer;
}

/// Whether [room] is a bridge's status broadcast: mautrix-whatsapp's
/// `status@broadcast` portal, where every contact's status posts land.
///
/// It is never a conversation with anyone, however few people are in it. The
/// bridge creates it with its bot, the user and the first contact who posts,
/// and a room of exactly those three is what a bridged DM looks like — so for
/// as long as only one contact had posted, it passed for a chat with them,
/// was titled and merged as them, and a reply sent there was refused by the
/// bridge.
bool isStatusBroadcastRoom(sdk.Room room) {
  for (final type in bridgeStateEventTypes) {
    for (final event
        in room.states[type]?.values ?? const <sdk.StrippedStateEvent>[]) {
      final channel = event.content['channel'];
      if (channel is Map && channel['id'] == 'status@broadcast') return true;
    }
  }
  // The name, as `isStatusBroadcastChat` matches it, for a bridge that writes
  // no `m.bridge` state.
  final name = room.getState(sdk.EventTypes.RoomName)?.content['name'];
  return name is String && name.toLowerCase().contains('status broadcast');
}

/// The rooms whose peer [update] may have changed, or null for all of them.
///
/// `m.direct` changing can make any room a DM; otherwise only rooms whose
/// member summary or member events arrived in this sync.
Set<String>? roomsWithStalePeers(sdk.SyncUpdate update) {
  if (update.accountData?.any((e) => e.type == 'm.direct') ?? false) {
    return null;
  }
  bool hasMembers(Iterable<sdk.BasicEvent>? events) =>
      events?.any((e) => e.type == sdk.EventTypes.RoomMember) ?? false;
  final rooms = update.rooms;
  return {
    for (final MapEntry(:key, :value)
        in rooms?.join?.entries ??
            const <MapEntry<String, sdk.JoinedRoomUpdate>>[])
      if (value.summary != null ||
          hasMembers(value.state) ||
          hasMembers(value.timeline?.events))
        key,
    ...?rooms?.invite?.keys,
    ...?rooms?.leave?.keys,
  };
}
