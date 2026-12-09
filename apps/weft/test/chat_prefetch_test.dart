import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/attachments/attachment_byte_cache.dart';
import 'package:weft/services/attachments/chat_prefetch.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/recording_repository.dart';

final _now = DateTime.utc(2026, 12, 9, 16);

Chat _chat(
  String id, {
  int minutesAgo = 0,
  bool pinned = false,
  bool archived = false,
  ChatRequestState? request,
}) => Chat(
  id: id,
  title: id,
  sources: [ChatSource(roomId: id, network: ChatNetwork.matrix)],
  activityAt: _now.subtract(Duration(minutes: minutesAgo)),
  pinned: pinned,
  archived: archived,
  request: request,
);

WeftMessage _message(
  String room,
  String id, {
  MessageKind kind = MessageKind.text,
  int minute = 0,
  int? size,
  bool redacted = false,
}) => WeftMessage(
  eventId: id,
  roomId: room,
  network: ChatNetwork.matrix,
  senderId: '@anna:example.org',
  senderName: 'Anna',
  timestamp: _now.add(Duration(minutes: minute)),
  kind: kind,
  isOwn: false,
  body: id,
  mediaSizeBytes: size,
  redacted: redacted,
);

class _Source extends TimelineSource {
  _Source(this.roomId, this.loaded, {this.more = false});

  @override
  final String roomId;

  @override
  List<WeftMessage> loaded;

  bool more;
  int pages = 0;

  @override
  ChatNetwork get network => ChatNetwork.matrix;

  @override
  bool get hasMore => more;

  @override
  Future<int> loadMore({int count = 30}) async {
    pages++;
    more = false;
    return 0;
  }
}

/// An inbox and timelines the test sets, counting what is fetched.
class _Repository extends RecordingChatRepository {
  _Repository(this.chats, this.sources) : super(DemoChatRepository());

  final List<Chat> chats;
  final Map<String, _Source> sources;
  final opened = <String>[];
  final fetched = <String>[];

  /// Called on each picture fetched, for a test to act mid-run.
  void Function()? onFetch;

