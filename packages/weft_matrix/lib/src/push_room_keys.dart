import 'package:matrix/matrix.dart' as sdk;
import 'package:meta/meta.dart';

/// One stored Megolm room key, by where it is and what it is called.
typedef StoredRoomKey = ({String roomId, String sessionId});

/// One room key exported for the iOS notification service extension.
@immutable
class PushRoomKey {
  const PushRoomKey({required this.roomId, required this.export});

  /// The room the key was shared for. The extension decrypts nothing that
  /// claims to be from another.
  final String roomId;

  /// `InboundGroupSession.exportAtFirstKnownIndex`: the ratchet at the earliest
  /// index this device has, and the session's signing key. Enough to *read*
  /// messages from that index on and nothing else — no Olm state, nothing that
  /// advances.
  final String export;

  Map<String, String> toJson() => {'room': roomId, 'key': export};

  @override
  bool operator ==(Object other) =>
      other is PushRoomKey && other.roomId == roomId && other.export == export;

  @override
  int get hashCode => Object.hash(roomId, export);
}

/// How many of a room's newest keys the extension gets.
///
/// A push is for a message just sent, and a sender's newest session is what it
/// is sent under; older sessions only matter for the minutes after a rotation,
/// when a slow sender's device has not seen the new one yet.
const int kPushRoomKeysPerRoom = 3;

/// How many keys the extension gets in all: about 250 bytes each, so the file
/// it opens on every push stays well under a megabyte in a 24 MB process.
const int kMaxPushRoomKeys = 2000;

/// Which stored keys to export: the newest [perRoom] of each room in [rooms],
/// at most [max] in all.
///
/// [stored] is in the order the database holds it, which for the SDK's sqlite
/// store is the order the keys were written — so "newest" is "last". The
/// rooms are the ones the inbox lists, which is also how a left room's keys
/// stop being exported.
@visibleForTesting
List<StoredRoomKey> selectPushRoomKeys(
  List<StoredRoomKey> stored, {
  required Set<String> rooms,
  int perRoom = kPushRoomKeysPerRoom,
  int max = kMaxPushRoomKeys,
}) {
  final taken = <String, int>{};
  final picked = <StoredRoomKey>[];
  for (final key in stored.reversed) {
    if (picked.length >= max) break;
    if (!rooms.contains(key.roomId)) continue;
    final count = taken[key.roomId] ?? 0;
    if (count >= perRoom) continue;
    taken[key.roomId] = count + 1;
    picked.add(key);
  }
  return picked;
}

/// The room keys the iOS notification service extension may decrypt with, by
/// session id.
///
/// [previous] is the last export: a key already in it is carried over rather
/// than loaded and exported again, so a run that finds nothing new costs one
/// database read. A key whose first known index has since moved earlier (a
/// better copy arrived from backup) is still the old export until the session
/// drops out of the selection; that only costs the messages before the old
/// index, which no push is for.
Future<Map<String, PushRoomKey>> exportPushRoomKeys(
  sdk.Client client, {
  required Set<String> rooms,
  Map<String, PushRoomKey> previous = const {},
}) async {
  final keyManager = client.encryption?.keyManager;
  if (keyManager == null || rooms.isEmpty) return const {};
  final stored = await client.database.getAllInboundGroupSessions();
  final picked = selectPushRoomKeys([
    for (final s in stored) (roomId: s.roomId, sessionId: s.sessionId),
  ], rooms: rooms);

  final out = <String, PushRoomKey>{};
  for (final key in picked) {
    final known = previous[key.sessionId];
    if (known != null && known.roomId == key.roomId) {
      out[key.sessionId] = known;
      continue;
    }
    try {
      final session = await keyManager.loadInboundGroupSession(
        key.roomId,
        key.sessionId,
      );
      final inbound = session?.inboundGroupSession;
      if (inbound == null) continue;
      out[key.sessionId] = PushRoomKey(
        roomId: key.roomId,
        export: inbound.exportAtFirstKnownIndex(),
      );
    } catch (error) {
      // One key that will not load is one room's text missing from its
      // notifications, not a reason to export none.
      sdk.Logs().w('weft: room key ${key.sessionId} not exported: $error');
    }
  }
  return out;
}
