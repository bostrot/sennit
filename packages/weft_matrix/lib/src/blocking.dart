import 'package:weft_domain/weft_domain.dart';

/// Blocking on the wire: the ignore list, the bridges' block event, and the
/// report a homeserver's admins read.

/// The spec's ignore list, in account data. The homeserver applies it: no
/// messages, no invites, on every device, without telling the person.
const String kIgnoredUsersType = 'm.ignored_user_list';

/// What Sennit remembers about each block — name, picture, network, and
/// whether the network itself was asked — keyed by user id, beside the
/// ignore list in account data so the account's other devices know it too.
const String kBlockedRecordsType = 'com.bostrot.weft.blocked';

/// The event a mautrix bridge (bridgev2) acts on to block or unblock the
/// other side of a DM on the network itself: `{"block": true}`. Answered with
/// a `com.beeper.message_send_status` like any other event the bridge carries.
const String kBlockUserEventType = 'com.beeper.block_user';

/// Whether a bridge's room features say it can block the DM's other side on
/// the network: `block_user: true` in `com.beeper.room_features`.
///
/// Today that is WhatsApp, Signal, Telegram and Meta's Instagram and
/// Messenger bridges — but read per room, never assumed from the network,
/// because a bridge built before the feature carries the same name and
/// refuses the event.
bool canBlockOnNetworkFromFeatures(Iterable<Map<String, Object?>> features) =>
    features.any((f) => f['block_user'] == true);

/// The content of a [kBlockUserEventType] event.
Map<String, Object?> blockUserContent({required bool block}) => {
  'block': block,
};

/// The path of a report about [eventId] in [roomId], below `_matrix`.
String reportEventPath(String roomId, String eventId) =>
    '/client/v3/rooms/${Uri.encodeComponent(roomId)}'
    '/report/${Uri.encodeComponent(eventId)}';

/// The path of a report about [userId], below `_matrix`.
String reportUserPath(String userId) =>
    '/client/v3/users/${Uri.encodeComponent(userId)}/report';

/// What `/rooms/{roomId}/report/{eventId}` is sent.
///
/// The reason is the fixed English of [ReportReason.reportText]: it is read by
/// a server admin, not by the user, and in no particular language.
Map<String, Object?> reportEventBody(ReportReason reason) => {
  'reason': reason.reportText,
};

/// What `/users/{userId}/report` is sent (MSC4260). A homeserver that
/// predates it answers 404, and the event report alone has to do.
Map<String, Object?> reportUserBody(ReportReason reason) => {
  'reason': reason.reportText,
};

/// The [kBlockedRecordsType] content with [person] in it.
Map<String, Object?> blockedRecordsWith(
  Map<String, Object?>? current,
  BlockedPerson person,
) => {...?current, person.userId: person.toJson()};

/// The [kBlockedRecordsType] content with [userIds] out of it.
Map<String, Object?> blockedRecordsWithout(
  Map<String, Object?>? current,
  Iterable<String> userIds,
) => {...?current}..removeWhere((key, _) => userIds.contains(key));

/// The records in [kBlockedRecordsType] content, by user id; anything that
/// does not parse is skipped rather than failing the whole list.
Map<String, BlockedPerson> blockedRecordsOf(Map<String, Object?>? content) {
  final out = <String, BlockedPerson>{};
  for (final MapEntry(:key, :value) in (content ?? const {}).entries) {
    if (value is! Map) continue;
    try {
      final person = BlockedPerson.fromJson({
        ...value.cast<String, Object?>(),
        'user': key,
      });
      out[key] = person;
    } on Object {
      continue;
    }
  }
  return out;
}
