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
    if (server.down) {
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
}

void main() {
  late _Server server;

  setUp(() {
    server = _Server();
    PaintingBinding.instance.imageCache.clear();
    weftAvatarImageOverride = (_) => _Flaky(server);
  });

  tearDown(() => weftAvatarImageOverride = null);

  Future<void> pumpAvatar(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      theme: WeftTheme.build(),
      home: const Center(
        child: WeftAvatar(label: 'Anna Maven', imageUrl: 'https://x/a.png'),
      ),
    ),
  );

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
}
