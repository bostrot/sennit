/// A group's photo on the wire: the `m.room.avatar` state event, and what a
/// bridge says about carrying it to the network.
library;

/// The state event holding a room's picture.
const String kRoomAvatarType = 'm.room.avatar';

/// Whether a bridge's room features say it turns a new group photo away.
///
/// A mautrix bridge (bridgev2) may list, under `state`, the state events it
/// carries, each with a support `level`: 2 full, 1 partial, 0 unsupported,
/// -1 dropped, -2 rejected. Only an explicit "no" counts: a bridge that lists
/// nothing, or predates the list, may still carry the photo, and says so in
/// its answer to the change.
bool groupPhotoRefusedByFeatures(Iterable<Map<String, Object?>> features) {
  for (final f in features) {
    final state = f['state'];
    if (state is! Map) continue;
    final avatar = state[kRoomAvatarType];
    if (avatar is! Map) continue;
    final level = avatar['level'];
    if (level is num && level <= 0) return true;
  }
  return false;
}

/// The content of an [kRoomAvatarType] event: [url] the uploaded picture, or
/// null for no picture at all.
Map<String, Object?> roomAvatarContent(
  Uri? url, {
  String mimeType = 'image/png',
  int? size,
  int? width,
  int? height,
}) => {
  if (url != null) ...{
    'url': url.toString(),
    'info': {'mimetype': mimeType, 'size': ?size, 'w': ?width, 'h': ?height},
  },
};
