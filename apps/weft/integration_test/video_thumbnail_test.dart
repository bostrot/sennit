import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/attachments/video_poster.dart';

/// One frame of a real H.264 clip, through the video thumbnail plugin on the
/// Linux desktop (#357).
///
///   cd apps/weft
///   flutter test integration_test/video_thumbnail_test.dart -d linux
///
/// The Linux app loads that plugin only if the system has the FFmpeg it was
/// built with (`linux/runner/video_thumbnails.cc`), and does without it
/// silently. Here FFmpeg is installed, so a frame has to come out.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a video gives up one frame as a JPEG',
    (tester) async {
      await tester.runAsync(() async {
        final folder = Directory.systemTemp.createTempSync('sennit-thumbnail');
        addTearDown(() => folder.deleteSync(recursive: true));
        final clip = File(p.join(folder.path, 'clip.mp4'))
          ..writeAsBytesSync(base64Decode(_clip));

        final frame = await extractVideoFrame(clip.path);

        expect(frame, isNotNull);
        final codec = await ui.instantiateImageCodec(frame!);
        final picture = (await codec.getNextFrame()).image;
        expect((picture.width, picture.height), (64, 48));
        final pixels = (await picture.toByteData())!;
        const middle = (24 * 64 + 32) * 4;
        expect(pixels.getUint8(middle), greaterThan(200));
        expect(pixels.getUint8(middle + 1), lessThan(60));
        expect(pixels.getUint8(middle + 2), lessThan(60));
      });
    },
    skip: defaultTargetPlatform != TargetPlatform.linux,
  );
}

/// 64x48, three frames of plain red.
const _clip =
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAM6bW9vdgAAAGxtdmhkAAAAAAAA'
    'AAAAAAAAAAAD6AAAAlgAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAA'
    'AAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAol0cmFrAAAAXHRr'
    'aGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAlgAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA'
    'AAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAEAAAAAwAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAA'
    'AAEAAAJYAAAQAAABAAAAAAIBbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAoAAAAIABVxAAA'
    'AAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABrG1pbmYA'
    'AAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAA'
    'AQAAAWxzdGJsAAAAwHN0c2QAAAAAAAAAAQAAALBhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAA'
    'AAAAAEAAMABIAAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'GP//AAAANmF2Y0MBZAAK/+EAGWdkAAqscgREewEQAAADABAAAAMAoPEiWEYBAAZo6EOPLIv9'
    '+PgAAAAAEHBhc3AAAAABAAAAAQAAABRidHJ0AAAAAAAAA30AAAAAAAAAGHN0dHMAAAAAAAAA'
    'AQAAAAMAAAgAAAAAFHN0c3MAAAAAAAAAAQAAAAEAAAAoY3R0cwAAAAAAAAADAAAAAQAAEAAA'
    'AAABAAAYAAAAAAEAAAgAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAADAAAAAQAAACBzdHN6AAAA'
    'AAAAAAAAAAADAAAAKAAAAA8AAAAMAAAAFHN0Y28AAAAAAAAAAQAAA2oAAAA9dWR0YQAAADVt'
    'ZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAAhpbHN0AAAACGZy'
    'ZWUAAABLbWRhdAAAACRliIEAAj/+5+P8CmsrEcS/TVAozem13Ki6Nce2KM2pLx924T8AAAAL'
    'QZoITYh///6p06AAAAAIAZ4QJyH/CVk=';
