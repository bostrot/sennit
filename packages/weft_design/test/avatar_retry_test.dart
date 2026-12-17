import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// A picture that fails while [down] is set, as a homeserver mid-move does.
class _Flaky extends ImageProvider<_Flaky> {
  _Flaky(this.server);

  final _Server server;

  @override
  Future<_Flaky> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Flaky key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(_load(key));
  }

  Future<ImageInfo> _load(_Flaky key) async {
    server.requests++;
    final down = server.down;
    await server.hold?.future;
    if (down) {
      // As NetworkImage does: a failure is not kept in the cache.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      throw StateError('502');
    }
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 1, 1),
      Paint()..color = const Color(0xFF00FF00),
    );
    return ImageInfo(image: await recorder.endRecording().toImage(1, 1));
  }

  @override
  bool operator ==(Object other) => other is _Flaky;

  @override
  int get hashCode => 0;
}

class _Server {
  bool down = true;
  int requests = 0;

  /// Keeps an answer back until completed: a request still in flight.
  Completer<void>? hold;
}

void main() {
  late _Server server;

  setUp(() {
    server = _Server();
    PaintingBinding.instance.imageCache.clear();
    weftAvatarImageOverride = (_) => _Flaky(server);
  });

  tearDown(() => weftAvatarImageOverride = null);

  Future<void> pumpAvatar(
    WidgetTester tester, {
    Map<String, String>? headers,
    bool shown = true,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: WeftTheme.build(),
      home: Center(
        child: shown
            ? WeftAvatar(
                label: 'Anna Maven',
                imageUrl: 'https://x/a.png',
                imageHeaders: headers,
              )
            : const SizedBox.shrink(),
      ),
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  bool showsPicture(WidgetTester tester) => tester
      .widgetList<RawImage>(find.byType(RawImage))
      .any((raw) => raw.image != null);

  testWidgets('a failed picture is fetched again after a pause', (
    tester,
  ) async {
    await tester.runAsync(() => pumpAvatar(tester));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(server.requests, 1);
    expect(showsPicture(tester), isFalse);

    server.down = false;
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(server.requests, 2);
    expect(showsPicture(tester), isTrue);
  });

  testWidgets('a failed picture is fetched again when the app resumes', (
    tester,
  ) async {
    await tester.runAsync(() => pumpAvatar(tester));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(server.requests, 1);

    server.down = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(server.requests, 2);
    expect(showsPicture(tester), isTrue);
  });

  // An inbox row scrolled away before its retry must not leave its failure in
  // the image cache for the next row showing the same person.
  testWidgets('a failed picture is not kept for the next avatar', (
    tester,
  ) async {
    await tester.runAsync(() => pumpAvatar(tester));
    await settle(tester);
    expect(server.requests, 1);
    expect(showsPicture(tester), isFalse);

    await tester.runAsync(() => pumpAvatar(tester, shown: false));
    server.down = false;
    await tester.runAsync(() => pumpAvatar(tester));
    await settle(tester);
    expect(server.requests, 2);
    expect(showsPicture(tester), isTrue);
  });

  // An expired token answers 401 until the session refreshes it; the new
  // token arrives as new headers, and the picture is asked for again then
  // rather than after the pause.
  testWidgets('a failed picture is fetched again when the headers change', (
    tester,
  ) async {
    await tester.runAsync(
      () => pumpAvatar(tester, headers: const {'authorization': 'old'}),
    );
    await settle(tester);
    expect(server.requests, 1);

    server.down = false;
    await tester.runAsync(
      () => pumpAvatar(tester, headers: const {'authorization': 'new'}),
    );
    await settle(tester);
    expect(server.requests, 2);
    expect(showsPicture(tester), isTrue);
  });

  testWidgets('a request in flight when the headers change is asked again', (
    tester,
  ) async {
    server.hold = Completer<void>();
    await tester.runAsync(
      () => pumpAvatar(tester, headers: const {'authorization': 'old'}),
    );
    await settle(tester);
    expect(server.requests, 1);

    server.down = false;
    await tester.runAsync(
      () => pumpAvatar(tester, headers: const {'authorization': 'new'}),
    );
    server.hold!.complete();
    for (var i = 0; i < 3; i++) {
      await settle(tester);
    }
    expect(server.requests, 2);
    expect(showsPicture(tester), isTrue);
  });

  testWidgets('equal headers in a new map do not fetch again', (tester) async {
    await tester.runAsync(
      () => pumpAvatar(tester, headers: {'authorization': 'same'}),
    );
    await settle(tester);
    expect(server.requests, 1);

    await tester.runAsync(
      () => pumpAvatar(tester, headers: {'authorization': 'same'}),
    );
    await settle(tester);
    expect(server.requests, 1);
  });
}
