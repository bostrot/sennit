import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
import 'package:weft/services/attachments/media_exporter.dart';
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/models/model_transport.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// A staging store whose download the test drives by hand.
class _ManualStore implements MediaFileStore {
  _ManualStore({this.alreadyStaged});

  /// What [staged] answers: a file opened before this bubble was built.
  final File? alreadyStaged;

  final file = File('staged/report.pdf');
  Completer<File>? pending;
  void Function(int received)? onBytes;
  Future<bool> Function()? shouldContinue;
  int calls = 0;
  bool? viaRepository;

  @override
  Future<File> stage(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool viaRepository = false,
  }) {
    final staged = alreadyStaged;
    if (staged != null) return Future.value(staged);
    calls++;
    this.onBytes = onBytes;
    this.shouldContinue = shouldContinue;
    this.viaRepository = viaRepository;
    return (pending = Completer<File>()).future;
  }

  void finish() => pending!.complete(file);

  @override
  Future<File?> staged(WeftMessage message) async => alreadyStaged;

  @override
  Future<File>? staging(String eventId) => null;

  @override
  Future<void> purge(String eventId) async {}

  @override
  void dispose() {}
}

class _Exporter implements MediaExporter {
  _Exporter({this.failure});

  /// Thrown from [save] instead of saving, when set.
  final Object? failure;

  String? suggestedName;
  String? mimeType;

  @override
  bool get canSave => true;

  @override
  Future<String?> save(
    File file, {
    required String suggestedName,
    String? mimeType,
  }) async {
    this.suggestedName = suggestedName;
    this.mimeType = mimeType;
    final failure = this.failure;
    if (failure != null) throw failure;
    return '/Downloads/$suggestedName';
  }

  @override
  Future<void> share(
    File file, {
    String? mimeType,
    String? text,
    Rect? origin,
  }) async {}
}

