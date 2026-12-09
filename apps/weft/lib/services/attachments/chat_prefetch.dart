/// Recent chats loaded before they are opened, so they open at once.
///
/// Opening a chat used to start three waits in a row: the timeline read out of
/// the database, a page of history when the screen was short of it, and then
/// one download per picture on screen. Everything here is what that screen
/// would have fetched anyway, fetched earlier, through the same calls and into
/// the same caches: the timeline the repository keeps between visits, the
/// in-memory [AttachmentByteCache] the media bubble reads first, the Matrix
/// SDK's file cache under `matrix/files`, and [MediaFileStore] for documents.
///
/// It stays out of the way: one item at a time with a pause between, never
/// while the app is in the background, stopped the moment the user opens a
/// chat, and not at all on a metered network or in Battery Saver unless the
/// user chose "Always". The cache limit is applied afterwards like after any
/// other download.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../data/chat_repository.dart';
import '../ai/battery_budget.dart';
import 'attachment_byte_cache.dart';
import 'local_media_storage.dart';
import 'media_store.dart';

/// When recent chats load ahead of being opened.
enum MediaPrefetch {
  /// Never: each chat loads when it is opened.
  off('off'),

  /// On an unmetered network (Wi-Fi, Ethernet), and not in Battery Saver.
  wifi('wifi'),

  /// On any network, Battery Saver included.
  always('always');

  const MediaPrefetch(this.id);

  /// What [WeftSettings.mediaPrefetch] stores.
  final String id;

  /// Wi-Fi only for a missing or unknown value: a phone on mobile data should
  /// not start spending it because a setting was never touched.
  static MediaPrefetch fromId(String? id) => values.firstWhere(
    (mode) => mode.id == id,
    orElse: () => MediaPrefetch.wifi,
  );
}

/// What [WeftSettings.mediaPrefetch] currently says.
MediaPrefetch mediaPrefetch(SettingsStore settings) =>
    MediaPrefetch.fromId(settings.getString(WeftSettings.mediaPrefetch));

/// Whether the network the device is on now costs the user per byte: mobile
/// data, a phone's hotspot, a connection the user marked as metered, or iOS's
/// Low Data Mode.
///
/// Answered by the platform (`com.bostrot.weft/network`). A desktop has no
/// handler and is taken to be unmetered; a phone whose answer fails is taken to
/// be metered, so an error never spends mobile data.
Future<bool> activeNetworkMetered() async {
  try {
    return await _networkChannel.invokeMethod<bool>('isMetered') ?? false;
  } on MissingPluginException {
    return false;
  } on Object {
    return true;
  }
}

const MethodChannel _networkChannel = MethodChannel('com.bostrot.weft/network');

/// What one run did, for the log line and for tests.
@immutable
class PrefetchReport {
  const PrefetchReport({
    required this.chats,
    required this.media,
    required this.cancelled,
  });

  /// Chats whose timeline was opened.
  final int chats;

  /// Previews and small files fetched (or found already cached).
  final int media;

  /// Whether the run stopped early: the user opened a chat, the app left the
  /// foreground, or the setting changed.
  final bool cancelled;

  @override
  String toString() =>
      'PrefetchReport(chats: $chats, media: $media, cancelled: $cancelled)';
}

/// Loads the newest messages and their pictures for the chats most likely to
/// be opened next.
class ChatPrefetcher {
  ChatPrefetcher({
    required ChatRepository repository,
    required AttachmentByteCache byteCache,
    required MediaPrefetch Function() mode,
    required bool Function() autoDownload,
    Future<bool> Function() metered = activeNetworkMetered,
    Future<bool> Function() batteryLow = batteryTooLowForExtras,
    MediaFileStore? files,
    Future<void> Function()? trimCache,
    this.maxChats = 6,
    this.mediaPerChat = 4,
    this.minHistory = 20,
    this.pause = const Duration(milliseconds: 120),
    this.resumeDelay = const Duration(seconds: 4),
    this.minInterval = const Duration(minutes: 10),
    DateTime Function() clock = DateTime.now,
  }) : _repository = repository,
       _byteCache = byteCache,
       _mode = mode,
       _autoDownload = autoDownload,
       _metered = metered,
       _batteryLow = batteryLow,
       _files = files,
       _trimCache = trimCache,
       _clock = clock;

