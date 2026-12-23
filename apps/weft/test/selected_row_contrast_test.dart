import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/settings.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// A chosen row on a phone or tablet reads as well as any other, in every
/// design and mode.
void main() {
  final chat = Chat(
    id: 'a',
    title: 'Nora',
    pinned: true,
    sources: const [ChatSource(roomId: 'a', network: ChatNetwork.signal)],
    lastMessage: WeftMessage(
      eventId: r'$a',
      roomId: 'a',
      network: ChatNetwork.signal,
      senderId: '@me:example.org',
      senderName: 'Me',
      timestamp: DateTime(2026),
      kind: MessageKind.text,
      body: 'See you at six',
      isOwn: true,
      deliveryState: DeliveryState.read,
    ),
  );

  for (final design in WeftDesign.values) {
    for (final mode in [
      WeftThemeMode.light,
      WeftThemeMode.dark,
      WeftThemeMode.amoled,
    ]) {
      for (final highContrast in [false, true]) {
        testWidgets('${design.name} ${mode.name}'
            '${highContrast ? ', high contrast' : ''}', (tester) async {
          final theme = WeftAppearance(design: design, mode: mode).themeFor(
            mode == WeftThemeMode.light ? Brightness.light : Brightness.dark,
            highContrast: highContrast,
          );
          for (final (typing, draft) in [
            (false, null),
            (true, null),
            (false, 'On my way'),
          ]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Scaffold(
                  body: ChatTile(
                    chat: chat,
                    selected: true,
                    typing: typing,
                    draft: draft,
                    timeLabel: '10:24',
                    onTap: () {},
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final fill = Color.alphaBlend(
              theme.extension<WeftPalette>()!.selection,
              theme.colorScheme.surface,
            );
            final row = find.byType(ChatTile);
            var words = 0;
            // The avatar and its network mark have grounds of their own.
            final onAvatar = tester
                .widgetList(
                  find.descendant(
                    of: find.byType(WeftAvatar),
                    matching: find.byType(RichText),
                  ),
                )
                .toSet();
            for (final text in tester.widgetList<RichText>(
              find.descendant(of: row, matching: find.byType(RichText)),
            )) {
              if (onAvatar.contains(text)) continue;
              text.text.visitChildren((span) {
                final color = span.style?.color;
                if (span is! TextSpan || color == null) return true;
                final said = span.text ?? '';
                if (said.isEmpty) return true;
                // A glyph needs less than words.
                final glyph = said.runes.first >= 0xe000;
                words++;
                expect(
                  WeftContrast.ratio(color, fill),
                  greaterThanOrEqualTo(glyph ? 3 : 4.5),
                  reason: '"$said"',
                );
                return true;
              });
            }
            expect(words, greaterThanOrEqualTo(3));
          }
        });
      }
    }
  }
}
