import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart'
    show bridgeStateEventTypes, ghostRemoteId, networkFromBridgeStateContent;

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
  if (_portalIds(room).contains('status@broadcast')) return true;
  // The name, as `isStatusBroadcastChat` matches it, for a bridge that writes
  // no `m.bridge` state.
  final name = room.getState(sdk.EventTypes.RoomName)?.content['name'];
  return name is String && name.toLowerCase().contains('status broadcast');
}

/// What bridges to [network] call their accounts, where that is not only its
/// id: `whatsapp` for `@whatsappbot` and `@whatsapp_4915112345678`.
const _bridgeNames = {
  ChatNetwork.messenger: ['messenger', 'facebook', 'meta'],
  ChatNetwork.instagram: ['instagram', 'meta'],
  ChatNetwork.sms: ['sms', 'gvoice'],
};

/// Whether [userId] is an account of the bridge to [network] on the user's own
/// server: its bot, or with [bot] false only somebody's stand-in.
///
/// Anybody may write bridge state into a room of their own, with any bot named
/// in it, and call an account on their own server what they like. On the
/// user's server the bridge has these names to itself. So only the usual names
/// count, not every spelling [ChatNetwork.fromBridgeProtocol] understands.
bool isBridgeAccount(
  String userId,
  ChatNetwork network, {
  required String? ownId,
  bool bot = true,
}) {
  final colon = userId.indexOf(':');
  final ownColon = ownId?.indexOf(':') ?? -1;
  if (!userId.startsWith('@') || colon < 0 || ownColon < 0) return false;
  if (userId.substring(colon) != ownId!.substring(ownColon)) return false;
  final name = userId.substring(userId.startsWith('@_') ? 2 : 1, colon);
  return (_bridgeNames[network] ?? [network.id]).any(
    (bridge) => name == '${bridge}bot' ? bot : name.startsWith('${bridge}_'),
  );
}

/// Whether [handle] is a thread of this phone's own SMS, rather than a room
/// that says it is one.
bool isPhoneSms(NetworkHandle handle) =>
    handle.network == ChatNetwork.sms &&
    !(handle.id.startsWith('@') && handle.id.contains(':'));

/// Whether the name of [handle]'s account says who it is on its network: only
/// this phone's SMS and the stand-ins of the user's own bridge, [ownId] being
/// the user. Everybody else chose that name for themselves.
bool isNamedByNetwork(NetworkHandle handle, {required String? ownId}) =>
    isPhoneSms(handle) ||
    isBridgeAccount(
      handle.matrixUserId,
      handle.network,
      ownId: ownId,
      bot: false,
    );

/// What the bridge calls [room] on its own network. With [trusted], only what
/// the bridge to that network wrote itself; see [isBridgeAccount].
Iterable<String> _portalIds(sdk.Room room, {ChatNetwork? trusted}) sync* {
  for (final type in bridgeStateEventTypes) {
    for (final event
        in room.states[type]?.values ?? const <sdk.StrippedStateEvent>[]) {
      if (trusted != null && !writtenByBridge(event, trusted, room)) continue;
      final channel = event.content['channel'];
      if (channel is Map) {
        if (channel['id'] case final String id) yield id;
      }
    }
  }
}

/// Whether the bridge to [network] wrote [event].
///
/// What comes along with an invitation is checked by no server and stays in
/// the room after joining, but has no event id.
bool writtenByBridge(
  sdk.StrippedStateEvent event,
  ChatNetwork network,
  sdk.Room room,
) =>
    event is sdk.Event &&
    event.eventId.startsWith(r'$') &&
    isBridgeAccount(event.senderId, network, ownId: room.client.userID);

/// What the bridge to [network] calls [room] and the server or workspace
/// around it, and whether it says that the room is not a chat with one person.
/// Null when the bridge itself says nothing; what others wrote does not count.
({String chatId, String? spaceId, bool group})? portalOf(
  sdk.Room room,
  ChatNetwork network,
) {
  for (final type in bridgeStateEventTypes) {
    for (final event
        in room.states[type]?.values ?? const <sdk.StrippedStateEvent>[]) {
      if (!writtenByBridge(event, network, room)) continue;
      final content = event.content;
      if (networkFromBridgeStateContent(content) != network) continue;
      final channel = content['channel'];
      final chatId = channel is Map ? channel['id'] : null;
      if (chatId is! String) continue;
      final space = content['network'];
      final spaceId = space is Map ? space['id'] : null;
      final kind = content[bridgeRoomTypeKey];
      return (
        chatId: chatId,
        spaceId: spaceId is String ? spaceId : null,
        group: kind is String && kind.isNotEmpty && kind != 'dm',
      );
    }
  }
  return null;
}

/// Whether [room] really is the bridge's chat with [peerId] on [network].
///
/// The name of the account alone does not say so: an invitation may claim to
/// come from anybody, and the room is then kept as a chat with them.
bool isBridgedChatWith(sdk.Room room, String peerId, ChatNetwork network) =>
    isBridgeAccount(peerId, network, ownId: room.client.userID, bot: false) &&
    portalOf(room, network) != null;

/// The phone number a WhatsApp chat with one person is filed under, or null:
/// `4915112345678@s.whatsapp.net`, but not a hidden id (`…@lid`) or a group,
/// and only if the bridge itself says so.
String? phoneOfPortal(sdk.Room room) {
  for (final id in _portalIds(room, trusted: ChatNetwork.whatsapp)) {
    final [user, ...server] = id.split('@');
    if (server.length == 1 && server.single == 's.whatsapp.net') {
      return phoneFromRemoteId(ChatNetwork.whatsapp, user);
    }
  }
  return null;
}

/// The phone number a Signal chat with one person has in its topic, or null.
///
/// Signal's accounts are uuids, and "Signal private chat with +4915112345678"
/// is where its bridge says whose number one is. Read only when the bridge
/// itself wrote it.
String? signalPhoneOf(sdk.Room room) {
  final topic = room.getState(sdk.EventTypes.RoomTopic);
  if (topic == null || !writtenByBridge(topic, ChatNetwork.signal, room)) {
    return null;
  }
  final text = topic.content['topic'];
  if (text is! String) return null;
  return phoneFromIdentifier('tel:${_signalTopic.firstMatch(text)?.group(1)}');
}

final RegExp _signalTopic = RegExp(r'^Signal private chat with (\+\d+)$');

/// The phone number the hidden id [peerId] had in [room] before the bridge
/// moved the chat over to it, read from those who [left].
///
/// The bridge then takes the account named after the number out itself and
/// says why. Only in a chat that is filed under this very id, so nobody who
/// left a group is taken for somebody else in it.
String? phoneBeforeHiding(
  sdk.Room room,
  String peerId,
  Iterable<sdk.MatrixEvent> left,
) {
  final hidden = ghostRemoteId(peerId, ChatNetwork.whatsapp);
  final portal = '${hidden.replaceFirst('lid-', '')}@lid';
  if (!_portalIds(room, trusted: ChatNetwork.whatsapp).contains(portal)) {
    return null;
  }
  final phones = {
    for (final event in left)
      if (event.content['membership'] == 'leave' &&
          event.content['reason'] == 'Migrating to LIDs' &&
          event.senderId == event.stateKey)
        ?phoneFromRemoteId(
          ChatNetwork.whatsapp,
          ghostRemoteId(event.stateKey!, ChatNetwork.whatsapp),
        ),
  };
  return phones.length == 1 ? phones.single : null;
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
