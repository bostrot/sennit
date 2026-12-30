import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// The quality photos and videos are sent in unless a message says otherwise.
final mediaQualityProvider = Provider<MediaQuality>((ref) {
  ref.watch(settingsRevisionProvider);
  return MediaQuality.fromId(
    storesOrNull(ref)?.settings.getString(WeftSettings.mediaQuality),
  );
});
