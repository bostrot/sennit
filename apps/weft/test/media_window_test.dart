// A photo, video or PDF in a desktop window of its own, beside the chat: what
// the window is handed, which windows a chat closes when it goes, and the
// window's own viewer.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/media_viewer.dart';
import 'package:weft/features/chat/media_window.dart';
import 'package:weft/features/chat/message_actions_sheet.dart';
import 'package:weft/services/attachments/media_exporter.dart';
import 'package:weft/services/attachments/media_windows.dart';
import 'package:weft/services/attachments/video_surface.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';

/// Hands out ids and remembers what it opened and closed.
class FakeMediaWindowLauncher implements MediaWindowLauncher {
  final List<MediaWindowRequest> opened = [];
  final List<String> closed = [];

  @override
  Future<String> open(MediaWindowRequest request) async {
    opened.add(request);
    return 'window-${opened.length}';
  }

  @override
  Future<void> close(String id) async => closed.add(id);
}

class _FakeExporter implements MediaExporter {
  String? suggestedName;

  @override
  bool get canSave => true;

  @override
  Future<String?> save(
    File file, {
    required String suggestedName,
    String? mimeType,
  }) async {
    this.suggestedName = suggestedName;
    return '/tmp/out.png';
  }

  @override
  Future<void> share(
    File file, {
    String? mimeType,
    String? text,
    Rect? origin,
  }) async {}
}

WeftMessage _media({
  MessageKind kind = MessageKind.image,
  String body = 'holiday.jpg',
  String? mimeType,
  bool redacted = false,
}) => WeftMessage(
  eventId: r'$one',
  roomId: '!room:example.org',
  network: ChatNetwork.matrix,
  senderId: '@anna:example.org',
  senderName: 'Anna Maven',
  timestamp: DateTime(2026, 3, 4, 9, 30),
  kind: kind,
  isOwn: false,
  body: body,
  attachmentUrl: 'mxc://example.org/abc',
  mediaMimeType: mimeType,
  redacted: redacted,
);

