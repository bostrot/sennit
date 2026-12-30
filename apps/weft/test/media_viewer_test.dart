import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/media_viewer.dart';
import 'package:weft/services/attachments/media_exporter.dart';
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/attachments/media_windows.dart';
import 'package:weft/services/attachments/video_surface.dart';
import 'package:weft/services/models/model_transport.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';
import 'support/semantics_probe.dart';

import 'package:weft/app/localisation.dart';

/// Records what it was asked to fetch and writes fixture bytes at the target.
class _FakeTransport implements ModelDownloadTransport {
  Uri? url;
  Map<String, String>? headers;
  File? target;
  int calls = 0;

  @override
  Future<void> download({
    required Uri url,
    required File target,
    required int expectedBytes,
    required String displayName,
    Map<String, String> headers = const {},
    void Function(int totalOnDisk)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool requiresWiFi = false,
  }) async {
    calls++;
    this.url = url;
    this.headers = headers;
    this.target = target;
    await target.writeAsBytes(kPixel);
  }

  @override
  void dispose() {}
}

/// Appends whatever of [whole] is not on disk yet, as a Range request would.
class _ResumingTransport implements ModelDownloadTransport {
  _ResumingTransport(this.whole);

  final Uint8List whole;
  int? resumedFrom;

  @override
  Future<void> download({
    required Uri url,
    required File target,
    required int expectedBytes,
    required String displayName,
    Map<String, String> headers = const {},
    void Function(int totalOnDisk)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool requiresWiFi = false,
  }) async {
    final have = target.existsSync() ? target.lengthSync() : 0;
    resumedFrom = have;
    await target.writeAsBytes(whole.sublist(have), mode: FileMode.append);
  }

  @override
  void dispose() {}
}

/// A store that hands back a file already on disk, with no I/O of its own.
///
/// Real staging awaits a real read, and a `testWidgets` body runs in a fake-async
/// zone where a real read never completes — the widget would sit on its spinner
/// for the whole test. [stageAttachment] is covered by the plain `test`s below,
/// where awaiting the disk works.
class _FakeStore implements MediaFileStore {
  _FakeStore(this.file, {this.failure, this.gate});

  final File? file;
  final String? failure;

  /// Held open to stand in for a download still on the wire.
  final Future<void>? gate;
  int calls = 0;

  @override
  Future<File> stage(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool viaRepository = false,
  }) async {
    calls++;
    final gate = this.gate;
    if (gate != null) await gate;
    final failure = this.failure;
    if (failure != null) throw MediaUnavailableException(failure);
    return file!;
  }

  @override
  Future<File?> staged(WeftMessage message) async => null;

  @override
  Future<File>? staging(String eventId) => null;

  @override
  Future<void> purge(String eventId) async {}

  @override
  void dispose() {}
}

/// Remembers the windows it was asked to open.
class _FakeWindowLauncher implements MediaWindowLauncher {
  final List<MediaWindowRequest> opened = [];

  @override
  Future<String> open(MediaWindowRequest request) async {
    opened.add(request);
    return 'window-${opened.length}';
  }

  @override
  Future<void> close(String id) async {}
}

class _FakeExporter implements MediaExporter {
  _FakeExporter({this.canSave = true, this.savedPath = '/tmp/out.jpg'});

  @override
  final bool canSave;

  final String? savedPath;

  String? suggestedName;
  String? savedMimeType;
  String? sharedMimeType;
  Rect? sharedOrigin;
  int shares = 0;

  @override
  Future<String?> save(
    File file, {
    required String suggestedName,
    String? mimeType,
  }) async {
    this.suggestedName = suggestedName;
    savedMimeType = stagedMimeType(file);
    return savedPath;
  }

  @override
  Future<void> share(
    File file, {
    String? mimeType,
    String? text,
    Rect? origin,
  }) async {
    shares++;
    sharedMimeType = mimeType;
    sharedOrigin = origin;
  }
}

