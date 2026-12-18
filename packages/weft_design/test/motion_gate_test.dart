import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// "Autoplay GIFs" and the system's reduce motion, end to end: what holds a
/// moving picture still, and what lets it move.
void main() {
  /// Whether the probe under the gate may run its tickers.
  bool tickers(WidgetTester tester) => TickerMode.valuesOf(
    tester.element(find.byKey(const ValueKey('probe'))),
  ).enabled;

  Future<void> pump(
    WidgetTester tester, {
    bool? autoplay,
    bool reduceMotion = false,
    bool playing = false,
    bool paused = false,
    Widget? badge,
  }) {
    Widget gate = WeftMotionGate(
      playing: playing,
      paused: paused,
      badge: badge,
      child: const SizedBox(key: ValueKey('probe'), width: 40, height: 40),
    );
    if (autoplay != null) gate = WeftAutoplay(enabled: autoplay, child: gate);
    return tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: gate),
        ),
      ),
    );
  }

  group('WeftMotionGate', () {
    testWidgets('lets pictures move when nothing says otherwise', (
      tester,
    ) async {
      await pump(tester);
      expect(tickers(tester), isTrue);
      await pump(tester, autoplay: true);
      expect(tickers(tester), isTrue);
    });

    testWidgets('holds still with autoplay off, badge on top', (tester) async {
      await pump(
        tester,
        autoplay: false,
        badge: const SizedBox(key: ValueKey('badge')),
      );
      expect(tickers(tester), isFalse);
      expect(find.byKey(const ValueKey('badge')), findsOneWidget);
      // The badge does not change the picture's own size.
      expect(
        tester.getSize(find.byKey(const ValueKey('probe'))),
        const Size(40, 40),
      );
    });

    testWidgets('holds still under reduce motion even with autoplay on', (
      tester,
    ) async {
      await pump(tester, autoplay: true, reduceMotion: true);
      expect(tickers(tester), isFalse);
    });

    testWidgets('a tapped picture plays, reduce motion or not', (tester) async {
      await pump(
        tester,
        autoplay: false,
        reduceMotion: true,
        playing: true,
        badge: const SizedBox(key: ValueKey('badge')),
      );
      expect(tickers(tester), isTrue);
      expect(find.byKey(const ValueKey('badge')), findsNothing);
      expect(
        MediaQuery.disableAnimationsOf(
          tester.element(find.byKey(const ValueKey('probe'))),
        ),
        isFalse,
      );
    });

    testWidgets('a paused picture holds still even with autoplay on', (
      tester,
    ) async {
      await pump(
        tester,
        autoplay: true,
        paused: true,
        badge: const SizedBox(key: ValueKey('badge')),
      );
      expect(tickers(tester), isFalse);
      expect(find.byKey(const ValueKey('badge')), findsOneWidget);

      // Pausing wins over a tap's play as well.
      await pump(tester, autoplay: false, playing: true, paused: true);
      expect(tickers(tester), isFalse);
    });
  });

  group('isAnimatedImageBytes', () {
    Uint8List bytes(List<int> list) => Uint8List.fromList(list);

    test('a GIF with two frames or a loop block moves', () {
      final header = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61];
      const control = [0x21, 0xF9, 0x04, 0x00, 0x0A, 0x00, 0x00, 0x00];
      expect(isAnimatedImageBytes(bytes([...header, ...control])), isFalse);
      expect(
        isAnimatedImageBytes(bytes([...header, ...control, ...control])),
        isTrue,
      );
      expect(
        isAnimatedImageBytes(
          bytes([...header, 0x21, 0xFF, 0x0B, ...'NETSCAPE2.0'.codeUnits]),
        ),
        isTrue,
      );
    });

    test('a WebP moves only with the animation flag set', () {
      List<int> webp(int flags) => [
        ...'RIFF'.codeUnits,
        0, 0, 0, 0, //
        ...'WEBP'.codeUnits,
        ...'VP8X'.codeUnits,
        10, 0, 0, 0,
        flags, 0, 0, 0,
      ];
      expect(isAnimatedImageBytes(bytes(webp(0x02))), isTrue);
      expect(isAnimatedImageBytes(bytes(webp(0x10))), isFalse);
    });

    test('a PNG moves only with acTL before its pixels', () {
      List<int> chunk(String type) => [
        0,
        0,
        0,
        0,
        ...type.codeUnits,
        0,
        0,
        0,
        0,
      ];
      const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      expect(
        isAnimatedImageBytes(
          bytes([
            ...signature,
            ...chunk('IHDR'),
            ...chunk('acTL'),
            ...chunk('IDAT'),
          ]),
        ),
        isTrue,
      );
      expect(
        isAnimatedImageBytes(
          bytes([
            ...signature,
            ...chunk('IHDR'),
            ...chunk('IDAT'),
            ...chunk('acTL'),
          ]),
        ),
        isFalse,
      );
    });

    test('anything else, or too little to tell, is a still', () {
      expect(isAnimatedImageBytes(Uint8List(0)), isFalse);
      expect(isAnimatedImageBytes(bytes([0xFF, 0xD8, 0xFF, 0xE0])), isFalse);
      expect(isAnimatedImageBytes(bytes('RIFF'.codeUnits)), isFalse);
    });
  });
}
