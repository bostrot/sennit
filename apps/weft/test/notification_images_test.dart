import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_images.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft/services/notifications/notification_share.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/notification_fixtures.dart';

final DateTime _now = DateTime.utc(2026, 1, 15, 12);

final Uint8List _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

final Chat _chat = Chat(
  id: '!wa:example.org',
  title: 'Grace',
  sources: const [
    ChatSource(roomId: '!wa:example.org', network: ChatNetwork.whatsapp),
  ],
);

Chat? _chatForRoom(String roomId) => roomId == _chat.id ? _chat : null;

WeftMessage _photo({
  String eventId = r'$photo',
  MessageKind kind = MessageKind.image,
  bool spoiler = false,
  bool playsAsGif = false,
  String? attachmentUrl = r'$photo',
}) => WeftMessage(
  eventId: eventId,
  roomId: '!wa:example.org',
  network: ChatNetwork.whatsapp,
  senderId: '@whatsapp_grace:example.org',
  senderName: 'Grace',
  timestamp: _now,
  kind: kind,
  isOwn: false,
  body: 'beach.jpg',
  attachmentUrl: attachmentUrl,
  mediaSpoiler: spoiler,
  playsAsGif: playsAsGif,
);

void main() {
  group('notificationShowsImage', () {
    bool shows(
      WeftMessage message, {
      bool showPreviews = true,
      bool appLocked = false,
    }) => notificationShowsImage(
      message,
      showPreviews: showPreviews,
      appLocked: appLocked,
    );

    test('photos, stickers and GIFs show their picture', () {
      expect(shows(_photo()), isTrue);
      expect(shows(_photo(kind: MessageKind.sticker)), isTrue);
      expect(shows(_photo(kind: MessageKind.video, playsAsGif: true)), isTrue);
    });

    test('a video, a file or a text does not', () {
      expect(shows(_photo(kind: MessageKind.video)), isFalse);
      expect(shows(_photo(kind: MessageKind.file)), isFalse);
      expect(
        shows(_photo(kind: MessageKind.text, attachmentUrl: null)),
        isFalse,
      );
    });

    test('hidden previews, the app lock and a spoiler keep it out', () {
      expect(shows(_photo(), showPreviews: false), isFalse);
      expect(shows(_photo(), appLocked: true), isFalse);
      expect(shows(_photo(spoiler: true)), isFalse);
    });
  });

  test('the image type is read from the bytes', () {
    expect(sniffImageMimeType(_jpeg), 'image/jpeg');
    expect(
      sniffImageMimeType(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0])),
      'image/png',
    );
    expect(
      sniffImageMimeType(Uint8List.fromList('GIF89a'.codeUnits)),
      'image/gif',
    );
    expect(
      sniffImageMimeType(
        Uint8List.fromList('RIFF\x00\x00\x00\x00WEBP'.codeUnits),
      ),
      'image/webp',
    );
    expect(sniffImageMimeType(Uint8List.fromList('<html>'.codeUnits)), isNull);
  });

  group('NotificationImageCache', () {
    late Directory directory;

    setUp(() => directory = Directory.systemTemp.createTempSync('notif_img'));
    tearDown(() => directory.deleteSync(recursive: true));

    test('writes the thumbnail once and serves it from disk after', () async {
      var fetches = 0;
      final cache = NotificationImageCache(
        directory: directory,
        thumbnail: (roomId, eventId) async {
          fetches++;
          return _jpeg;
        },
      );

      final first = await cache.load(_photo());
      final second = await cache.load(_photo());

      expect(fetches, 1);
      expect(first, second);
      expect(first!.mimeType, 'image/jpeg');
      expect(File(first.path).readAsBytesSync(), _jpeg);
      expect(
        first.androidUri,
        startsWith('content://$kNotificationImageAuthority/images/img_'),
      );
      expect(first.androidUri, endsWith('.jpg'));
    });

    test('a failed, slow, too big or non-picture download is null', () async {
      Future<NotificationImage?> load(
        Future<Uint8List?> Function() fetch, {
        Duration wait = const Duration(seconds: 1),
      }) => NotificationImageCache(
        directory: directory,
        thumbnail: (_, _) => fetch(),
        wait: wait,
      ).load(_photo(eventId: '\$${DateTime.now().microsecondsSinceEpoch}'));

      expect(await load(() async => null), isNull);
      expect(await load(() async => throw StateError('offline')), isNull);
      expect(
        await load(
          () => Completer<Uint8List?>().future,
          wait: const Duration(milliseconds: 10),
        ),
        isNull,
      );
      expect(
        await load(
          () async =>
              Uint8List(kMaxNotificationImageBytes + 1)
                ..setAll(0, [0xff, 0xd8, 0xff]),
        ),
        isNull,
      );
      expect(
        await load(() async => Uint8List.fromList('<html>'.codeUnits)),
        isNull,
      );
    });

    test('keeps at most maxFiles pictures', () async {
      final cache = NotificationImageCache(
        directory: directory,
        thumbnail: (_, _) async => _jpeg,
        maxFiles: 3,
      );
      for (var i = 0; i < 6; i++) {
        await cache.load(_photo(eventId: '\$p$i'));
      }
      expect(directory.listSync(), hasLength(3));
    });
  });

  group('NotificationPresentation.forMessage', () {
    NotificationContent content(String eventId) => NotificationContent(
      eventId: eventId,
      roomId: '!wa:example.org',
      groupKey: '!wa:example.org',
      title: 'Grace',
      body: '📷 Photo',
      senderName: 'Grace',
      timestamp: _now,
      network: ChatNetwork.whatsapp,
      deepLink: 'weft://chat/!wa%3Aexample.org',
    );

    test('a photo line carries its picture as MessagingStyle data', () {
      const image = NotificationImage(
        path: '/cache/notification-images/img_1.jpg',
        mimeType: 'image/jpeg',
      );
      final text = content(r'$text');
      final photo = content(r'$photo');
      final presentation = NotificationPresentation.forMessage(
        content: photo,
        conversation: [text, photo],
        images: {r'$photo': image},
        attachmentPath: '/tmp/attach_1.jpg',
      );

      final messages =
          (presentation.details.android!.styleInformation!
                  as MessagingStyleInformation)
              .messages!;
      expect(messages.first.dataUri, isNull);
      expect(messages.last.dataMimeType, 'image/jpeg');
      expect(
        messages.last.dataUri,
        'content://$kNotificationImageAuthority/images/img_1.jpg',
      );
      // iOS and macOS attach the copy.
      expect(
        presentation.details.iOS!.attachments!.single.filePath,
        '/tmp/attach_1.jpg',
      );
      expect(
        presentation.details.macOS!.attachments!.single.filePath,
        '/tmp/attach_1.jpg',
      );
    });

    test('without a picture nothing is attached', () {
      final presentation = NotificationPresentation.forMessage(
        content: content(r'$photo'),
      );
      final message =
          (presentation.details.android!.styleInformation!
                  as MessagingStyleInformation)
              .messages!
              .single;
      expect(message.dataUri, isNull);
      expect(presentation.details.iOS!.attachments, isNull);
    });
  });

  group('WeftNotificationService', () {
    late RecordingNotificationSink sink;
    late FakeNotificationSession session;
    late MatrixNotificationPipeline pipeline;
    late NotificationPolicy policy;

    setUp(() {
      sink = RecordingNotificationSink();
      session = FakeNotificationSession();
      policy = NotificationPolicy();
      pipeline = MatrixNotificationPipeline(
        session: session,
        chatForRoom: _chatForRoom,
        policy: () => policy,
        now: () => _now,
      );
    });

    tearDown(() async {
      await pipeline.dispose();
      await session.close();
    });

    Future<WeftNotificationService> start({
      required NotificationImageLoader loader,
      bool locked = false,
    }) async {
      final service = WeftNotificationService(
        sink: sink,
        pipeline: pipeline,
        chatForRoom: _chatForRoom,
        imageLoader: loader,
        appLocked: () => locked,
        copyAttachments: false,
      );
      addTearDown(service.dispose);
      await service.start();
      return service;
    }

    Message? lastLine() =>
        (sink.shown.last.details.android!.styleInformation!
                as MessagingStyleInformation)
            .messages!
            .last;

    const image = NotificationImage(
      path: '/cache/notification-images/img_1.jpg',
      mimeType: 'image/jpeg',
    );

    test('a photo notification shows the photo', () async {
      final asked = <String>[];
      await start(
        loader: (message) async {
          asked.add(message.eventId);
          return image;
        },
      );
      await pipeline.handleMessage(_photo());
      await pumpEventQueue();

      expect(asked, [r'$photo']);
      expect(lastLine()!.dataUri, image.androidUri);
      expect(lastLine()!.text, contains('beach.jpg'));
    });

    test('a failed download still notifies, with the text', () async {
      await start(loader: (_) async => throw StateError('offline'));
      await pipeline.handleMessage(_photo());
      await pumpEventQueue();

      expect(sink.shown, hasLength(1));
      expect(lastLine()!.dataUri, isNull);
    });

    test(
      'no picture is even fetched with previews off or the app locked',
      () async {
        final asked = <String>[];
        Future<NotificationImage?> loader(WeftMessage m) async {
          asked.add(m.eventId);
          return image;
        }

        policy = NotificationPolicy(showPreviews: false);
        await start(loader: loader);
        await pipeline.handleMessage(_photo(eventId: r'$a'));
        await pumpEventQueue();
        expect(lastLine()!.dataUri, isNull);

        policy = NotificationPolicy();
        await pipeline.dispose();
        pipeline = MatrixNotificationPipeline(
          session: session,
          chatForRoom: _chatForRoom,
          policy: () => policy,
          now: () => _now,
        );
        await start(loader: loader, locked: true);
        await pipeline.handleMessage(_photo(eventId: r'$b'));
        await pumpEventQueue();
        expect(lastLine()!.dataUri, isNull);

        expect(asked, isEmpty);
      },
    );
  });

  test('the iOS share says whether photos may show', () {
    Map<String, Object?> directory({
      required bool showPreviews,
      required bool showImages,
    }) => notificationShareDirectory(
      chats: const [],
      showPreviews: showPreviews,
      showImages: showImages,
      words: WeftNotifyStrings.english,
    );

    expect(directory(showPreviews: true, showImages: true)['showImages'], true);
    expect(
      directory(showPreviews: true, showImages: false)['showImages'],
      false,
    );
    expect(
      directory(showPreviews: false, showImages: true)['showImages'],
      false,
    );
  });
}
