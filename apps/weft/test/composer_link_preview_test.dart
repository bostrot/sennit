import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/chat/composer_link_preview.dart';
import 'package:weft/features/chat/link_preview_card.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_richtext/weft_richtext.dart';

/// The card above the composer and what it sends with the message.
void main() {
  const url = 'https://example.org/a';
  LinkPreview found(String url) =>
      LinkPreview(url: url, title: 'A title', siteName: 'Example');

  ({ComposerLinkPreviewController controller, List<String> asked}) make({
    Future<LinkPreview?> Function(String url)? lookup,
    bool allowed = true,
  }) {
    final asked = <String>[];
    final controller = ComposerLinkPreviewController(
      lookup: (u) {
        asked.add(u);
        return lookup?.call(u) ?? Future.value(found(u));
      },
      allowed: () => allowed,
      debounce: const Duration(milliseconds: 600),
      sendGrace: const Duration(seconds: 2),
    );
    addTearDown(controller.dispose);
    return (controller: controller, asked: asked);
  }

  testWidgets('a typed link is looked up once typing pauses', (tester) async {
    final (:controller, :asked) = make();
    controller.textChanged('look https://example.org/');
    controller.textChanged('look $url');
    await tester.pump(const Duration(milliseconds: 300));
    expect(asked, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(asked, [url]);
    expect(controller.preview?.title, 'A title');

    final decision = await controller.decisionFor('look $url');
    expect(decision, isA<AttachLinkPreview>());
    expect((decision! as AttachLinkPreview).preview.url, url);
  });

  testWidgets('a closed gate asks nothing and decides nothing', (tester) async {
    final (:controller, :asked) = make(allowed: false);
    controller.textChanged('look $url');
    await tester.pump(const Duration(seconds: 1));
    expect(asked, isEmpty);
    expect(controller.preview, isNull);
    expect(await controller.decisionFor('look $url'), isNull);
  });

  testWidgets('dismissing sends an explicit no-preview', (tester) async {
    final (:controller, asked: _) = make();
    controller.textChanged('look $url');
    await tester.pump(const Duration(seconds: 1));
    controller.dismiss();
    expect(controller.preview, isNull);
    expect(await controller.decisionFor('look $url'), isA<NoLinkPreview>());
  });

  testWidgets('a text without a link decides nothing', (tester) async {
    final (:controller, :asked) = make();
    controller.textChanged('hello');
    await tester.pump(const Duration(seconds: 1));
    expect(asked, isEmpty);
    expect(await controller.decisionFor('hello'), isNull);
  });

  testWidgets('a slow lookup does not hold the send', (tester) async {
    final never = Completer<LinkPreview?>();
    final (:controller, asked: _) = make(lookup: (_) => never.future);
    controller.textChanged('look $url');
    await tester.pump(const Duration(seconds: 1));

    OutgoingLinkPreview? decision = const NoLinkPreview();
    var done = false;
    unawaited(
      controller.decisionFor('look $url').then((d) {
        decision = d;
        done = true;
      }),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(done, isFalse);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(done, isTrue);
    expect(decision, isNull);
  });

  testWidgets('a send before the pause still gets the card when it is quick', (
    tester,
  ) async {
    final (:controller, :asked) = make();
    controller.textChanged('look $url');
    final decision = await controller.decisionFor('look $url');
    expect(asked, [url]);
    expect(decision, isA<AttachLinkPreview>());
    await tester.pump(const Duration(seconds: 1));
    // The debounced lookup was replaced, not repeated.
    expect(asked, [url]);
  });

  testWidgets('an answer for a link edited away is dropped', (tester) async {
    final slow = Completer<LinkPreview?>();
    final (:controller, asked: _) = make(
      lookup: (u) => u == url ? slow.future : Future.value(null),
    );
    controller.textChanged('look $url');
    await tester.pump(const Duration(milliseconds: 700));
    controller.textChanged('nothing now');
    slow.complete(found(url));
    await tester.pump();
    expect(controller.preview, isNull);
  });

  testWidgets('an answer after the chat closed is ignored', (tester) async {
    final slow = Completer<LinkPreview?>();
    final controller = ComposerLinkPreviewController(
      lookup: (_) => slow.future,
      allowed: () => true,
    );
    controller.textChanged('look $url');
    await tester.pump(const Duration(seconds: 1));
    controller.dispose();
    slow.complete(found(url));
    await tester.pump();
  });

  group('editing', () {
    WeftMessage sent({List<Map<String, Object?>>? previews}) => WeftMessage(
      eventId: r'$m1',
      roomId: '!r:example.org',
      network: ChatNetwork.telegram,
      senderId: '@me:example.org',
      senderName: 'Me',
      body: 'look $url',
      timestamp: DateTime.utc(2026, 12, 9),
      isOwn: true,
      kind: MessageKind.text,
      bridgedLinkPreviews: previews,
    );

    testWidgets('the preview a message had is kept while its link stays', (
      tester,
    ) async {
      final entries = [
        {'matched_url': url, 'og:title': 'Sent before'},
      ];
      final (:controller, :asked) = make();
      controller.startEdit(sent(previews: entries), 'look $url');
      await tester.pump(const Duration(seconds: 1));
      expect(asked, isEmpty);
      expect(controller.preview?.title, 'Sent before');

      final decision = await controller.decisionFor('look again $url');
      expect(decision, isA<KeepLinkPreview>());
      expect((decision! as KeepLinkPreview).entries, entries);
    });

    testWidgets('a changed link is looked up afresh', (tester) async {
      final (:controller, :asked) = make();
      controller.startEdit(
        sent(
          previews: [
            {'matched_url': url, 'og:title': 'Sent before'},
          ],
        ),
        'look $url',
      );
      controller.textChanged('look https://example.org/b');
      await tester.pump(const Duration(seconds: 1));
      expect(asked, ['https://example.org/b']);
      expect(
        await controller.decisionFor('look https://example.org/b'),
        isA<AttachLinkPreview>(),
      );
    });

    testWidgets('a message sent without its card stays without', (
      tester,
    ) async {
      final (:controller, :asked) = make();
      controller.startEdit(sent(previews: const []), 'look $url');
      await tester.pump(const Duration(seconds: 1));
      expect(asked, isEmpty);
      expect(await controller.decisionFor('look $url'), isA<NoLinkPreview>());
    });
  });

  testWidgets('the bar shows the card and its close button removes it', (
    tester,
  ) async {
    final (:controller, asked: _) = make();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        supportedLocales: weftSupportedLocales,
        theme: WeftTheme.build(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ComposerLinkPreviewBar(
              controller: controller,
              network: ChatNetwork.telegram,
            ),
          ),
        ),
      ),
    );
    expect(find.byType(LinkPreviewCardBody), findsNothing);

    controller.textChanged('look $url');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('A title'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove link preview'));
    await tester.pumpAndSettle();
    expect(find.byType(LinkPreviewCardBody), findsNothing);
    expect(await controller.decisionFor('look $url'), isA<NoLinkPreview>());
  });
}
