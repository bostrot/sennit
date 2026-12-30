import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart' show ProfilePictureChoice;

import 'stores.dart';

/// Where the profile picture screen keeps the user's choice.
const String kProfilePictureKey = 'profile.picture';

/// Small copies of the chosen pictures, by `mxc://` uri, so they can be
/// shown without fetching authenticated media.
const String kProfilePicturePreviewsKey = 'profile.picture.previews';

/// The picture the user chose in Sennit, as a `data:` url, or null.
final ownPictureProvider = Provider<String?>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return null;
  final avatar = ProfilePictureChoice.fromJson(
    settings.getJson(kProfilePictureKey),
  ).avatar;
  final preview = settings.getJson(kProfilePicturePreviewsKey)?[avatar];
  return preview is String ? preview : null;
});