  @override
  Stream<List<Chat>> watchChats() => Stream.value(chats);

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    opened.add(chatId);
    return MergedTimeline(sources: [sources[chatId]!]);
  }

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async {
    fetched.add(eventId);
    onFetch?.call();
    return Uint8List.fromList([1, 2, 3]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('prefetchCandidates', () {
    test('pinned first, then the most recent, without archive or requests', () {
      final picked = prefetchCandidates([
        _chat('old', minutesAgo: 90),
        _chat('new', minutesAgo: 1),
        _chat('pinned', minutesAgo: 500, pinned: true),
        _chat('archived', archived: true),
        _chat('request', request: ChatRequestState.pending),
        _chat('accepted', minutesAgo: 5, request: ChatRequestState.accepted),
      ], max: 3);
      expect(picked.map((c) => c.id), ['pinned', 'new', 'accepted']);
    });
  });

  group('prefetchMedia', () {
    test('the newest pictures, video thumbnails and small files', () {
      const room = '!r:example.org';
      final picked = prefetchMedia([
        _message(room, 'text', minute: 9),
        _message(room, 'photo', kind: MessageKind.image, minute: 8),
        _message(room, 'gone', kind: MessageKind.image, redacted: true),
        _message(room, 'big', kind: MessageKind.file, size: 50 << 20),
        _message(room, 'doc', kind: MessageKind.file, size: 200 << 10),
        _message(room, 'voice', kind: MessageKind.voice),
        _message(room, 'film', kind: MessageKind.video, size: 4 << 20),
        _message(room, 'sticker', kind: MessageKind.sticker),
        _message(room, 'older', kind: MessageKind.image),
      ], max: 4);
      expect(picked.map((m) => m.eventId), ['photo', 'doc', 'film', 'sticker']);
      expect(kAutoDownloadFileMaxBytes, greaterThan(200 << 10));
    });
  });

  group('ChatPrefetcher', () {
    late _Repository repository;
    late AttachmentByteCache cache;
    late MediaPrefetch mode;
    late bool metered;
    late bool batteryLow;
    late bool autoDownload;
    late int trims;

    setUp(() {
      repository = _Repository(
        [_chat('a', minutesAgo: 1), _chat('b', minutesAgo: 2)],
        {
          'a': _Source('a', [
            _message('a', 'a-photo', kind: MessageKind.image),
            _message('a', 'a-text'),
          ], more: true),
          'b': _Source('b', [
            _message('b', 'b-sticker', kind: MessageKind.sticker),
          ]),
        },
      );
      cache = AttachmentByteCache();
      mode = MediaPrefetch.wifi;
      metered = false;
      batteryLow = false;
      autoDownload = true;
      trims = 0;
    });

    ChatPrefetcher prefetcher() => ChatPrefetcher(
      repository: repository,
      byteCache: cache,
      mode: () => mode,
      autoDownload: () => autoDownload,
      metered: () async => metered,
      batteryLow: () async => batteryLow,
      trimCache: () async => trims++,
      pause: Duration.zero,
    );

    test('warms timelines and pictures where the chat looks first', () async {
      final report = await prefetcher().run();

      expect(report?.chats, 2);
      expect(report?.media, 2);
      expect(report?.cancelled, isFalse);
      expect(repository.opened, ['a', 'b']);
      expect(repository.sources['a']!.pages, 1, reason: 'a short timeline');
      expect(repository.fetched, ['a-photo', 'b-sticker']);
      expect(cache.get(AttachmentByteCache.keyFor('a', 'a-photo')), isNotNull);
      expect(trims, 1, reason: 'the cache limit is applied afterwards');
    });

    test('a picture already in memory is not fetched again', () async {
      cache.put(
        AttachmentByteCache.keyFor('a', 'a-photo'),
        Uint8List.fromList([9]),
      );
      await prefetcher().run();
      expect(repository.fetched, ['b-sticker']);
    });

    test('Wi-Fi only stays off on a metered network', () async {
      metered = true;
      expect(await prefetcher().run(), isNull);
      expect(repository.opened, isEmpty);
    });

    test('Wi-Fi only stays off in Battery Saver', () async {
      batteryLow = true;
      expect(await prefetcher().run(), isNull);
      expect(repository.opened, isEmpty);
    });

    test('Always runs on mobile data and in Battery Saver', () async {
      mode = MediaPrefetch.always;
      metered = true;
      batteryLow = true;
      expect((await prefetcher().run())?.chats, 2);
    });

    test('Off never runs', () async {
      mode = MediaPrefetch.off;
      metered = false;
      expect(await prefetcher().run(), isNull);
      expect(repository.opened, isEmpty);
    });

    test('with automatic downloads off only the timelines load', () async {
      autoDownload = false;
      final report = await prefetcher().run();
      expect(report?.chats, 2);
      expect(repository.fetched, isEmpty);
    });

    test('opening a chat stops the run after the item in hand', () async {
      final running = prefetcher();
      repository.onFetch = running.cancel;
      final report = await running.run();
      expect(report?.cancelled, isTrue);
      expect(repository.fetched, ['a-photo']);
      expect(repository.opened, ['a'], reason: 'b is never opened');
    });

    test('a resume soon after a run does not run again', () async {
      final running = ChatPrefetcher(
        repository: repository,
        byteCache: cache,
        mode: () => mode,
        autoDownload: () => autoDownload,
        metered: () async => false,
        batteryLow: () async => false,
        pause: Duration.zero,
        resumeDelay: Duration.zero,
      );
      await running.run();
      repository.opened.clear();
      running.schedule();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(repository.opened, isEmpty);
      running.dispose();
    });
  });

  test('the setting reads Wi-Fi only until it is changed', () {
    expect(MediaPrefetch.fromId(null), MediaPrefetch.wifi);
    expect(MediaPrefetch.fromId('nonsense'), MediaPrefetch.wifi);
    for (final mode in MediaPrefetch.values) {
      expect(MediaPrefetch.fromId(mode.id), mode);
    }
  });
}
