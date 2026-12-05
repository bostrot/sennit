import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show networkFromUserId;

/// What the homeserver last said about one of a person's accounts.
typedef PresenceReading = ({
  String userId,
  bool online,
  bool currentlyActive,
  DateTime? lastActiveAt,
});

/// Whether a person is online, and when they were last seen, across every
/// account the conversation reaches them on.
///
/// Online when any account is: a merged person who is on Signal right now is
/// online, whatever their Matrix account last said. "Last seen" is the freshest
/// of them, for the same reason.
///
/// A bridge ghost's presence is skipped. None of the bridges brings a remote
/// network's online status into Matrix (mautrix-whatsapp: "full presence
/// bridging is not supported"; mautrix-telegram drops `UpdateUserStatus`;
/// bridgev2 has no presence call at all), and tuwunel stopped deriving it from
/// a ghost's typing and receipts. What a ghost still carries is left over from
/// before that: "online" from months ago that no timer ever turned off. Read
/// as presence, it put a permanent green dot on whoever happened to type
/// during the last server upgrade.
({bool online, DateTime? lastActiveAt})? mergePresence(
  Iterable<PresenceReading> readings,
) {
  var online = false;
  DateTime? lastActive;
  for (final reading in readings) {
    if (networkFromUserId(reading.userId) != ChatNetwork.matrix) continue;
    if (reading.online || reading.currentlyActive) online = true;
    final at = reading.lastActiveAt;
    if (at != null && (lastActive == null || at.isAfter(lastActive))) {
      lastActive = at;
    }
  }
  if (!online && lastActive == null) return null;
  return (online: online, lastActiveAt: lastActive);
}