  final ChatRepository _repository;
  final AttachmentByteCache _byteCache;
  final MediaPrefetch Function() _mode;
  final bool Function() _autoDownload;
  final Future<bool> Function() _metered;
  final Future<bool> Function() _batteryLow;
  final MediaFileStore? _files;
  final Future<void> Function()? _trimCache;
  final DateTime Function() _clock;

  /// How many chats are warmed per run: pinned first, then the most recent.
  final int maxChats;

  /// How many of each chat's newest pictures, videos and files are fetched.
  final int mediaPerChat;

  /// Fewer loaded messages than this and one page of history is fetched, the
  /// page an opened chat would otherwise ask for before it fills the screen.
  final int minHistory;

  /// The breather between two items, which keeps this behind anything the
  /// user starts: a send, a scroll's downloads, a chat being opened.
  final Duration pause;

  /// How long after coming to the foreground a run starts: the first sync
  /// after a resume is the user's, not this.
  final Duration resumeDelay;

  /// The least time between two runs. Most resumes are a glance at a
  /// notification, and the chats warmed ten minutes ago are still warm.
  final Duration minInterval;

  /// Bumped to stop the run in progress; a run checks it between items.
  int _generation = 0;
  bool _running = false;
  bool _started = false;
  DateTime? _lastRun;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  /// Whether a run is going now.
  bool get running => _running;

  /// Runs once soon, and again whenever the app comes back to the foreground;
  /// stops whenever it leaves.
  void start() {
    if (_started) return;
    _started = true;
    _lifecycle = AppLifecycleListener(
      onResume: schedule,
      onHide: cancel,
      onPause: cancel,
    );
    schedule();
  }

  /// Runs after [resumeDelay], unless one ran within [minInterval].
  void schedule() {
    _timer?.cancel();
    final last = _lastRun;
    if (last != null && _clock().difference(last) < minInterval) return;
    _timer = Timer(resumeDelay, () => unawaited(run()));
  }

  /// Stops the run in progress after the item it is on, and any run waiting
  /// to start.
  ///
  /// Called when the user opens a chat: from then on the network is theirs.
  /// The chat they opened has whatever was already fetched for it.
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _generation++;
  }

  /// Whether a run may start now, by the setting, the network and the battery.
  Future<bool> allowed() async {
    switch (_mode()) {
      case MediaPrefetch.off:
        return false;
      case MediaPrefetch.always:
        return true;
      case MediaPrefetch.wifi:
        if (await _metered()) return false;
        return !await _batteryLow();
    }
  }

  /// One pass over the chats most likely to be opened next. Null when it did
  /// not start: the setting, the network or the battery said no, or a run was
  /// already going.
  Future<PrefetchReport?> run() async {
    if (_running) return null;
    _running = true;
    final generation = ++_generation;
    bool stopped() => generation != _generation || _mode() == MediaPrefetch.off;
    var chats = 0;
    var media = 0;
    try {
      if (!await allowed() || stopped()) return null;
      _lastRun = _clock();
      final inbox = await _repository.watchChats().first;
      for (final chat in prefetchCandidates(inbox, max: maxChats)) {
        if (stopped()) break;
        final MergedTimeline timeline;
        try {
          timeline = await _repository.timelineFor(chat.id);
        } on Object catch (error) {
          debugPrint('weft: prefetch of ${chat.id} skipped: $error');
          continue;
        }
        chats++;
        if (stopped()) break;
        if (timeline.view().messages.length < minHistory &&
            timeline.hasMoreHistory) {
          try {
            await timeline.loadMore();
          } on Object catch (error) {
            debugPrint('weft: prefetch history of ${chat.id} failed: $error');
          }
        }
        // Pictures only when the timeline would fetch them itself: with
        // automatic downloads off, each waits for a tap, and a prefetched one
        // would quietly undo that choice.
        if (!_autoDownload()) continue;
        for (final message in prefetchMedia(
          timeline.view().messages,
          max: mediaPerChat,
        )) {
          if (stopped()) break;
          await Future<void>.delayed(pause);
          if (stopped()) break;
          if (await _fetch(message)) media++;
        }
        await Future<void>.delayed(pause);
      }
      if (media > 0) await _trimCache?.call();
      final report = PrefetchReport(
        chats: chats,
        media: media,
        cancelled: stopped(),
      );
      debugPrint('weft: prefetch $report');
      return report;
    } finally {
      _running = false;
    }
  }

  /// Fetches one message's preview the way its bubble would, and keeps it
  /// where the bubble looks first.
  Future<bool> _fetch(WeftMessage message) async {
    try {
      if (message.kind == MessageKind.file) {
        final files = _files;
        if (files == null) return false;
        await files.stage(
          message,
          repository: _repository,
          viaRepository: true,
        );
        return true;
      }
      final key = AttachmentByteCache.keyFor(message.roomId, message.eventId);
      if (_byteCache.get(key) != null) return true;
      final bytes = await _repository.attachmentBytes(
        message.roomId,
        message.eventId,
        thumbnail: !previewUsesOriginal(message),
      );
      if (bytes == null) return false;
      _byteCache.put(key, bytes);
      return true;
    } on Object catch (error) {
      debugPrint('weft: prefetch of ${message.eventId} failed: $error');
      return false;
    }
  }

  void dispose() {
    cancel();
    _lifecycle?.dispose();
    _lifecycle = null;
  }
}