void main() {
  const roomId = '!room:example.org';

  WeftMessage media({
    required MessageKind kind,
    String eventId = '\$one',
    String body = 'holiday.jpg',
    String? attachmentUrl = 'mxc://example.org/abc',
    bool isOwn = false,
    int? sizeBytes,
    DateTime? timestamp,
  }) => WeftMessage(
    eventId: eventId,
    roomId: roomId,
    network: ChatNetwork.matrix,
    senderId: '@anna:example.org',
    senderName: 'Anna Maven',
    timestamp: timestamp ?? DateTime(2026, 3, 4, 9, 30),
    kind: kind,
    isOwn: isOwn,
    body: body,
    attachmentUrl: attachmentUrl,
    mediaSizeBytes: sizeBytes,
  );

  group('attachmentFileName', () {
    test('adopts a body that is a filename', () {
      expect(attachmentFileName(media(kind: MessageKind.image)), 'holiday.jpg');
    });

    // The failure this exists to prevent: a bridge's "Forwarded" or a real
    // caption becoming the name of a file in the user's Downloads folder.
    test('never lets a caption become a filename', () {
      final name = attachmentFileName(
        media(kind: MessageKind.image, body: 'from the beach'),
        mimeType: 'image/jpeg',
      );
      expect(name, isNot(contains('beach')));
      expect(name, endsWith('.jpg'));
    });

    test(
      'derives the extension from the sniffed type when there is no name',
      () {
        expect(
          attachmentFileName(
            media(kind: MessageKind.video, body: '', eventId: r'$clip'),
            mimeType: 'video/mp4',
          ),
          'weft-_clip.mp4',
        );
      },
    );

    test('leaves the extension off rather than inventing one', () {
      expect(
        attachmentFileName(
          media(kind: MessageKind.file, body: 'Forwarded'),
          mimeType: 'application/octet-stream',
        ),
        isNot(contains('.')),
      );
    });

    // A body is attacker-controlled: it arrives from whatever client sent the
    // event, and it decides a path here.
    test('a body cannot escape the directory it is written into', () {
      final name = attachmentFileName(
        media(kind: MessageKind.file, body: '../../secrets.env'),
      );
      expect(name, 'secrets.env');
      expect(name, isNot(contains('/')));
      expect(p.isAbsolute(name), isFalse);
    });

    test(
      'an event id with matrix punctuation still makes a path component',
      () {
        final name = attachmentFileName(
          media(
            kind: MessageKind.image,
            eventId: r'$aB/c:example.org',
            body: '',
          ),
        );
        expect(name, isNot(contains('/')));
        expect(name, isNot(contains(':')));
      },
    );
  });

  group('stageAttachment', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('weft_media_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    // The unencrypted branch: a URL exists, so the bytes stream to disk through
    // the download service and never pass through this isolate whole.
    test(
      'a plain attachment goes through the transport, with its headers',
      () async {
        final repository = StubChatRepository(
          location: AttachmentLocation(
            url: Uri.parse('https://hs.example.org/_matrix/client/v1/media/x'),
            headers: const {'authorization': 'Bearer tok'},
          ),
        );
        final transport = _FakeTransport();

        final file = await stageAttachment(
          media(kind: MessageKind.image),
          repository: repository,
          transport: transport,
          directory: dir,
        );

        expect(transport.calls, 1);
        expect(transport.url.toString(), contains('/media/x'));
        expect(transport.headers, {'authorization': 'Bearer tok'});
        expect(repository.byteCalls, 0, reason: 'no need to decrypt anything');
        expect(file.readAsBytesSync(), kPixel);
        expect(p.basename(file.path), 'holiday.jpg');
      },
    );

    // The encrypted branch, and the reason the fork exists: ciphertext behind an
    // mxc URI is not the file, so there is no URL to give the transport.
    test('an encrypted attachment is decrypted rather than fetched', () async {
      final repository = StubChatRepository(bytes: kPixel);
      final transport = _FakeTransport();

      final file = await stageAttachment(
        media(kind: MessageKind.image),
        repository: repository,
        transport: transport,
        directory: dir,
      );

      expect(transport.calls, 0);
      expect(repository.byteCalls, 1);
      expect(file.readAsBytesSync(), kPixel);
    });

    // Saving a 96-pixel crop of the photo the user asked for would look like it
    // had worked.
    test('the decrypted copy is the original, not the thumbnail', () async {
      var askedForThumbnail = true;
      final repository = _RecordingBytesRepository((thumbnail) {
        askedForThumbnail = thumbnail;
        return kPixel;
      });

      await stageAttachment(
        media(kind: MessageKind.image),
        repository: repository,
        transport: _FakeTransport(),
        directory: dir,
      );

      expect(askedForThumbnail, isFalse);
    });

    // The timeline's own fetch — a GIF to loop, a poster frame to pull — takes
    // the repository path even in a plain room: no download notification for
    // a bubble scrolled past, and the same authenticated, decrypting fetch the
    // bubble's pictures already use.
    test('a fetch for the timeline never goes through the transport', () async {
      final repository = StubChatRepository(
        bytes: kPixel,
        location: AttachmentLocation(
          url: Uri.parse('https://hs.example.org/_matrix/client/v1/media/x'),
          headers: const {'authorization': 'Bearer tok'},
        ),
      );
      final transport = _FakeTransport();

      final file = await stageAttachment(
        media(kind: MessageKind.video, body: 'video.mp4'),
        repository: repository,
        transport: transport,
        directory: dir,
        viaRepository: true,
      );

      expect(transport.calls, 0);
      expect(repository.locationCalls, 0);
      expect(repository.lastThumbnail, isFalse);
      expect(file.readAsBytesSync(), kPixel);
    });

    test('a store stages one event once, however many ask at once', () async {
      final repository = StubChatRepository(bytes: kPixel);
      final store = MediaFileStore(
        transport: _FakeTransport(),
        directory: () async => dir,
      );
      final message = media(kind: MessageKind.video, body: 'video.mp4');

      final results = await Future.wait([
        store.stage(message, repository: repository, viaRepository: true),
        store.stage(message, repository: repository),
      ]);

      expect(repository.byteCalls, 1);
      expect(results[0].path, results[1].path);
    });

    test('the second call reuses the staged file', () async {
      final repository = StubChatRepository(bytes: kPixel);
      final transport = _FakeTransport();
      final message = media(kind: MessageKind.image);

      final first = await stageAttachment(
        message,
        repository: repository,
        transport: transport,
        directory: dir,
      );
      final second = await stageAttachment(
        message,
        repository: repository,
        transport: transport,
        directory: dir,
      );

      expect(second.path, first.path);
      expect(repository.byteCalls, 1, reason: 'Share after Save is free');
    });

    // Two senders both send `image.jpg`; a flat staging folder would serve the
    // first one's photo for the second one's bubble.
    test('two events with the same filename do not collide', () async {
      final repository = StubChatRepository(bytes: kPixel);
      final one = await stageAttachment(
        media(kind: MessageKind.image, eventId: r'$one'),
        repository: repository,
        transport: _FakeTransport(),
        directory: dir,
      );
      final two = await stageAttachment(
        media(kind: MessageKind.image, eventId: r'$two'),
        repository: repository,
        transport: _FakeTransport(),
        directory: dir,
      );

      expect(p.basename(one.path), p.basename(two.path));
      expect(one.path, isNot(two.path));
    });

    // A half file left behind by a cancelled save would otherwise be handed on
    // by every later Share as though it were the whole thing.
    test('a download in progress is not mistaken for a finished one', () async {
      final repository = StubChatRepository(
        location: AttachmentLocation(url: Uri.parse('https://hs/x')),
      );
      final transport = _FakeTransport();

      final file = await stageAttachment(
        media(kind: MessageKind.image),
        repository: repository,
        transport: transport,
        directory: dir,
      );

      expect(transport.target!.path, endsWith('.part'));
      expect(transport.target!.existsSync(), isFalse);
      expect(file.path, isNot(endsWith('.part')));
      expect(file.existsSync(), isTrue);
    });

    // End-to-end encrypted media takes the same resumable route as plain
    // media: the ciphertext is fetched to disk, and only decrypted once it is
    // all there.
    test(
      'an encrypted attachment is fetched as ciphertext, then decrypted',
      () async {
        Uint8List? decrypted;
        final repository = StubChatRepository(
          bytes: Uint8List.fromList([9, 9, 9]),
          location: AttachmentLocation(
            url: Uri.parse('https://hs.example.org/_matrix/client/v1/media/c'),
            headers: const {'authorization': 'Bearer tok'},
            decrypt: (ciphertext) async {
              decrypted = ciphertext;
              return Uint8List.fromList(ciphertext.reversed.toList());
            },
          ),
        );
        final transport = _FakeTransport();

        final file = await stageAttachment(
          media(kind: MessageKind.image),
          repository: repository,
          transport: transport,
          directory: dir,
        );

        expect(transport.calls, 1);
        expect(transport.headers, {'authorization': 'Bearer tok'});
        expect(transport.target!.path, endsWith('.enc'));
        expect(transport.target!.existsSync(), isFalse, reason: 'tidied away');
        expect(decrypted, kPixel);
        expect(file.readAsBytesSync(), kPixel.reversed.toList());
        expect(repository.byteCalls, 0, reason: 'never held by the SDK');
      },
    );

    test(
      'an interrupted encrypted download resumes from its partial file',
      () async {
        final message = media(kind: MessageKind.video, body: 'film.mp4');
        final ciphertext = Uint8List.fromList(List.generate(64, (i) => i));
        // Where the file goes, found by staging it once and taking it away.
        // Half of it, left behind by the attempt the network dropped.
        final staged = await stageAttachment(
          message,
          repository: StubChatRepository(bytes: kPixel),
          transport: _FakeTransport(),
          directory: dir,
          viaRepository: true,
        );
        staged.deleteSync();
        final partial = File('${staged.path}.enc')
          ..writeAsBytesSync(ciphertext.sublist(0, 32));
        final transport = _ResumingTransport(ciphertext);
        Uint8List? decrypted;

        await stageAttachment(
          message,
          repository: StubChatRepository(
            location: AttachmentLocation(
              url: Uri.parse('https://hs/c'),
              decrypt: (bytes) async => decrypted = bytes,
            ),
          ),
          transport: transport,
          directory: dir,
        );

        expect(transport.resumedFrom, 32);
        expect(decrypted, ciphertext);
        expect(partial.existsSync(), isFalse);
      },
    );

    test('a ciphertext that fails its hash is dropped, not saved', () async {
      final repository = StubChatRepository(
        location: AttachmentLocation(
          url: Uri.parse('https://hs/c'),
          decrypt: (ciphertext) async => null,
        ),
      );
      final transport = _FakeTransport();
      final message = media(kind: MessageKind.image);

      await expectLater(
        stageAttachment(
          message,
          repository: repository,
          transport: transport,
          directory: dir,
        ),
        throwsA(isA<MediaUnavailableException>()),
      );
      expect(transport.target!.existsSync(), isFalse);
      expect(
        File(transport.target!.path.replaceAll('.enc', '')).existsSync(),
        isFalse,
      );
    });

    test('an attachment with no bytes says so rather than writing nothing', () {
      expect(
        () => stageAttachment(
          media(kind: MessageKind.image),
          repository: StubChatRepository(),
          transport: _FakeTransport(),
          directory: dir,
        ),
        throwsA(isA<MediaUnavailableException>()),
      );
    });
  });

  group('the gallery', () {
    test('is the conversation\'s media, oldest first', () {
      // As the timeline holds it: newest first.
      final messages = [
        media(kind: MessageKind.video, eventId: r'$c'),
        media(kind: MessageKind.text, eventId: r'$b', attachmentUrl: null),
        media(kind: MessageKind.image, eventId: r'$a'),
      ];

      expect(viewableMedia(messages).map((m) => m.eventId), [r'$a', r'$c']);
    });

    // A swipe from a photograph to a spreadsheet is not a gesture anyone means
    // to make, so files and audio are not in the roll — they still open, alone.
    test('leaves out the kinds there is no picture of', () {
      final messages = [
        media(kind: MessageKind.file, eventId: r'$pdf', body: 'report.pdf'),
        media(kind: MessageKind.audio, eventId: r'$song', body: 'song.mp3'),
        media(kind: MessageKind.sticker, eventId: r'$sticker'),
      ];

      expect(viewableMedia(messages).map((m) => m.eventId), [r'$sticker']);
    });

    test('a hero tag names both the room and the event', () {
      final tag = mediaHeroTag(media(kind: MessageKind.image));
      expect(tag, contains(roomId));
      expect(tag, contains(r'$one'));
      expect(
        mediaHeroTag(media(kind: MessageKind.image, eventId: r'$two')),
        isNot(tag),
      );
    });
  });

  group('MediaViewer', () {
    late Directory dir;
    late File staged;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('weft_viewer_test');
      staged = File(p.join(dir.path, 'holiday.jpg'))..writeAsBytesSync(kPixel);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> pumpViewer(
      WidgetTester tester, {
      required List<WeftMessage> items,
      int initialIndex = 0,
      MediaFileStore? store,
      MediaExporter? exporter,
      ChatRepository? repository,
      MediaWindows? windows,
      ({String baseUrl, String model})? vision,
      MediaViewerActions? actions,
      TextDirection direction = TextDirection.ltr,
    }) async {
      // A fresh tree each time, so a test that pumps twice gets one viewer.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Off unless a test turns it on: the host running the tests is
            // usually a desktop, and every other test is about the viewer.
            mediaWindowsProvider.overrideWithValue(
              windows ?? MediaWindows(_FakeWindowLauncher(), supported: false),
            ),
            chatRepositoryProvider.overrideWithValue(
              repository ?? StubChatRepository(bytes: kPixel),
            ),
            mediaFileStoreProvider.overrideWithValue(
              store ?? _FakeStore(staged),
            ),
            mediaExporterProvider.overrideWithValue(
              exporter ?? _FakeExporter(),
            ),
            // `video_player` is a method channel; the stub is the whole reason
            // a video page can be built under `flutter test` at all.
            videoSurfaceProvider.overrideWithValue(
              (context, file) => Text('video:${p.basename(file.path)}'),
            ),
            visionEndpointProvider.overrideWithValue(vision),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            builder: (context, child) =>
                Directionality(textDirection: direction, child: child!),
            // Pushed over a page rather than built as the home, so a test can
            // see the viewer step aside.
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => openMediaViewer(
                  context,
                  items: items,
                  initialIndex: initialIndex,
                  windowOwner: 'chat',
                  actions: actions,
                ),
                child: const Text('chat'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('chat'));
      await tester.pump();
      await tester.pump(WeftMotion.normal);
    }

    testWidgets('a desktop opens the item in a window and steps aside', (
      tester,
    ) async {
      final launcher = _FakeWindowLauncher();
      final windows = MediaWindows(launcher, supported: true);
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        windows: windows,
      );

      await tester.tap(find.byTooltip('Open in new window'));
      await tester.pumpAndSettle();

      expect(launcher.opened, hasLength(1));
      final request = launcher.opened.single;
      // The file the viewer already staged, not a copy of it.
      expect(request.path, staged.path);
      expect(request.sender, 'Anna Maven');
      expect(request.fileName, 'holiday.jpg');
      expect(windows.openFor('chat'), {'window-1'});
      expect(find.byType(MediaViewer), findsNothing);
    });

    testWidgets('with Sennit AI, a picture can be described or read', (
      tester,
    ) async {
      final en = lookupAppL10n(const Locale('en'));
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);
      expect(find.byKey(const ValueKey('media-ask-ai')), findsNothing);

      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        vision: (baseUrl: 'https://ai.example/v1', model: 'sennit-vision'),
      );
      await tester.tap(find.byKey(const ValueKey('media-ask-ai')));
      await tester.pumpAndSettle();
      expect(find.text(en.imageAiDescribe), findsOneWidget);
      expect(find.text(en.imageAiReadText), findsOneWidget);
    });

    testWidgets('a video is never offered to the vision model', (tester) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.video)],
        vision: (baseUrl: 'https://ai.example/v1', model: 'sennit-vision'),
      );
      expect(find.byKey(const ValueKey('media-ask-ai')), findsNothing);
    });

    testWidgets('the item on screen can be replied to, reacted to and '
        'forwarded', (tester) async {
      final items = [
        media(kind: MessageKind.image),
        media(kind: MessageKind.video, eventId: r'$two'),
      ];
      final replied = <String>[];
      final reacted = <String>[];
      final forwarded = <String>[];
      await pumpViewer(
        tester,
        items: items,
        initialIndex: 1,
        actions: MediaViewerActions(
          onReply: (m) => replied.add(m.eventId),
          onForward: (m) => forwarded.add(m.eventId),
          onReact: (m) => reacted.add(m.eventId),
        ),
      );
      final en = lookupAppL10n(const Locale('en'));

      await tester.tap(find.byTooltip(en.reactionAdd));
      await tester.tap(find.byTooltip(en.messageActionForward));
      await tester.pump();
      // Both open over the viewer, which stays where it was.
      expect(reacted, [r'$two']);
      expect(forwarded, [r'$two']);
      expect(find.byType(MediaViewer), findsOneWidget);

      // A reply is typed in the composer, so the viewer gets out of the way.
      await tester.tap(find.byTooltip(en.messageActionReply));
      await tester.pumpAndSettle();
      expect(replied, [r'$two']);
      expect(find.byType(MediaViewer), findsNothing);
    });

    testWidgets('with nothing to act in, nor on, the verbs are not offered', (
      tester,
    ) async {
      final en = lookupAppL10n(const Locale('en'));
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);
      expect(find.byTooltip(en.messageActionReply), findsNothing);

      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image).copyWith(redacted: true)],
        actions: MediaViewerActions(onReply: (_) {}),
      );
      expect(find.byTooltip(en.messageActionReply), findsNothing);
    });

    testWidgets('a phone is not offered a window', (tester) async {
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);

      expect(find.byTooltip('Open in new window'), findsNothing);
    });

    testWidgets('a file the viewer can only name is not offered a window', (
      tester,
    ) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.file, body: 'report.zip')],
        windows: MediaWindows(_FakeWindowLauncher(), supported: true),
      );

      expect(find.byTooltip('Open in new window'), findsNothing);
    });

    testWidgets('names the sender and when they sent it', (tester) async {
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);

      expect(find.text('Anna Maven'), findsOneWidget);
      expect(find.textContaining('Mar 4, 2026'), findsOneWidget);
    });

    testWidgets('an own attachment is attributed to you', (tester) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image, isOwn: true)],
      );

      expect(find.text('You'), findsOneWidget);
    });

    // The same rule the bubble uses, read the same way round: a filename body is
    // not a caption and must not be printed over the picture.
    testWidgets('shows a caption but not a filename', (tester) async {
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);
      expect(find.text('holiday.jpg'), findsNothing);

      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image, body: 'from the beach')],
      );
      expect(find.text('from the beach'), findsOneWidget);
    });

    testWidgets('an image can be pinched and panned', (tester) async {
      await pumpViewer(tester, items: [media(kind: MessageKind.image)]);
      await tester.pump();

      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(viewer.maxScale, greaterThan(1));
      expect(find.byType(Hero), findsWidgets);
    });

    testWidgets('a video plays inline once its bytes are down', (tester) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.video, body: 'clip.mp4')],
      );
      await tester.pump();

      expect(find.text('video:holiday.jpg'), findsOneWidget);
    });

    // The viewer is also where Save and Share live for a file, so it opens for
    // one — it just does not pretend to render it. (A PDF is the exception:
    // it gets a reader, so this placeholder is for everything else.)
    testWidgets('a file shows its name and size instead of a picture', (
      tester,
    ) async {
      await pumpViewer(
        tester,
        items: [
          media(kind: MessageKind.file, body: 'report.zip', sizeBytes: 96000),
        ],
      );

      expect(find.text('report.zip'), findsOneWidget);
      expect(find.text('94 kB'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsNothing);
    });

    testWidgets('a PDF waits for its bytes instead of showing the '
        'placeholder', (tester) async {
      await pumpViewer(
        tester,
        items: [
          media(kind: MessageKind.file, body: 'report.pdf', sizeBytes: 96000),
        ],
      );

      // The file never stages in a test, so the reader sits at its loading
      // (or, depending on how the fake store failed, its error) state — the
      // point is that the name-and-size placeholder is gone.
      expect(find.text('report.pdf'), findsNothing);
      expect(find.text('94 kB'), findsNothing);
    });

    testWidgets('saving offers the name the file should have', (tester) async {
      final exporter = _FakeExporter();
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        exporter: exporter,
      );

      await tester.tap(find.byTooltip('Save'));
      await tester.pump();

      expect(exporter.suggestedName, 'holiday.jpg');
      // Sniffed from the staged bytes rather than trusted from the name: the
      // fixture is a PNG whatever the event called it.
      expect(exporter.savedMimeType, 'image/png');
      await tester.pump();
      expect(find.textContaining('Saved to'), findsOneWidget);
    });

    testWidgets('sharing announces what the file actually is', (tester) async {
      final exporter = _FakeExporter();
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        exporter: exporter,
      );

      await tester.tap(find.byTooltip('Share'));
      await tester.pump();

      expect(exporter.shares, 1);
      expect(exporter.sharedMimeType, 'image/png');
      // Anchors the popover on iPad and macOS; the whole-screen rect puts it in
      // the middle of the screen pointing at nothing.
      expect(exporter.sharedOrigin, isNotNull);
    });

    // A Save button that throws when tapped is worse than no Save button.
    testWidgets('a platform with no save dialog is not offered one', (
      tester,
    ) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        exporter: _FakeExporter(canSave: false),
      );

      expect(find.byTooltip('Save'), findsNothing);
      expect(find.byTooltip('Share'), findsOneWidget);
    });

    testWidgets('a cancelled save dialog reports nothing', (tester) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        exporter: _FakeExporter(savedPath: null),
      );

      await tester.tap(find.byTooltip('Save'));
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('Saved to'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The failure belongs on the page it happened on: a toast over a black
    // screen leaves nothing behind explaining why the screen is black.
    testWidgets('an attachment that cannot be fetched says so in place, in '
        'the words of the app and not of the error', (tester) async {
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        store: _FakeStore(null, failure: 'This attachment is gone.'),
        repository: StubChatRepository(),
      );
      await tester.pump();

      expect(
        find.text('This attachment could not be downloaded.'),
        findsOneWidget,
      );
      expect(find.text('This attachment is gone.'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('swiping moves to the next item and its header', (
      tester,
    ) async {
      await pumpViewer(
        tester,
        items: [
          media(kind: MessageKind.image, eventId: r'$a'),
          media(
            kind: MessageKind.image,
            eventId: r'$b',
            body: 'the next morning',
          ),
        ],
      );
      await tester.pump();

      expect(find.text('the next morning'), findsNothing);
      await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();

      expect(find.text('the next morning'), findsOneWidget);
    });

    group('swipe to close', () {
      final photo = media(
        kind: MessageKind.image,
        eventId: r'$a',
        body: 'the first day',
      );

      Offset pictureAt(WidgetTester tester) =>
          tester.getCenter(find.byType(InteractiveViewer).first);

      /// One finger straight up or down, a few pixels at a time, held still
      /// before it lifts — so it is the distance that decides, not a flick.
      Future<void> swipe(WidgetTester tester, double dy) async {
        final finger = await tester.startGesture(
          tester.getCenter(find.byType(PageView)),
        );
        final steps = (dy.abs() / 10).ceil();
        for (var i = 0; i < steps; i++) {
          await finger.moveBy(Offset(0, dy / steps));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 300));
        await finger.up();
        await tester.pumpAndSettle();
      }

      testWidgets('swiping a photo down closes the viewer', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();
        expect(find.byType(MediaViewer), findsOneWidget);

        await swipe(tester, 250);

        expect(find.byType(MediaViewer), findsNothing);
        expect(find.text('chat'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('swiping it up closes it too', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();

        await swipe(tester, -250);

        expect(find.byType(MediaViewer), findsNothing);
      });

      testWidgets('the photo follows the finger and the bars fade', (
        tester,
      ) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();
        final rest = pictureAt(tester);

        final finger = await tester.startGesture(
          tester.getCenter(find.byType(PageView)),
        );
        for (var i = 0; i < 12; i++) {
          await finger.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(pictureAt(tester).dy, greaterThan(rest.dy + 40));
        final bars = tester.widgetList<Opacity>(
          find.ancestor(
            of: find.text('the first day'),
            matching: find.byType(Opacity),
          ),
        );
        expect(bars.first.opacity, lessThan(1));

        await finger.up();
        await tester.pumpAndSettle();
      });

      testWidgets('a short swipe springs back and stays open', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();
        final rest = pictureAt(tester);

        await swipe(tester, 60);

        expect(find.byType(MediaViewer), findsOneWidget);
        expect(pictureAt(tester), rest);
      });

      testWidgets('a short flick closes it', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();

        // Short of the distance that closes it on its own; the speed does.
        await tester.flingFrom(
          tester.getCenter(find.byType(PageView)),
          const Offset(0, 70),
          1500,
        );
        await tester.pumpAndSettle();

        expect(find.byType(MediaViewer), findsNothing);
      });

      testWidgets('a zoomed photo pans instead of closing', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();
        final picture = find.byType(InteractiveViewer).first;
        await tester.tap(picture);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(picture);
        await tester.pumpAndSettle();

        await swipe(tester, 250);

        expect(find.byType(MediaViewer), findsOneWidget);
      });

      testWidgets('pinching up and down does not close it', (tester) async {
        await pumpViewer(tester, items: [photo]);
        await tester.pump();
        final centre = tester.getCenter(find.byType(PageView));
        final a = await tester.startGesture(centre - const Offset(0, 50));
        final b = await tester.startGesture(centre + const Offset(0, 50));
        for (var i = 0; i < 15; i++) {
          await a.moveBy(const Offset(0, -10));
          await b.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await a.up();
        await b.up();
        await tester.pumpAndSettle();

        expect(find.byType(MediaViewer), findsOneWidget);
      });

      testWidgets('a sideways swipe still turns the page', (tester) async {
        await pumpViewer(
          tester,
          items: [
            photo,
            media(
              kind: MessageKind.image,
              eventId: r'$b',
              body: 'the next morning',
            ),
          ],
        );
        await tester.pump();

        await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
        await tester.pumpAndSettle();

        expect(find.byType(MediaViewer), findsOneWidget);
        expect(find.text('the next morning'), findsOneWidget);
      });
    });

    group('zoomed in', () {
      final album = [
        media(kind: MessageKind.image, eventId: r'$a', body: 'the first day'),
        media(
          kind: MessageKind.image,
          eventId: r'$b',
          body: 'the next morning',
        ),
      ];

      double scale(WidgetTester tester) => tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
          .transformationController!
          .value
          .getMaxScaleOnAxis();

      Future<void> doubleTap(WidgetTester tester) async {
        final picture = find.byType(InteractiveViewer).first;
        await tester.tap(picture);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(picture);
        await tester.pumpAndSettle();
      }

      /// One finger, a few pixels at a time the way a hand moves. One big step
      /// would let the picture claim the drag before the gallery could, which
      /// is not the race a real swipe runs.
      Future<void> drag(WidgetTester tester, double dx) async {
        final finger = await tester.startGesture(
          tester.getCenter(find.byType(PageView)),
        );
        final steps = (dx.abs() / 10).ceil();
        for (var i = 0; i < steps; i++) {
          await finger.moveBy(Offset(dx / steps, 0));
          await tester.pump(const Duration(milliseconds: 8));
        }
        await finger.up();
        await tester.pumpAndSettle();
      }

      /// Two fingers from [from] apart to [to] apart, about the centre.
      Future<void> pinch(WidgetTester tester, double from, double to) async {
        final centre = tester.getCenter(find.byType(PageView));
        final a = await tester.startGesture(centre - Offset(from / 2, 0));
        final b = await tester.startGesture(centre + Offset(from / 2, 0));
        for (var i = 1; i <= 10; i++) {
          final step = (to - from) / 20;
          await a.moveBy(Offset(-step, 0));
          await b.moveBy(Offset(step, 0));
          await tester.pump();
        }
        await a.up();
        await b.up();
        await tester.pumpAndSettle();
      }

      testWidgets('a drag pans the picture instead of turning the page', (
        tester,
      ) async {
        await pumpViewer(tester, items: album);
        await tester.pump();

        await doubleTap(tester);
        expect(scale(tester), greaterThan(1));

        // Past the halfway mark, which would turn an unzoomed page.
        await drag(tester, -500);

        expect(find.text('the first day'), findsOneWidget);
        expect(find.text('the next morning'), findsNothing);
        expect(scale(tester), greaterThan(1));
      });

      testWidgets('dragging on past the edge turns the page', (tester) async {
        await pumpViewer(tester, items: album);
        await tester.pump();
        await doubleTap(tester);

        // Far further than the zoomed picture has left to give.
        await drag(tester, -1500);

        expect(find.text('the next morning'), findsOneWidget);
        // The new page opens at fit, and pages again.
        expect(scale(tester), 1);
        await tester.fling(find.byType(PageView), const Offset(400, 0), 1000);
        await tester.pumpAndSettle();
        expect(find.text('the first day'), findsOneWidget);
      });

      testWidgets('in a right-to-left gallery the edge runs the other way', (
        tester,
      ) async {
        await pumpViewer(tester, items: album, direction: TextDirection.rtl);
        await tester.pump();
        await doubleTap(tester);

        await drag(tester, 1500);

        expect(find.text('the next morning'), findsOneWidget);
      });

      testWidgets('a second double tap goes back to fit, and swiping pages', (
        tester,
      ) async {
        await pumpViewer(tester, items: album);
        await tester.pump();
        await doubleTap(tester);
        await doubleTap(tester);
        expect(scale(tester), 1);

        await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
        await tester.pumpAndSettle();
        expect(find.text('the next morning'), findsOneWidget);
      });

      testWidgets('pinching back to fit lets swiping page again', (
        tester,
      ) async {
        await pumpViewer(tester, items: album);
        await tester.pump();

        await pinch(tester, 100, 400);
        expect(scale(tester), greaterThan(1));
        await drag(tester, -200);
        expect(find.text('the first day'), findsOneWidget);

        await pinch(tester, 400, 50);
        expect(scale(tester), 1);
        await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
        await tester.pumpAndSettle();
        expect(find.text('the next morning'), findsOneWidget);
      });
    });

    testWidgets('a swipe says where in the gallery it landed', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpViewer(
        tester,
        items: [
          media(kind: MessageKind.image, eventId: r'$a'),
          media(
            kind: MessageKind.image,
            eventId: r'$b',
            body: 'the next morning',
          ),
        ],
      );
      await tester.pump();
      final announced = watchAnnouncements(tester);

      await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();

      // A swipe replaces the whole screen and said nothing at all. Position
      // first: "2 of 2" is the fact a swipe is asking about.
      expect(announced, hasLength(1));
      expect(announced.single, startsWith('2 of 2'));
      expect(announced.single, contains('the next morning'));
      handle.dispose();
    });

    testWidgets('the picture itself says what it is and whose it is', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image, body: 'on the beach')],
      );
      await tester.pump();

      // A full-screen photo with no label is a black screen with nothing on
      // it, and the caption was a separate node floating over the top of it —
      // so it is said as part of the picture and drawn as one node, not two.
      expect(
        labelsIn(tester),
        contains('Photo, from Anna Maven, on the beach'),
      );
      handle.dispose();
    });

    // Eighty photos in a conversation must not become eighty downloads the
    // moment the viewer opens.
    testWidgets('only the page being looked at is fetched', (tester) async {
      final store = _FakeStore(staged);
      await pumpViewer(
        tester,
        items: [
          media(kind: MessageKind.image, eventId: r'$a'),
          media(kind: MessageKind.image, eventId: r'$b'),
          media(kind: MessageKind.image, eventId: r'$c'),
        ],
        store: store,
      );
      await tester.pump();

      expect(store.calls, 1);
    });

    // Save on a 200 MB video is exactly the case where the file is still
    // coming down when the button is reached for; giving up there would make
    // the action fail on the only file slow enough to need it.
    testWidgets('saving waits for a fetch already in flight', (tester) async {
      final gate = Completer<void>();
      final store = _FakeStore(staged, gate: gate.future);
      final exporter = _FakeExporter();

      await pumpViewer(
        tester,
        items: [media(kind: MessageKind.image)],
        store: store,
        exporter: exporter,
      );

      await tester.tap(find.byTooltip('Save'));
      await tester.pump();
      expect(exporter.suggestedName, isNull, reason: 'nothing to save yet');
      expect(store.calls, 1, reason: 'the tap must not start a second fetch');

      gate.complete();
      await tester.pumpAndSettle();
      expect(exporter.suggestedName, 'holiday.jpg');
    });
  });

  // The join between the two halves: the bubble publishes a hero tag and a tap,
  // and the viewer is what they lead to. Tested through a real thread rather
  // than by constructing the viewer directly, because what breaks silently here
  // is the wiring — a bubble whose `onOpen` is still null opens nothing, and
  // every unit test above would still pass.
  group('from the thread', () {
    const chatId = '!design_room:example.org';

    /// A JPEG header over the thumbnail threshold, so the demo plan is an
    /// `m.image` and the message it appends renders as a picture.
    AttachmentSource photo() => AttachmentSource(
      filename: 'holiday.jpg',
      sizeBytes: 96000,
      header: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xE0]),
    );

    testWidgets('tapping a photo opens it full screen', (tester) async {
      final dir = Directory.systemTemp.createTempSync('weft_thread_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final staged = File(p.join(dir.path, 'holiday.jpg'))
        ..writeAsBytesSync(kPixel);

      final repository = StubChatRepository(bytes: kPixel);
      addTearDown(repository.dispose);

      Widget app(Widget home) => ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          mediaFileStoreProvider.overrideWithValue(_FakeStore(staged)),
          mediaExporterProvider.overrideWithValue(_FakeExporter()),
          videoSurfaceProvider.overrideWithValue(
            (context, file) => const SizedBox.shrink(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: home,
        ),
      );

      // Sent before the thread is opened, and deliberately: demo mode's
      // timeline is read once when the chat opens, so a photo enqueued after
      // that is in the upload list rather than in the history. What is being
      // tested here is the settled bubble, not the progress one.
      await tester.pumpWidget(app(const SizedBox.shrink()));
      unawaited(repository.sendAttachment(chatId, photo()));
      await tester.pumpAndSettle();

      await tester.pumpWidget(app(const ChatView(chatId: chatId)));
      await tester.pumpAndSettle();

      expect(find.byType(MediaAttachment), findsOneWidget);
      await tester.tap(find.byType(MediaAttachment));
      await tester.pumpAndSettle();

      expect(find.byType(MediaViewer), findsOneWidget);
      expect(find.text('You'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Answers [attachmentBytes] through a callback so a test can assert *how* it
/// was asked, not only that it was.
class _RecordingBytesRepository extends DemoChatRepository {
  _RecordingBytesRepository(this.onBytes);

  final Uint8List? Function(bool thumbnail) onBytes;

  @override
  Future<AttachmentLocation?> attachmentLocation(
    String roomId,
    String eventId,
  ) async => null;

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async => onBytes(thumbnail);
}
