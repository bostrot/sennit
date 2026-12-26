import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';

import 'mapping.dart';

/// The bridge's stand-in for somebody in a group, as the group last had them.
typedef StandIn = ({String userId, String? name, String? avatarUrl});

/// What the bridge writes when its own member list no longer has somebody,
/// rather than when they left: a person who leaves is taken out without it.
const String _notInRemoteChat = 'User is not in remote chat';

/// How far apart the steps of one exchange can be. The bridge makes them one
/// after the other, each a request to the homeserver.
const Duration standInExchange = Duration(minutes: 2);

/// Whose stand-in each Matrix account in a bridged group replaced, by account,
/// read from the group's membership [events] in any order.
///
/// Once somebody connects [network] on the user's own server, their bridge
/// login represents them: the bridge [bot] invites their Matrix account with a
/// note that it will accept by itself, the account joins, and the bot removes
/// the stand-in, which its member list has no use for any more. Nothing in the
/// room names the two together, but that exchange is only ever one person.
///
/// Left out unless it can be nobody else: a second account or a second
/// stand-in within the same exchange, or a stand-in that came back.
Map<String, StandIn> standInSwaps(
  Iterable<sdk.MatrixEvent> events, {
  required String bot,
  required ChatNetwork network,
}) {
  final ordered = [
    for (final event in events)
      if (event.type == sdk.EventTypes.RoomMember && event.stateKey != null)
        event,
  ]..sort((a, b) => a.originServerTs.compareTo(b.originServerTs));

  bool isStandIn(String userId) => networkFromUserId(userId) == network;
  bool near(sdk.MatrixEvent a, sdk.MatrixEvent b) =>
      a.originServerTs.difference(b.originServerTs).abs() <= standInExchange;

  final invites = [
    for (final event in ordered)
      if (event.senderId == bot &&
          event.content['membership'] == 'invite' &&
          event.content['fi.mau.will_auto_accept'] == true &&
          !isStandIn(event.stateKey!))
        event,
  ];
  final removals = [
    for (final event in ordered)
      if (event.senderId == bot &&
          event.content['membership'] == 'leave' &&
          event.content['reason'] == _notInRemoteChat &&
          isStandIn(event.stateKey!))
        event,
  ];

  final swaps = <String, StandIn>{};
  final unclear = <String>{};
  for (final invite in invites) {
    final account = invite.stateKey!;
    final accounts = {
      for (final other in invites)
        if (near(other, invite)) other.stateKey!,
    };
    final removed = [
      for (final removal in removals)
        if (near(removal, invite)) removal,
    ];
    if (removed.isEmpty) continue;
    final joined = ordered.any(
      (event) =>
          event.stateKey == account &&
          event.senderId == account &&
          event.content['membership'] == 'join' &&
          near(event, invite),
    );
    final standIn = removed.first;
    final cameBack = ordered.any(
      (event) =>
          event.stateKey == standIn.stateKey &&
          event.content['membership'] == 'join' &&
          event.originServerTs.isAfter(standIn.originServerTs),
    );
    final known = swaps[account];
    if (accounts.length > 1 ||
        removed.length > 1 ||
        !joined ||
        cameBack ||
        (known != null && known.userId != standIn.stateKey)) {
      unclear.add(account);
      continue;
    }
    swaps[account] = (
      userId: standIn.stateKey!,
      name: standIn.content.tryGet<String>('displayname'),
      avatarUrl: standIn.content.tryGet<String>('avatar_url'),
    );
  }
  return swaps..removeWhere((account, _) => unclear.contains(account));
}
