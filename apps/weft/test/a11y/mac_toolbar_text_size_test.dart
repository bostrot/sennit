import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft/app/text_size.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';

import '../support/golden_harness.dart';

/// The Mac's toolbar at a large text size.
///
/// It was 52pt whatever the size of its text, so at the top of Settings ▸
/// Appearance ▸ Text size a conversation's second line — the networks, or
/// "typing…" — was cut by the toolbar's edge and drawn over the messages.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    required double scale,
    Size size = const Size(1200, 760),
    WeftThemeMode mode = WeftThemeMode.light,
  }) async {
    await pumpWeft(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: screen,
        ),
      ),
      size: size,
      mode: mode,
      surface: WeftSurface.mac,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  for (final scale in [1.0, 1.2, kTextScaleMax, 2.0]) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      testWidgets('holds both lines of a chat at ${scale}x, ${mode.name}', (
        tester,
      ) async {
        await pump(
          tester,
          const ChatView(chatId: 'merged:anna'),
          scale: scale,
          size: const Size(480, 760),
          mode: mode,
        );

        expect(tester.takeException(), isNull);
        final bar = tester.getRect(find.byType(MacToolbar));
        final lines = find.descendant(
          of: find.byType(MacToolbar),
          matching: find.textContaining(RegExp('Anna|WhatsApp')),
        );
        expect(lines, findsNWidgets(2));
        for (final line in lines.evaluate()) {
          final rect = tester.getRect(find.byWidget(line.widget));
          expect(rect.top, greaterThanOrEqualTo(bar.top));
          expect(rect.bottom, lessThanOrEqualTo(bar.bottom));
        }
        if (scale <= 1.2) expect(bar.height, MacMetrics.toolbarHeight);
      });
    }

    testWidgets('ends on one line across the window at ${scale}x', (
      tester,
    ) async {
      await pump(tester, const InboxShell(), scale: scale);
      await tester.tap(find.text('Anna Maven').first);
      await tester.pump(const Duration(seconds: 1));

      expect(tester.takeException(), isNull);
      final bars = find.byType(MacToolbar);
      expect(bars, findsNWidgets(3));
      expect({
        for (final bar in bars.evaluate())
          tester.getRect(find.byWidget(bar.widget)).bottom,
      }, hasLength(1));
    });
  }

  testWidgets('holds the search inside a chat too', (tester) async {
    await pump(
      tester,
      const ChatView(chatId: 'merged:anna'),
      scale: kTextScaleMax,
    );
    final chatBar = tester.getSize(find.byType(MacToolbar));
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    final bar = tester.getRect(find.byType(MacToolbar));
    final field = tester.getRect(
      find.descendant(
        of: find.byType(MacToolbar),
        matching: find.byType(TextField),
      ),
    );
    expect(bar.size, chatBar);
    expect(field.top, greaterThanOrEqualTo(bar.top));
    expect(field.bottom, lessThanOrEqualTo(bar.bottom));
  });
}
