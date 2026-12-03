import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';
import 'support/load_repository.dart';

/// Tapping a matrix.to link to one message lands on that message, not just
/// at the bottom of its room.
void main() {
  setUp(clearMessageDocumentCache);

  const group = LoadChatRepository.groupChatId;

  Finder bubbleOf(String eventId) => find.byWidgetPredicate(
    (w) =>
        w.runtimeType.toString() == '_MessageBubble' &&
        ((w as dynamic).message as WeftMessage).eventId == eventId,
  );

  Future<LoadChatRepository> openGroupWithLink(
    WidgetTester tester,
    String link, {
    Size size = const Size(412, 915),
  }) async {
    final repo = LoadChatRepository(
      chatCount: 10,
      groupMessages: 400,
      groupMembers: 8,
      cachesTimelines: true,
      newestGroupBody: 'see $link',
    );
    await pumpWeft(
      tester,
      const ChatView(chatId: group),
      repository: repo,
      size: size,
    );
    await tester.pumpAndSettle();
    return repo;
  }

  /// Pumps through the scroll and the highlight without waiting for the
  /// pulse to settle.
  Future<void> pumpFor(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void expectOnScreen(WidgetTester tester, String eventId) {
    final bubble = bubbleOf(eventId);
    expect(bubble, findsOneWidget);
    final screen = tester.getRect(find.byType(Scrollable).first);
    expect(screen.overlaps(tester.getRect(bubble)), isTrue);
  }

  for (final size in const [Size(412, 915), Size(1400, 900)]) {
    testWidgets('a link to a message further up this chat scrolls to it '
        '(${size.width.round()} wide)', (tester) async {
      const target = r'$g_120';
      await openGroupWithLink(
        tester,
        'https://matrix.to/#/$group/$target?via=example.org',
        size: size,
      );
      expect(bubbleOf(target), findsNothing, reason: 'not loaded yet');

      await tester.tap(find.textContaining('matrix.to'));
      await pumpFor(tester, 40);

      expectOnScreen(tester, target);
      expect(find.byType(ChatView), findsOneWidget, reason: 'no second copy');
      // Past the highlight, which fades after a few seconds.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('a link to a message that cannot be reached says so', (
    tester,
  ) async {
    await openGroupWithLink(tester, 'https://matrix.to/#/$group/\$missing');

    await tester.tap(find.textContaining('matrix.to'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'That message could not be loaded. '
        'It may be too far back in the history.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a link to a message in another chat opens it there', (
    tester,
  ) async {
    const other = '!load_3:example.org';
    const target = '\$${other}_40';
    await openGroupWithLink(
      tester,
      'matrix:roomid/load_3:example.org/e/${target.substring(1)}',
    );

    await tester.tap(find.text(other));
    await pumpFor(tester, 60);

    final opened = tester.widget<ChatView>(find.byType(ChatView).last);
    expect(opened.chatId, other);
    expect(opened.initialEventId, target);
    expectOnScreen(tester, target);
    await tester.pumpAndSettle();
  });
}
