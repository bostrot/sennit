import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../../data/demo_sticker_packs.dart';
import '../../services/attachments/local_media_storage.dart';

/// The user's sticker packs, or null where there are none to have: Sennit Web,
/// which has no Matrix session of its own, and a session not signed in yet.
final stickerPacksProvider = Provider<StickerPacks?>((ref) {
  if (kRemoteClient) return null;
  if (kDemoMode) return DemoStickerPacks();
  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;
  final packs = MatrixStickerPacks(session.client);
  ref.onDispose(packs.dispose);
  return packs;
});

/// Moves whenever the packs changed, here or on another device; the picker
/// and the settings screen watch it to redraw.
final stickerPacksRevisionProvider = StreamProvider<int>((ref) async* {
  final packs = ref.watch(stickerPacksProvider);
  var revision = 0;
  yield revision;
  if (packs == null) return;
  await for (final _ in packs.changes) {
    yield ++revision;
  }
});

/// The packs the picker shows in [roomId]: the user's, then the room's own.
final stickerPacksInProvider = Provider.family<List<StickerPack>, String?>((
  ref,
  roomId,
) {
  ref.watch(stickerPacksRevisionProvider);
  return ref.watch(stickerPacksProvider)?.packs(roomId: roomId) ?? const [];
});

/// Whether stickers load by themselves: the media auto-download setting, or
/// the user asked for this run's stickers with the picker's Load button.
final stickerDownloadProvider = Provider<bool>(
  (ref) =>
      ref.watch(mediaAutoDownloadProvider) ||
      ref.watch(stickerDownloadAllowedProvider),
);

/// Set by the picker's Load button when auto-download is off.
final stickerDownloadAllowedProvider =
    NotifierProvider<StickerDownloadAllowed, bool>(StickerDownloadAllowed.new);

class StickerDownloadAllowed extends Notifier<bool> {
  @override
  bool build() => false;

  void allow() => state = true;
}

/// A sticker's picture: from the cache always, from the homeserver only when
/// [stickerDownloadProvider] says so.
final stickerImageProvider = FutureProvider.family<Uint8List?, String>((
  ref,
  mxc,
) async {
  final packs = ref.watch(stickerPacksProvider);
  if (packs == null) return null;
  return packs.image(mxc, download: ref.watch(stickerDownloadProvider));
});

/// How many recent stickers the picker remembers.
const int kStickerRecentsLimit = 24;

const kStickerRecentsSetting = 'stickers.recent';

/// Stickers the user sent, most recent first.
///
/// On this device only, and whole rather than as references, so a sticker
/// from a pack since removed — or from a room's pack the user never added —
/// can still be sent again from here.
class StickerRecents extends Notifier<List<Sticker>> {
  @override
  List<Sticker> build() {
    final saved = storesOrNull(
      ref,
    )?.settings.getJson(kStickerRecentsSetting)?['stickers'];
    if (saved is! List) return const [];
    return [
      for (final json in saved)
        if (json is Map<String, Object?> && json['url'] is String)
          Sticker.fromJson(json),
    ];
  }

  void note(Sticker sticker) {
    state = [
      sticker,
      ...state.where((s) => s.url != sticker.url),
    ].take(kStickerRecentsLimit).toList(growable: false);
    storesOrNull(ref)?.settings.setJson(kStickerRecentsSetting, {
      'stickers': [for (final s in state) s.toJson()],
    });
  }
}

final stickerRecentsProvider = NotifierProvider<StickerRecents, List<Sticker>>(
  StickerRecents.new,
);
