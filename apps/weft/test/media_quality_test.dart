import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/media_sender.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/attachment_preview_sheet.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/app/stores.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';
import 'support/media_fixtures.dart';

/// The quality button on the preview, the way out of a limit, and the setting
/// behind both.
void main() {
  Future<
    ({
      MediaRepository repository,
      List<AttachmentSource> Function() current,
      ConfirmedAttachments? Function() result,
    })
  >
  open(
    WidgetTester tester, {
    List<AttachmentSource>? sources,
    MediaRepository? using,
    WeftStores? stores,
  }) async {
    final repository = using ?? MediaRepository();
    addTearDown(repository.dispose);
    final chat = (await repository.watchChats().first).first;
    var current = sources ?? pickedMedia;
    ConfirmedAttachments? result;
    await pumpWeft(
      tester,
      const Scaffold(body: SizedBox.expand()),
      size: const Size(420, 860),
      repository: repository,
      stores: stores,
      fileReader: (source) async => kPhoto,
    );
    unawaited(
      showAttachmentPreviewSheet(
        tester.element(find.byType(Scaffold)),
        chat: chat,
        sources: current,
        onPickNetwork: (_) {},
        onSourcesChanged: (before, after) {
          expect(before, hasLength(after.length));
          current = [
            for (final source in current)
              before.contains(source) ? after[before.indexOf(source)] : source,
          ];
        },
      ).then((value) => result = value),
    );
    await tester.pumpAndSettle();
    return (
      repository: repository,
      current: () => current,
      result: () => result,
    );
  }

  Future<void> pick(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const ValueKey('media-quality')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('every file shows its size before and after', (tester) async {
    await open(tester);

    expect(find.text('1.0 MB instead of 4.0 MB'), findsOneWidget);
    // A video's size is a guess until it is made.
    expect(find.text('about 30 MB instead of 120 MB'), findsOneWidget);
    // A document stays what it is.
    expect(find.text('2.3 MB'), findsOneWidget);
    expect(find.text('Standard'), findsOneWidget);
  });

  testWidgets('another quality is for this message only', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final sheet = await open(tester, stores: stores);

    await pick(tester, 'Smaller');

    expect(find.text('205 kB instead of 4.0 MB'), findsOneWidget);
    expect(sheet.current().map((s) => s.quality), [
      MediaQuality.smaller,
      MediaQuality.smaller,
      null,
    ]);
    expect(stores.settings.getString(WeftSettings.mediaQuality), isNull);

    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    expect(sheet.result()!.sources, sheet.current());
  });

  testWidgets('as a file sends the originals', (tester) async {
    final sheet = await open(tester);

    await pick(tester, 'As a file');

    expect(find.text('4.0 MB'), findsOneWidget);
    expect(find.text('120 MB'), findsOneWidget);
    expect(sheet.current().map((s) => s.asFile), [true, true, false]);
  });

  testWidgets('the button starts at the setting', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings.setString(
      WeftSettings.mediaQuality,
      MediaQuality.original.id,
    );
    await open(tester, stores: stores);

    expect(find.text('Original'), findsOneWidget);
  });

  testWidgets('nothing to choose for a document', (tester) async {
    await open(tester, sources: [pickedMedia.last]);

    expect(find.byKey(const ValueKey('media-quality')), findsNothing);
  });

  testWidgets('over the limit, the smaller version is one tap away', (
    tester,
  ) async {
    final original = [
      for (final s in pickedMedia.take(1))
        s.sentAs(quality: MediaQuality.original),
    ];
    final sheet = await open(
      tester,
      sources: original,
      using: MediaRepository(
        limitBytes: 2 * 1000 * 1000,
        limitNetwork: ChatNetwork.discord,
      ),
    );

    expect(find.textContaining('Discord'), findsWidgets);
    await tester.tap(find.text('Send smaller'));
    await tester.pumpAndSettle();

    expect(sheet.current().single.quality, MediaQuality.standard);
    expect(find.text('Send smaller'), findsNothing);
    expect(find.text('1.0 MB instead of 4.0 MB'), findsOneWidget);
  });

  group('the upload bubble', () {
    Future<List<bool>> pump(WidgetTester tester, UploadTask task) async {
      final resent = <bool>[];
      await pumpWeft(
        tester,
        Scaffold(
          body: UploadProgressBubble(
            task: task,
            own: true,
            onCancel: () {},
            onRetry: () {},
            onResend: ({required smaller}) => resent.add(smaller),
          ),
        ),
        size: const Size(420, 400),
      );
      await tester.pump();
      return resent;
    }

    UploadPlan plan() =>
        planUpload(pickedMedia[1], encrypted: false, maxUploadBytes: 0)
            as UploadPlan;

    testWidgets('says how far a video is on its way to being smaller', (
      tester,
    ) async {
      await pump(
        tester,
        UploadTask(
          id: 'u',
          roomId: '!r:example.org',
          plan: plan(),
          state: UploadState.hashing,
          shrinking: true,
          progress: 0.4,
        ),
      );
      expect(find.textContaining('40%'), findsOneWidget);
    });

    testWidgets('a video that cannot be made smaller can go at full size', (
      tester,
    ) async {
      final resent = await pump(
        tester,
        UploadTask(
          id: 'u',
          roomId: '!r:example.org',
          plan: plan(),
          state: UploadState.failed,
          shrinkFailed: true,
          failure: 'x',
        ),
      );
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.text('Send full size'));
      expect(resent, [false]);
    });

    testWidgets('one over the limit can go smaller', (tester) async {
      final resent = await pump(
        tester,
        UploadTask(
          id: 'u',
          roomId: '!r:example.org',
          plan: plan(),
          state: UploadState.failed,
          failure: 'x',
          rejection: const UploadRejection(
            reason: UploadRejectionReason.tooLarge,
            message: 'x',
            sizeBytes: 126 * 1000 * 1000,
            limitBytes: 10 * 1000 * 1000,
            network: ChatNetwork.discord,
            canShrink: true,
          ),
        ),
      );
      expect(find.textContaining('Discord'), findsOneWidget);
      await tester.tap(find.text('Send smaller'));
      expect(resent, [true]);
    });
  });

  test('what is too large follows from the limit', () {
    expect(const MediaForecast(sizeBytes: 5).tooLarge, isFalse);
    expect(const MediaForecast(sizeBytes: 5, limitBytes: 5).tooLarge, isFalse);
    expect(const MediaForecast(sizeBytes: 6, limitBytes: 5).tooLarge, isTrue);
  });

  testWidgets('the setting offers three qualities and stores the choice', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final repository = MediaRepository();
    addTearDown(repository.dispose);
    await pumpWeft(
      tester,
      SettingsPage.chats.screen,
      size: const Size(420, 9000),
      repository: repository,
      stores: stores,
    );
    await tester.pumpAndSettle();

    final row = find.byIcon(Icons.photo_size_select_large_rounded);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.textContaining('location'), findsWidgets);
    await tester.tap(find.text('Smaller').last);
    await tester.pumpAndSettle();

    expect(
      stores.settings.getString(WeftSettings.mediaQuality),
      MediaQuality.smaller.id,
    );
  });
}
