import 'package:matrix/matrix.dart' as sdk;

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
