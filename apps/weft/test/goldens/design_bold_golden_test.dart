import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/reply_draft_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../support/attachment_fixtures.dart';
import '../support/golden_harness.dart';

/// Goldens for the bold design: the inbox with its cards, and a group without
/// bubbles, with an album, a quote and quick replies. What they do is in
/// `design_bold_test`.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> scene(
    WidgetTester tester,
    String name,
    Widget child, {
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
    StubChatRepository? repository,
  }) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    await withShadows(() async {
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(
              inboxLayoutOf(WeftDesign.bold),
            ),
            aiComposerStateProvider.overrideWithValue(AiComposerState.ready),
            aiComposerChipsProvider.overrideWithValue(true),
            replyDrafterProvider.overrideWithValue(_Drafter()),
          ],
          child: child,
        ),
        size: const Size(390, 844),
        mode: mode,
        design: WeftDesign.bold,
        variant: variant,
        repository: repository,
        stores: stores,
      );
      // The pictures are decoded off the test's clock.
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }
      await expectLater(
        find.byType(MaterialApp).first,
        matchesGoldenFile('design_bold_$name.png'),
      );
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('inbox ${mode.name}', (tester) async {
      await scene(tester, 'inbox_${mode.name}', const InboxShell(), mode: mode);
    });

    testWidgets('group ${mode.name}', (tester) async {
      await scene(
        tester,
        'group_${mode.name}',
        const ChatView(chatId: '!design_room:example.org'),
        mode: mode,
        repository: StubChatRepository(bytes: kPhoto, history: _group),
      );
    });
  }

  testWidgets('inbox right to left', (tester) async {
    await scene(
      tester,
      'inbox_rtl',
      const InboxShell(),
      variant: weftAccessibilityVariants[0],
    );
  });

  testWidgets('inbox in large text', (tester) async {
    await scene(
      tester,
      'inbox_large_text',
      const InboxShell(),
      variant: weftAccessibilityVariants[1],
    );
  });

  testWidgets('group in high contrast', (tester) async {
    await scene(
      tester,
      'group_high_contrast',
      const ChatView(chatId: '!design_room:example.org'),
      variant: weftAccessibilityVariants[3],
      repository: StubChatRepository(bytes: kPhoto, history: _group),
    );
  });
}

final _start = DateTime(2026, 8, 11, 18);

WeftMessage _message(
  int n,
  String who,
  String body, {
  int minute = 0,
  MessageKind kind = MessageKind.text,
  bool own = false,
  String? replyTo,
  List<ReactionTally> reactions = const [],
}) => WeftMessage(
  eventId: '\$m$n',
  roomId: '!design_room:example.org',
  network: ChatNetwork.matrix,
  senderId: own ? '@me:example.org' : '@${who.toLowerCase()}:example.org',
  senderName: who,
  timestamp: _start.add(Duration(minutes: minute, seconds: n)),
  kind: kind,
  isOwn: own,
  body: body,
  attachmentUrl: kind == MessageKind.image ? 'mxc://example.org/$n' : null,
  replyToEventId: replyTo,
  reactions: reactions,
);

final _group = [
  _message(1, 'Priya', 'The hut is booked for the whole weekend.'),
  _message(
    2,
    'Priya',
    'Two rooms, eight beds',
    reactions: [
      ReactionTally(
        key: '+1',
        senderIds: const ['@a:example.org', '@b:example.org'],
        firstReactedAt: _start,
      ),
    ],
  ),
  for (var n = 3; n < 7; n++)
    _message(n, 'Jonas', 'IMG_$n.jpg', minute: 6, kind: MessageKind.image),
  _message(8, 'Me', 'That view! I can bring the stove', minute: 9, own: true),
  _message(9, 'Lena', 'Please do, ours broke', minute: 14, replyTo: r'$m8'),
  _message(10, 'Lena', 'Who drives?', minute: 16),
];

/// Two short answers, and no draft: nothing here asks for one.
class _Drafter implements ReplyDrafter {
  @override
  Future<List<String>> suggest(
    String chatId,
    String title,
    List<String> transcript, {
    Future<void>? cancel,
  }) async => const ['I can!', 'Which day?'];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
