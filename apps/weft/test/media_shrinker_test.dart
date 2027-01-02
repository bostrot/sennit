import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/attachments/media_shrinker.dart';
import 'package:weft_attachments/weft_attachments.dart';

/// A file that says when it is flushed, with what keeping it needs.
class _WatchedFile extends Fake implements File {
  _WatchedFile(this._file, this._flushed);

  final File _file;
  final List<String> _flushed;

  @override
  String get path => _file.path;

  @override
  Future<int> length() => _file.length();

  @override
  Future<File> copy(String newPath) => _file.copy(newPath);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _WatchedAccess(await _file.open(mode: mode), _flushed);
}

class _WatchedAccess extends Fake implements RandomAccessFile {
  _WatchedAccess(this._access, this._flushed);

  final RandomAccessFile _access;
  final List<String> _flushed;

  @override
  Future<RandomAccessFile> flush() async {
    await _access.flush();
    _flushed.add(_access.path);
    return this;
  }

  @override
  Future<void> close() => _access.close();
}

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
    shrinker = MediaShrinker(channel: channel, folder: () async => temp);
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

  test('a picked file is copied, and its own copy is not', () async {
    final picked = File(p.join(temp.path, 'plan.pdf'))..writeAsBytesSync([7]);
    final copy = await shrinker.keep(picked.path);
    expect(File(copy).readAsBytesSync(), [7]);
    expect(p.basename(copy), 'plan.pdf');
    expect(await shrinker.keep(copy), copy);

    final name = await shrinker.nameOf(copy);
    expect(p.isRelative(name!), isTrue);
    expect(await shrinker.pathOf(name), copy);
    expect(await shrinker.nameOf(picked.path), isNull);

    await shrinker.release(picked.path);
    expect(picked.existsSync(), isTrue, reason: "the user's own");
  });

  test('an iPhone keeps the folder out of its backup', () async {
    final asked = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'excludeFromBackup') asked.add(call.arguments);
      return null;
    });
    final picked = File(p.join(temp.path, 'a.txt'))..writeAsStringSync('a');
    final folder = {'path': p.join(temp.path, kOutgoingMediaFolder)};
    await shrinker.keep(picked.path);
    expect(asked, isEmpty, reason: 'only an iPhone has to be told');

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await shrinker.keep(picked.path);
    await shrinker.keep(picked.path);
    expect(asked, [folder], reason: 'once in a run');

    // Deleted with the account, and made again.
    Directory(folder['path']!).deleteSync(recursive: true);
    await shrinker.keep(picked.path);
    expect(asked, [folder, folder]);
  });

  test('a read-only file is kept too', () async {
    final picked = File(p.join(temp.path, 'a.txt'))..writeAsStringSync('a');
    Process.runSync('chmod', ['444', picked.path]);
    final copy = await shrinker.keep(picked.path);
    expect(copy, isNot(picked.path));
    expect(File(copy).readAsStringSync(), 'a');
    await shrinker.release(copy);
    expect(File(copy).existsSync(), isFalse);
  }, skip: Platform.isWindows);

  test('a copy is flushed to the disk before it counts', () async {
    final picked = File(p.join(temp.path, 'a.txt'))..writeAsStringSync('a');
    final flushed = <String>[];
    final copy = await IOOverrides.runZoned(
      () => shrinker.keep(picked.path),
      createFile: (path) =>
          _WatchedFile(Zone.root.run(() => File(path)), flushed),
    );
    expect(flushed, [copy]);
  });

  test('a file missing in the folder is not made up', () async {
    final folder = await shrinker.newFolder();
    final gone = p.join(folder.path, 'gone.txt');
    await expectLater(
      shrinker.keep(gone),
      throwsA(isA<PathNotFoundException>()),
    );
    expect(File(gone).existsSync(), isFalse);
  });

  test('a copy that fails leaves nothing behind', () async {
    await expectLater(
      shrinker.keep(p.join(temp.path, 'gone.pdf')),
      throwsA(isA<PathNotFoundException>()),
    );
    expect(left(), isEmpty);
  });

  test('what is still to be sent is not swept', () async {
    final root = Directory(p.join(temp.path, kOutgoingMediaFolder));
    for (final name in ['sent', 'waits']) {
      final folder = Directory(p.join(root.path, name))
        ..createSync(recursive: true);
      File(p.join(folder.path, 'waves.mp4')).writeAsBytesSync([1]);
      await Process.run('touch', ['-t', '202601010000', folder.path]);
    }
    await shrinker.sweep(keep: {p.join('waits', 'waves.mp4')});
    expect(root.listSync().map((e) => p.basename(e.path)), ['waits']);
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
