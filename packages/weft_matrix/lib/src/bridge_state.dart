import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';

import 'mapping.dart';
import 'push_delivery.dart';

/// Where a bridge puts the state it writes about in its own chat.
const String bridgeStateKey = 'fi.mau.bridge_state';

/// The error WhatsApp's bridge reports while the account's phone has not been
/// online for more than 12 days. The connection still works; WhatsApp ends it
/// soon if the app stays closed.
const String bridgePhoneAwayError = 'wa-phone-offline';

/// What a bridge says about one account's sign-in.
enum BridgeSignIn {
  /// The network ended it: signed out on the phone, or run out. Only signing
  /// in again helps.
  lost,

  connected,

  /// Still signed in, but the network ends that soon unless its app on the
  /// phone is opened; see [bridgePhoneAwayError].
  phoneAway,

  /// The user signed the account out of the bridge.
  signedOut,

  /// Anything else — a short outage, a restart, an error it retries.
  other,
}

/// One report of a bridge about one account, from the bridge bot's chat.
@immutable
class BridgeStateReport {
  const BridgeStateReport({
    required this.network,
    required this.loginId,
    required this.signIn,
    required this.at,
    this.accountName,
    this.botUserId,
    this.eventId,
  });

  final ChatNetwork network;

  /// The account on the bridge, as its API names it too.
  final String loginId;

  /// The account as its owner knows it: a phone number or a handle.
  final String? accountName;

  final BridgeSignIn signIn;

  /// When the message arrived at the homeserver.
  final DateTime at;

  final String? botUserId;
  final String? eventId;

  /// Reads the report out of a bridge bot's message, or null when [content],
  /// sent by [senderId], is none.
  static BridgeStateReport? of(
    Map<String, Object?> content, {
    required String senderId,
    required DateTime at,
    String? eventId,
  }) {
    final network = bridgeBotNetworkOf(senderId);
    final state = content[bridgeStateKey];
    if (network == null || state is! Map) return null;
    final loginId = state['remote_id'];
    if (loginId is! String || loginId.isEmpty) return null;
    final name = state['remote_name'];
    return BridgeStateReport(
      network: network,
      loginId: loginId,
      accountName: name is String && name.trim().isNotEmpty
          ? name.trim()
          : null,
      signIn: switch (state['state_event']) {
        'BAD_CREDENTIALS' => BridgeSignIn.lost,
        'LOGGED_OUT' => BridgeSignIn.signedOut,
        // Said as an outage, which it is not.
        _ when state['error'] == bridgePhoneAwayError => BridgeSignIn.phoneAway,
        'CONNECTED' || 'BACKFILLING' => BridgeSignIn.connected,
        _ => BridgeSignIn.other,
      },
      at: at,
      botUserId: senderId,
      eventId: eventId,
    );
  }
}

/// Whether [content] is a bridge bot reporting a state, which the app says in
/// its own words or not at all.
///
/// Not when the bridge asks for something else only the phone can do — Google
/// Messages not answering — while the sign-in still holds: nothing else in the
/// app says that.
bool isBridgeStateReport(
  Map<String, Object?> content, {
  required String senderId,
}) {
  final state = content[bridgeStateKey];
  if (state is! Map || bridgeBotNetworkOf(senderId) == null) return false;
  return state['state_event'] == 'BAD_CREDENTIALS' ||
      state['error'] == bridgePhoneAwayError ||
      state['user_action'] != 'OPEN_NATIVE';
}

/// The reports as they arrive on sync, once the sync that brought them is
/// applied, so a loss and the reconnect after it come together.
///
/// Not those of a first sync: it brings old messages, and whether they still
/// hold is for the bridge itself to say.
Stream<BridgeStateReport> matrixBridgeStates(sdk.Client client) =>
    releaseWhenSettled(
      client.onTimelineEvent.stream
          .where((_) => client.prevBatch != null)
          .map(_reportIn)
          .where((report) => report != null)
          .cast<BridgeStateReport>(),
      client.onSync.stream,
    );

/// The bridge bots of [client]'s account by user id, and the rooms the user
/// has with one: where [BridgeStateReport]s are written.
({Map<String, ChatNetwork> bots, Set<String> rooms}) bridgeBotsOf(
  sdk.Client client,
) {
  final bots = <String, ChatNetwork>{};
  final rooms = <String>{};
  for (final room in client.rooms) {
    final partner = room.directChatMatrixID;
    if (partner != null) {
      if (bridgeBotNetworkOf(partner) case final network?) {
        bots[partner] = network;
        rooms.add(room.id);
      }
    }
    for (final type in bridgeStateEventTypes) {
      for (final event
          in room.states[type]?.values ?? const <sdk.StrippedStateEvent>[]) {
        final bot = event.content['bridgebot'];
        if (bot is! String || bots.containsKey(bot)) continue;
        if (bridgeBotNetworkOf(bot) case final network?) bots[bot] = network;
      }
    }
  }
  return (bots: bots, rooms: rooms);
}

/// Whether [roomId] is the user's own chat with a bridge's bot, where passwords
/// and sign-in codes are written.
///
/// Known by the bot's name or by a bridge naming it in one of its chats, so a
/// server's bot may be called anything. Only a room with nobody else in it and
/// without a bridge's stamp: a contact's chat has the bot in it too.
bool isBridgeBotChat(sdk.Client client, String roomId) {
  final room = client.getRoomById(roomId);
  if (room == null || room.isSpace) return false;
  for (final type in bridgeStateEventTypes) {
    if (room.states[type]?.isNotEmpty ?? false) return false;
  }
  final others = <String>{
    for (final MapEntry(key: id, value: member)
        in (room.states[sdk.EventTypes.RoomMember] ??
                const <String, sdk.StrippedStateEvent>{})
            .entries)
      if (id != client.userID &&
          const {'join', 'invite'}.contains(member.content['membership']))
        id,
  };
  final people =
      (room.summary.mJoinedMemberCount ?? 0) +
      (room.summary.mInvitedMemberCount ?? 0);
  if (others.length > 1 || people > 2) return false;
  // The members may not have loaded; the list of direct chats has the name.
  final other = others.firstOrNull ?? room.directChatMatrixID;
  if (other == null) return false;
  return bridgeBotNetworkOf(other) != null || _isNamedAsBot(client, other);
}

bool _isNamedAsBot(sdk.Client client, String userId) => client.rooms.any(
  (room) => bridgeStateEventTypes.any(
    (type) =>
        room.states[type]?.values.any(
          (event) => event.content['bridgebot'] == userId,
        ) ??
        false,
  ),
);

/// The report a push names, or null when it names anything else.
Future<BridgeStateReport?> pushedBridgeState(
  sdk.Client client,
  Map<Object?, Object?> data,
) async {
  final payload = MatrixPushPayload.fromJson(data);
  final roomId = payload?.roomId;
  final eventId = payload?.eventId;
  if (roomId == null || eventId == null) return null;
  final room = client.getRoomById(roomId);
  // Every push comes through here: only a room with a bridge bot is worth
  // reading.
  if (room == null ||
      (bridgeBotIn(room) == null &&
          bridgeBotNetworkOf(room.directChatMatrixID ?? '') == null)) {
    return null;
  }
  try {
    final event = await room.getEventById(eventId);
    return event == null ? null : _reportIn(event);
  } on Object {
    return null;
  }
}

BridgeStateReport? _reportIn(sdk.Event event) =>
    event.type != sdk.EventTypes.Message
    ? null
    : BridgeStateReport.of(
        event.content,
        senderId: event.senderId,
        at: event.originServerTs,
        eventId: event.eventId,
      );
