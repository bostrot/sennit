import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// A pinned, muted row with a mention and more than 99 unread, on a narrow
/// pane at large text.
///
/// The pin and mute glyphs cannot shrink and neither could the badges, so the
/// row asked for more width than it had and the title line overflowed — the
/// "99+" pill drawn past the row's edge. The trailing column now shrinks to
/// what is left once the body has its minimum.
void main() {
  final chat = Chat(
    id: '!team:example.org',
    title: 'Weekend climbing group',
    pinned: true,
    muted: true,
    unreadCount: 12345,
    unreadMention: true,
    isGroup: true,
    sources: const [
      ChatSource(roomId: '!team:example.org', network: ChatNetwork.whatsapp),
    ],
  );

  for (final surface in WeftSurface.values) {
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final width in [240.0, 280.0, 320.0, 360.0]) {
        testWidgets('${surface.name}, ${width}dp at ${scale}x', (tester) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: MaterialApp(
                theme: WeftTheme.build(surface: surface),
                home: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: width,
                      child: ChatTile(
                        chat: chat,
                        onTap: () {},
                        timeLabel: 'Yesterday',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          expect(tester.takeException(), isNull);
          final row = tester.getRect(find.byType(ChatTile));
          final badge = tester.getRect(find.byType(WeftUnreadBadge));
          final digits = tester.getRect(find.text('99+'));
          expect(
            row.inflate(0.5).contains(badge.topLeft) &&
                row.inflate(0.5).contains(badge.bottomRight),
            isTrue,
            reason: 'badge $badge escaped the row $row',
          );
          expect(
            badge.inflate(0.5).contains(digits.topLeft) &&
                badge.inflate(0.5).contains(digits.bottomRight),
            isTrue,
            reason: 'digits $digits escaped the badge $badge',
          );
        });
      }
    }
  }

  testWidgets('a roomy row keeps the badge at full size', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: ChatTile(chat: chat, onTap: () {}, timeLabel: '10:24'),
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(WeftUnreadBadge)).height, 20);
  });
}
