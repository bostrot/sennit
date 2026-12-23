import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// Whether archived chats stay archived, and quiet, when a message arrives.
/// Off by default: the chat comes back to the inbox. See `archiveOrderFor`.
final keepArchivedProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  return storesOrNull(ref)?.settings.getBool(WeftSettings.keepArchived) ??
      false;
});