/// The chats worth warming, in order: pinned ones, then the most recently
/// active, leaving out archived chats and chat requests not yet accepted.
List<Chat> prefetchCandidates(List<Chat> chats, {required int max}) {
  final open = chats
      .where(
        (chat) =>
            !chat.archived &&
            (chat.request == null || chat.request == ChatRequestState.accepted),
      )
      .toList();
  open.sort((a, b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final at = a.lastActivityAt;
    final bt = b.lastActivityAt;
    if (at == null && bt == null) return 0;
    if (at == null) return 1;
    if (bt == null) return -1;
    return bt.compareTo(at);
  });
  return open.take(max).toList(growable: false);
}

/// The newest [max] messages in [messages] whose preview opening the chat
/// would download: pictures and stickers, a video's thumbnail, and documents
/// small enough to download by themselves. [messages] is newest first, as a
/// timeline view gives it, and so is the answer.
List<WeftMessage> prefetchMedia(
  List<WeftMessage> messages, {
  required int max,
}) {
  final picked = <WeftMessage>[];
  for (final message in messages) {
    if (picked.length >= max) break;
    if (message.redacted) continue;
    final size = message.mediaSizeBytes;
    final wanted = switch (message.kind) {
      MessageKind.image || MessageKind.sticker => true,
      // The thumbnail only: a poster cut out of the film is the bubble's job,
      // and downloading films is not what this is for.
      MessageKind.video => !message.loopsInline,
      MessageKind.file => size != null && size <= kAutoDownloadFileMaxBytes,
      _ => false,
    };
    if (wanted) picked.add(message);
  }
  return picked;
}

/// The prefetcher for this session, or null where there is nothing to warm:
/// before the stores are open, and in demo mode.
final chatPrefetcherProvider = Provider<ChatPrefetcher?>((ref) {
  final stores = storesOrNull(ref);
  if (stores == null) return null;
  final prefetcher = ChatPrefetcher(
    repository: ref.watch(chatRepositoryProvider),
    byteCache: ref.watch(attachmentByteCacheProvider),
    mode: () => mediaPrefetch(stores.settings),
    autoDownload: () => mediaAutoDownload(stores.settings),
    files: ref.watch(mediaFileStoreProvider),
    trimCache: () async {
      await ref
          .read(localMediaStorageProvider)
          .trimTo(mediaLimitBytes(stores.settings));
    },
  );
  ref.onDispose(prefetcher.dispose);
  return prefetcher;
});