void main() {
  WeftMessage file({
    String body = 'report.pdf',
    int? sizeBytes = 2 * 1024 * 1024,
    String? mimeType,
  }) => WeftMessage(
    eventId: '\$file',
    roomId: '!room:example.org',
    network: ChatNetwork.matrix,
    senderId: '@anna:example.org',
    senderName: 'Anna',
    timestamp: DateTime(2026, 3, 4, 9, 30),
    kind: MessageKind.file,
    isOwn: false,
    body: body,
    attachmentUrl: 'mxc://example.org/file',
    mediaSizeBytes: sizeBytes,
    mediaMimeType: mimeType,
  );

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    required MediaFileStore store,
    bool autoDownload = false,
    MediaExporter? exporter,
    double width = 400,
  }) async {
    final overrides = <Override>[
      chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
      mediaFileStoreProvider.overrideWithValue(store),
      mediaAutoDownloadProvider.overrideWithValue(autoDownload),
      if (exporter != null) mediaExporterProvider.overrideWithValue(exporter),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Scaffold(
            body: Center(
              child: SizedBox(width: width, child: child),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  group('file families', () {
    test('each family is told by its extension', () {
      expect(fileFamilyOf('Report.PDF'), FileFamily.pdf);
      expect(fileFamilyOf('notes.docx'), FileFamily.document);
      expect(fileFamilyOf('budget.xlsx'), FileFamily.spreadsheet);
      expect(fileFamilyOf('photos.zip'), FileFamily.archive);
      expect(fileFamilyOf('song.mp3'), FileFamily.audio);
      expect(fileFamilyOf('main.dart'), FileFamily.code);
      expect(fileFamilyOf('mystery.bin'), FileFamily.generic);
    });

    test('a name without a known extension falls back to the mime type', () {
      expect(fileFamilyOf('voice', mimeType: 'audio/ogg'), FileFamily.audio);
      expect(fileFamilyOf('scan', mimeType: 'application/pdf'), FileFamily.pdf);
      expect(
        fileFamilyOf('bundle', mimeType: 'application/x-7z-compressed'),
        FileFamily.archive,
      );
      expect(fileFamilyOf('blob'), FileFamily.generic);
    });
  });

  group('middle ellipsis', () {
    const style = TextStyle(fontSize: 10);

    test('a name that fits is left alone', () {
      expect(middleEllipsis('a.pdf', maxWidth: 500, style: style), 'a.pdf');
    });

    test('a long name keeps its start and its extension', () {
      const name = 'Quarterly_financial_report_final_version_2026.pdf';
      final short = middleEllipsis(name, maxWidth: 150, style: style);
      expect(short, contains('…'));
      expect(short, startsWith('Quart'));
      expect(short, endsWith('.pdf'));
      expect(short.length, lessThan(name.length));
    });
  });

  group('file bubble', () {
    testWidgets('an audio file sent as a file gets the audio glyph', (
      tester,
    ) async {
      await pump(
        tester,
        AttachmentBubble(message: file(body: 'interview.m4a'), own: false),
        store: _ManualStore(),
      );
      expect(find.byIcon(Icons.audio_file_rounded), findsOneWidget);
    });

    testWidgets('a long name is shortened in the middle, not at the end', (
      tester,
    ) async {
      const name = 'Quarterly_financial_report_final_version_2026_signed.pdf';
      await pump(
        tester,
        AttachmentBubble(message: file(body: name), own: false),
        store: _ManualStore(),
        width: 220,
      );
      final shown = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .firstWhere((t) => t.contains('…'));
      expect(shown, endsWith('.pdf'));
      expect(shown, startsWith('Q'));
    });

    testWidgets('without a viewer to open in, it offers no download', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false),
        store: store,
      );
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      expect(store.calls, 0);
    });

    testWidgets('download, progress, then open on tap', (tester) async {
      final store = _ManualStore();
      var opened = 0;
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () => opened++),
        store: store,
      );

      expect(find.byTooltip('Download report.pdf'), findsOneWidget);
      expect(store.calls, 0, reason: 'nothing downloads before a tap');

      await tester.tap(find.text('report.pdf'));
      await tester.pump();
      expect(store.calls, 1);
      expect(store.viaRepository, isFalse);
      expect(opened, 0, reason: 'a tap on a remote file downloads it');
      expect(find.byTooltip('Stop downloading report.pdf'), findsOneWidget);

      store.onBytes!(1024 * 1024);
      await tester.pump();
      expect(find.text('50% of 2.0 MB'), findsOneWidget);
      final ring = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(ring.value, closeTo(0.5, 0.01));

      store.finish();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Save report.pdf'), findsOneWidget);
      expect(find.text('2.0 MB'), findsOneWidget);

      await tester.tap(find.text('report.pdf'));
      expect(opened, 1);
    });

    testWidgets('stopping a download goes back to the download button', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: store,
      );
      await tester.tap(find.byTooltip('Download report.pdf'));
      await tester.pump();

      await tester.tap(find.byTooltip('Stop downloading report.pdf'));
      await tester.pump();
      expect(await store.shouldContinue!(), isFalse);
      expect(find.byTooltip('Download report.pdf'), findsOneWidget);

      // The transport notices between chunks and gives up.
      store.pending!.completeError(const DownloadCancelled());
      await tester.pumpAndSettle();
      expect(find.byTooltip('Download report.pdf'), findsOneWidget);
    });

    testWidgets('a failed download says so and tries again on tap', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: store,
      );
      await tester.tap(find.text('report.pdf'));
      await tester.pump();
      store.pending!.completeError(const DownloadFailure('offline'));
      await tester.pumpAndSettle();

      expect(find.text('Download failed'), findsOneWidget);
      store.pending = null;
      store.calls = 0;
      await tester.tap(find.text('report.pdf'));
      await tester.pump();
      expect(store.calls, 1);
    });

    testWidgets('a file already on the device opens and saves at once', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('file_bubble');
      addTearDown(() => dir.deleteSync(recursive: true));
      final staged = File('${dir.path}/report.pdf')
        ..writeAsBytesSync('%PDF-1.4\n'.codeUnits);
      final store = _ManualStore(alreadyStaged: staged);
      final exporter = _Exporter();
      var opened = 0;
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () => opened++),
        store: store,
        exporter: exporter,
      );

      expect(find.byTooltip('Download report.pdf'), findsNothing);
      await tester.tap(find.text('report.pdf'));
      expect(opened, 1);

      await tester.tap(find.byTooltip('Save report.pdf'));
      await tester.pumpAndSettle();
      expect(exporter.suggestedName, 'report.pdf');
      expect(exporter.mimeType, 'application/pdf');
      expect(find.text('Saved to /Downloads/report.pdf'), findsOneWidget);
    });

    // A received file is saved from its bubble on every platform; when that
    // fails the toast says why, not just that it did.
    for (final (failure, text) in [
      (
        const MediaSaveException(SaveFailure.noSpace, 'no_space'),
        'Could not save this file: the device is out of storage.',
      ),
      (
        const MediaSaveException(SaveFailure.storage, 'write_failed'),
        'Could not save this file: storage would not accept it.',
      ),
      (UnimplementedError(), 'Could not save this file.'),
    ]) {
      testWidgets('a save that fails with $failure says why', (tester) async {
        final dir = Directory.systemTemp.createTempSync('file_bubble');
        addTearDown(() => dir.deleteSync(recursive: true));
        final staged = File('${dir.path}/report.pdf')
          ..writeAsBytesSync('%PDF-1.4\n'.codeUnits);
        await pump(
          tester,
          AttachmentBubble(message: file(), own: false, onOpen: () {}),
          store: _ManualStore(alreadyStaged: staged),
          exporter: _Exporter(failure: failure),
        );

        await tester.tap(find.byTooltip('Save report.pdf'));
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget);
      });
    }

    testWidgets('automatic download fetches a small file by itself', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: store,
        autoDownload: true,
      );
      await tester.pump();
      expect(store.calls, 1);
      expect(
        store.viaRepository,
        isTrue,
        reason: 'no system notification for a document scrolled past',
      );
    });

    testWidgets('a failed automatic download falls back quietly', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: store,
        autoDownload: true,
      );
      await tester.pump();
      store.pending!.completeError(const DownloadFailure('offline'));
      await tester.pumpAndSettle();
      expect(find.text('Download failed'), findsNothing);
      expect(find.byTooltip('Download report.pdf'), findsOneWidget);
    });

    testWidgets('automatic download leaves a big or unsized file alone', (
      tester,
    ) async {
      final big = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(
          message: file(sizeBytes: 200 * 1000 * 1000),
          own: false,
          onOpen: () {},
        ),
        store: big,
        autoDownload: true,
      );
      await tester.pump();
      expect(big.calls, 0);

      final unsized = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(
          key: const ValueKey('unsized'),
          message: file(sizeBytes: null),
          own: false,
          onOpen: () {},
        ),
        store: unsized,
        autoDownload: true,
      );
      await tester.pump();
      expect(unsized.calls, 0);
    });

    testWidgets('with automatic download off, nothing is fetched', (
      tester,
    ) async {
      final store = _ManualStore();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: store,
      );
      await tester.pump();
      expect(store.calls, 0);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    });

    testWidgets('the state is said with the name', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(
        tester,
        AttachmentBubble(message: file(), own: false, onOpen: () {}),
        store: _ManualStore(),
      );
      expect(
        find.bySemanticsLabel(RegExp('PDF.*report.pdf.*not downloaded')),
        findsOneWidget,
      );
      handle.dispose();
    });
  });
}
