/// Weft's Matrix layer: session lifecycle, E2EE, and the mapping from Matrix
/// events onto Weft's domain model.
///
/// Everything SDK-shaped stops here. `weft_merge` and the UI below it see only
/// `weft_domain` types, which is what keeps the merge logic device-free and
/// unit-testable.
library;

// Encryption types live in a separate library from the main SDK barrel.
export 'package:matrix/encryption.dart'
    show Bootstrap, BootstrapState, KeyVerification, KeyVerificationState;
export 'package:matrix/matrix.dart' show LoginFlow, OidcLoginSession;

export 'src/account_deactivation.dart';
export 'src/account_keys.dart';
export 'src/api_session.dart';
export 'src/blocking.dart';
export 'src/bridge_discovery.dart';
export 'src/bridge_state.dart';
export 'src/call_signalling.dart';
export 'src/database.dart';
export 'src/device_unlock.dart';
export 'src/devices.dart';
export 'src/expiring_sends.dart';
export 'src/ghost_names.dart';
export 'src/held_sends.dart';
export 'src/history.dart';
export 'src/homeserver.dart';
export 'src/key_backup.dart';
export 'src/link_preview.dart';
export 'src/login_identifier.dart';
export 'src/login_methods.dart';
export 'src/mapping.dart';
export 'src/polls.dart';
export 'src/media.dart';
export 'src/network_mute.dart';
export 'src/outgoing_link_preview.dart';
export 'src/matrix_timeline_source.dart';
export 'src/push_delivery.dart';
export 'src/push_room_keys.dart';
export 'src/push_rules.dart';
export 'src/pusher.dart';
export 'src/registration.dart';
export 'src/room_photo.dart';
export 'src/session.dart';
export 'src/turn_servers.dart';
export 'src/shrink.dart';
export 'src/stand_in_swaps.dart';
export 'src/sticker_packs.dart';
export 'src/todo_scores.dart';
export 'src/upload.dart';
export 'src/verification.dart';
