import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/attachments/media_shrinker.dart';
import 'package:weft_attachments/weft_attachments.dart';

/// What the platform is asked for, and that nothing on its way out is left on
/// the disk.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/media_shrink');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory temp;
  late MediaShrinker shrinker;
  final samples = p.normalize(
    p.absolute('../../packages/weft_attachments/test/samples'),
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('media-shrinker');
    shrinker = MediaShrinker(
      channel: channel,
      temporaryFolder: () async => temp,
    );
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  List<FileSystemEntity> left() => temp
      .listSync(recursive: true)
      .where((e) => p.basename(e.path) != kOutgoingMediaFolder)
      .toList();

  const plan = VideoShrinkPlan(
    width: 1280,
    height: 720,
    videoBitrate: 2000000,
    audioBitrate: 128000,
    durationMs: 1000,
  );
  final video = AttachmentSource(
    filename: '/somewhere/waves.mov',
    sizeBytes: 10,
    header: Uint8List(0),
  );

  Future<void> progress(String id, double fraction) =>
      messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('progress', {'id': id, 'fraction': fraction}),
        ),
        (_) {},
      );

  test('a video keeps its name, reports progress and is deleted', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      await progress('u1', 0.5);
      File(arguments['out'] as String).writeAsBytesSync([1, 2, 3]);
      return null;
    });
    final seen = <double>[];

    final out = await shrinker.video(
      video,
      plan,
      id: 'u1',
      onProgress: seen.add,
    );

    expect(p.basename(out), 'waves.mp4');
    expect(seen, [0.5]);
    await shrinker.release(out);
    expect(left(), isEmpty);
  });

  test('a video that fails half way leaves nothing behind', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      File((call.arguments as Map)['out'] as String).writeAsBytesSync([1]);
      throw PlatformException(code: 'encoder', message: 'no');
    });

    await expectLater(
      shrinker.video(video, plan, id: 'u1'),
      throwsA(isA<MediaShrinkException>()),
    );
    expect(left(), isEmpty);
  });

  test('cancelling stops the platform and leaves nothing behind', () async {
    final running = Completer<void>();
    final started = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cancel') {
        running.completeError(PlatformException(code: 'cancelled'));
        return null;
      }
      File((call.arguments as Map)['out'] as String).writeAsBytesSync([1]);
      started.complete();
      await running.future;
      return null;
    });

    final result = expectLater(
      shrinker.video(video, plan, id: 'u1', onProgress: (_) {}),
      throwsA(isA<MediaShrinkException>()),
    );
    await started.future;
    shrinker.cancel('u1');
    await result;
    expect(left(), isEmpty);
  });

  test('what a crash left is swept, what is on its way out stays', () async {
    final old = Directory(p.join(temp.path, kOutgoingMediaFolder, 'old'))
      ..createSync(recursive: true);
    File(p.join(old.path, 'waves.mp4')).writeAsBytesSync([1]);
    await Process.run('touch', ['-t', '202601010000', old.path]);
    final current = await shrinker.newFolder();

    await shrinker.sweep();

    expect(old.existsSync(), isFalse);
    expect(current.existsSync(), isTrue);
  });

  test("only Sennit's own copies are ever deleted", () async {
    final own = File(p.join(temp.path, 'mine.jpg'))..writeAsBytesSync([1]);
    await shrinker.release(own.path);
    expect(own.existsSync(), isTrue);

    final adopted = await shrinker.adopt(own.path);
    expect(p.basename(adopted), 'mine.jpg');
    await shrinker.release(adopted);
    expect(left(), isEmpty);
  });

  test('a photo the platform turns down is made smaller in Dart', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'decode'),
    );
    final bytes = File('$samples/photo_turned_gps.jpg').readAsBytesSync();

    final result = await shrinker.photo(
      bytes,
      const ShrinkPlan(longestEdge: 64, jpegQuality: 80, maxBytes: null),
    );

    expect(result, isNotNull);
    final size = probeImageDimensions(result!.bytes)!;
    expect(size.height, 64, reason: 'upright, so portrait');
    expect(size.width, lessThan(64));
  });

  test('a screenshot never goes to the platform as a JPEG', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return null;
    });
    await shrinker.photo(
      File('$samples/screenshot.png').readAsBytesSync(),
      const ShrinkPlan(
        longestEdge: 100,
        jpegQuality: 80,
        maxBytes: null,
        keepGraphics: true,
      ),
    );
    expect(calls, 0);
  });
}
