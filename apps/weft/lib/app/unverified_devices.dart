import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart' show RoomTrust;
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// The unverified devices the user was told about in a chat and put the
/// notice away for; null while that is still being read.
///
/// Only the notice follows this. Who gets the keys to a message, and the sign
/// in the chat's bar, do not.
class UnverifiedSeen extends Notifier<Set<String>?> {
  UnverifiedSeen(this.chatId);

  final String chatId;

  String get _key => WeftSettings.unverifiedSeenPrefix + chatId;

  @override
  Set<String>? build() {
    final stores = ref.watch(storesBootstrapProvider);
    final settings = stores.value?.settings;
    // Without a store nothing is known to have been read.
    if (settings == null) return stores.isLoading ? null : const {};
    return switch (settings.getJson(_key)?['ids']) {
      final List<Object?> ids => ids.whereType<String>().toSet(),
      _ => const {},
    };
  }

  /// Puts the notice away for the devices in [trust], and for no others.
  void putAway(RoomTrust trust) {
    final ids = trust.unverifiedIds;
    ref.read(storesBootstrapProvider).value?.settings.setJson(_key, {
      'ids': [...ids],
    });
    state = ids;
  }
}

final unverifiedSeenProvider =
    NotifierProvider.family<UnverifiedSeen, Set<String>?, String>(
      UnverifiedSeen.new,
    );

extension UnverifiedNews on RoomTrust {
  /// Whether there is an unverified device here that is not among [seen].
  bool isNewsTo(Set<String>? seen) =>
      hasWarning &&
      seen != null &&
      (unverifiedIds.isEmpty || !seen.containsAll(unverifiedIds));
}
