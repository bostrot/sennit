// An animated sticker in the picker with "Autoplay GIFs" off: its first
// frame, held, with a play mark saying it moves.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/stickers/sticker_image.dart';
import 'package:weft/features/stickers/sticker_providers.dart';
import 'package:weft_design/weft_design.dart';

import 'support/attachment_fixtures.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required bool autoplay,
    required bool animated,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stickerImageProvider.overrideWith(
            (ref, mxc) async => animated ? kTwoFrameGif : kPixel,
          ),
        ],
        child: MaterialApp(
          theme: WeftTheme.build(),
          home: WeftAutoplay(
            enabled: autoplay,
            child: const Scaffold(
              body: Center(child: StickerImage('mxc://demo/sticker')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool held(WidgetTester tester) =>
      !TickerMode.valuesOf(tester.element(find.byType(Image))).enabled;

  testWidgets('holds an animated sticker still behind a play mark', (
    tester,
  ) async {
    await pump(tester, autoplay: false, animated: true);
    expect(held(tester), isTrue);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });

  testWidgets('a still sticker gets no play mark', (tester) async {
    await pump(tester, autoplay: false, animated: false);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
  });

  testWidgets('with autoplay on, an animated sticker moves unmarked', (
    tester,
  ) async {
    await pump(tester, autoplay: true, animated: true);
    expect(held(tester), isFalse);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
  });
}
