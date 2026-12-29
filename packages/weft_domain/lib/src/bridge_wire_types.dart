/// The mautrix bridgev2 wire namespace: the event types, state types and
/// content keys the bridges write under their vendor prefix.
///
/// These are wire identifiers, fixed by the bridges, so they cannot be
/// renamed — but they are spelled here and nowhere else. Every other file
/// reads them through these constants, and `tooling/scripts/wire_name_lint.dart`
/// fails CI when the vendor prefix turns up anywhere outside this file.
library;

const String _vendor = 'beeper';
const String _ns = 'com.$_vendor';

/// The bridge's verdict on an event it carried: `SUCCESS`, `FAIL`, … with an
/// `m.relates_to` naming the event.
const String bridgeSendStatusType = '$_ns.message_send_status';

/// The state event in which a bridge declares what a room carries.
const String bridgeRoomFeaturesType = '$_ns.room_features';

/// The event a bridge acts on to block or unblock a DM's other side on the
/// network.
const String bridgeBlockUserType = '$_ns.block_user';

/// The bridge-info key that says the DM's other side is blocked on the
/// network.
const String bridgeUserBlockedKey = '$_ns.user_blocked';

/// The bridge-info key that says what kind of chat a room is: `dm` for one
/// with a single person.
const String bridgeRoomTypeKey = '$_ns.room_type.v2';

/// The profile key listing what else a bridge knows somebody by, such as
/// `tel:+4915112345678`.
const String bridgeIdentifiersKey = '$_ns.bridge.identifiers';

/// The content key carrying the link previews the remote app showed.
const String bridgeLinkPreviewsKey = '$_ns.linkpreviews';

/// The key inside a link preview whose image is end-to-end encrypted.
const String bridgeImageEncryptionKey = '$_vendor:image:encryption';

/// The content key a bridge fork writes a forum topic's name into.
const String bridgeThreadNameKey = '$_ns.thread.name';

/// The content key carrying a custom-emoji reaction's shortcode.
const String bridgeReactionShortcodeKey = '$_ns.reaction.shortcode';

/// The provisioning API's key for the bridge's network type in `whoami`.
const String bridgeProvisioningTypeKey = '${_vendor}_bridge_type';

/// The content key on a message that stands for something the network did
/// rather than something a person said — a call started or missed, a chat
/// action.
const String bridgeActionMessageKey = '$_ns.action_message';

/// The `m.in_reply_to` key naming the room a cross-room reply's target is in.
const String bridgeCrossRoomIdKey = '$_ns.cross_room_id';

/// The `m.in_reply_to` key carrying the quoted event's content, which a
/// bridge uses instead of fetching a target it cannot reach.
const String bridgeQuoteKey = '$_ns.quote';