void main() {
  final request = MediaWindowRequest(
    path: '/cache/media/one/holiday.jpg',
    kind: MessageKind.image,
    fileName: 'holiday.jpg',
    sender: 'Anna Maven',
    timestamp: DateTime(2026, 3, 4, 9, 30),
    mimeType: 'image/png',
    caption: 'from the beach',
  );

  group('MediaWindowRequest', () {
    test('survives the trip through a launch argument', () {
      final back = MediaWindowRequest.decode(request.encode());

      expect(back.path, request.path);
      expect(back.kind, MessageKind.image);
      expect(back.fileName, 'holiday.jpg');
      expect(back.sender, 'Anna Maven');
      expect(back.timestamp, request.timestamp);
      expect(back.mimeType, 'image/png');
      expect(back.caption, 'from the beach');
    });

    // The window is handed where the cache already holds the file, never the
    // bytes: a decrypted attachment must not be copied anywhere new.
    test('carries a path and no bytes', () {
      expect(request.encode().length, lessThan(512));
    });

    test('knows a PDF by its sniffed type', () {
      final pdf = MediaWindowRequest.decode(
        request.encode().replaceAll('image/png', 'application/pdf'),
      );
      expect(pdf.isPdf, isTrue);
      expect(request.isPdf, isFalse);
    });
  });

  group('MediaWindows', () {
    test(
      'closing a chat closes the windows it opened, and only those',
      () async {
        final launcher = FakeMediaWindowLauncher();
        final windows = MediaWindows(launcher, supported: true);
        final chat = Object();
        final otherChat = Object();

        await windows.open(request, owner: chat);
        await windows.open(request, owner: chat);
        await windows.open(request, owner: otherChat);
        expect(windows.openFor(chat), {'window-1', 'window-2'});

        await windows.closeFor(chat);

        expect(launcher.closed, unorderedEquals(['window-1', 'window-2']));
        expect(windows.openFor(chat), isEmpty);
        expect(windows.openFor(otherChat), {'window-3'});
      },
    );

    test('a chat with no windows closes nothing', () async {
      final launcher = FakeMediaWindowLauncher();
      await MediaWindows(launcher, supported: true).closeFor(Object());
      expect(launcher.closed, isEmpty);
    });

    test('is offered only on a desktop', () {
      expect(
        mediaWindowsSupported,
        Platform.isMacOS || Platform.isWindows || Platform.isLinux,
      );
    });
  });

  group('opensInWindow', () {
    test('takes what the viewer can draw', () {
      expect(opensInWindow(_media()), isTrue);
      expect(opensInWindow(_media(kind: MessageKind.video)), isTrue);
      expect(
        opensInWindow(_media(kind: MessageKind.file, body: 'report.pdf')),
        isTrue,
      );
      expect(
        opensInWindow(
          _media(
            kind: MessageKind.file,
            body: 'Forwarded',
            mimeType: 'application/pdf',
          ),
        ),
        isTrue,
      );
    });

    test('leaves out what it can only name', () {
      expect(
        opensInWindow(_media(kind: MessageKind.file, body: 'report.zip')),
        isFalse,
      );
      expect(
        opensInWindow(_media(kind: MessageKind.audio, body: 'song.mp3')),
        isFalse,
      );
      expect(opensInWindow(_media(redacted: true)), isFalse);
    });
  });

  group('MediaWindowViewer', () {
    late Directory dir;
    late MediaWindowRequest staged;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('weft_media_window_test');
      final file = File(p.join(dir.path, 'holiday.png'))
        ..writeAsBytesSync(kPixel);
      staged = MediaWindowRequest.decode(
        request.encode().replaceAll(request.path, file.path),
      );
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<int Function()> pumpWindow(
      WidgetTester tester, {
      MediaWindowRequest? shown,
      MediaExporter? exporter,
    }) async {
      var closes = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mediaExporterProvider.overrideWithValue(
              exporter ?? _FakeExporter(),
            ),
            videoSurfaceProvider.overrideWithValue(
              (context, file) => Text('video:${p.basename(file.path)}'),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: MediaWindowViewer(
              request: shown ?? staged,
              onClose: () async => closes++,
            ),
          ),
        ),
      );
      await tester.pump();
      return () => closes;
    }

    testWidgets('shows who sent it, the caption, and a zoomable picture', (
      tester,
    ) async {
      await pumpWindow(tester);

      expect(find.text('Anna Maven'), findsOneWidget);
      expect(find.textContaining('Mar 4, 2026'), findsOneWidget);
      expect(find.text('from the beach'), findsOneWidget);
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .maxScale,
        greaterThan(1),
      );
    });

    testWidgets('plays a video', (tester) async {
      await pumpWindow(
        tester,
        shown: MediaWindowRequest.decode(
          staged.encode().replaceAll('"image"', '"video"'),
        ),
      );

      expect(find.text('video:holiday.png'), findsOneWidget);
    });

    testWidgets('saves under the name the file should have', (tester) async {
      final exporter = _FakeExporter();
      await pumpWindow(tester, exporter: exporter);

      await tester.tap(find.byTooltip('Save'));
      await tester.pump();

      expect(exporter.suggestedName, 'holiday.jpg');
      expect(find.textContaining('Saved to'), findsOneWidget);
    });

    testWidgets('closes from its button and from Escape', (tester) async {
      final closes = await pumpWindow(tester);

      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      expect(closes(), 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closes(), 2);
    });
  });

  group('the message menu', () {
    Future<MessageActionChoice?> choose(
      WidgetTester tester, {
      required bool canOpenInWindow,
    }) async {
      MessageActionChoice? choice;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => choice = await showMessageActionsSheet(
                  context,
                  message: _media(),
                  canOpenInWindow: canOpenInWindow,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final row = find.text('Open in new window');
      if (row.evaluate().isEmpty) return null;
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('offers a new window on a desktop', (tester) async {
      final choice = await choose(tester, canOpenInWindow: true);
      expect(choice?.action, MessageAction.openInWindow);
    });

    testWidgets('offers nothing of the kind elsewhere', (tester) async {
      expect(await choose(tester, canOpenInWindow: false), isNull);
    });
  });

  group('a chat', () {
    testWidgets('closes the windows it opened when it closes', (tester) async {
      final demo = DemoChatRepository(uploadTick: Duration.zero);
      addTearDown(demo.dispose);
      final launcher = FakeMediaWindowLauncher();
      final windows = MediaWindows(launcher, supported: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(demo),
            mediaWindowsProvider.overrideWithValue(windows),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: const ChatView(chatId: 'merged:anna'),
          ),
        ),
      );
      await tester.pump();

      // What "Open in new window" in this chat's menu or viewer does.
      final chat = tester.state(find.byType(ChatView));
      await windows.open(request, owner: chat);
      await windows.open(request);
      expect(launcher.closed, isEmpty);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      // Its own window, and not the one nothing in particular opened.
      expect(launcher.closed, ['window-1']);
    });
  });
}
