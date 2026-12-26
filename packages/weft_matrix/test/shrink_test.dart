import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_matrix/src/shrink.dart';
import 'package:weft_matrix/weft_matrix.dart' show rasteriseThumbnail;

void main() {
  /// A noisy photo, so JPEG cannot squeeze it to nothing.
  Uint8List photo(int width, int height, {bool alpha = false}) {
    final rng = math.Random(7);
    final image = img.Image(
      width: width,
      height: height,
      numChannels: alpha ? 4 : 3,
    );
    for (final p in image) {
      p
        ..r = rng.nextInt(256)
        ..g = rng.nextInt(256)
        ..b = rng.nextInt(256);
      if (alpha) p.a = 128;
    }
    return alpha ? img.encodePng(image) : img.encodeJpg(image, quality: 95);
  }

  img.Image decode(Uint8List bytes) => img.decodeImage(bytes)!;

  test('a photo is scaled to the longest edge', () async {
    final shrunk = await shrinkImage(
      photo(800, 400),
      const ShrinkPlan(longestEdge: 200, jpegQuality: 85, maxBytes: null),
    );
    final image = decode(shrunk!.bytes);
    expect((image.width, image.height), (200, 100));
    expect(shrunk.mimeType, 'image/jpeg');
  });

  test('a photo is brought under the byte limit', () async {
    final original = photo(600, 600);
    final shrunk = await shrinkImage(
      original,
      ShrinkPlan(
        longestEdge: null,
        jpegQuality: 92,
        maxBytes: original.length ~/ 4,
      ),
    );
    expect(shrunk!.bytes.length, lessThanOrEqualTo(original.length ~/ 4));
  });

  test('transparency survives as a PNG', () async {
    final shrunk = await shrinkImage(
      photo(400, 400, alpha: true),
      const ShrinkPlan(longestEdge: 100, jpegQuality: 85, maxBytes: null),
    );
    expect(shrunk!.mimeType, 'image/png');
    expect(decode(shrunk.bytes).hasAlpha, isTrue);
  });

  test('an alpha channel nothing uses does not keep a photo a PNG', () async {
    final opaque = img.decodePng(photo(400, 400, alpha: true))!;
    for (final p in opaque) {
      p.a = 255;
    }
    final shrunk = await shrinkImage(
      img.encodePng(opaque),
      const ShrinkPlan(longestEdge: 100, jpegQuality: 85, maxBytes: null),
    );
    expect(shrunk!.mimeType, 'image/jpeg');
  });

  group('a screenshot', () {
    final bytes = File(
      '../weft_attachments/test/samples/screenshot.png',
    ).readAsBytesSync();

    test('is told from a photo', () {
      expect(isGraphic(decode(bytes)), isTrue);
      expect(isGraphic(decode(photo(300, 200))), isFalse);
      // What a camera makes of a plain wall: smooth, but never flat.
      final wall = img.Image(width: 300, height: 200);
      final rng = math.Random(3);
      for (final p in wall) {
        final v = 180 + p.x ~/ 20 + rng.nextInt(3);
        p
          ..r = v
          ..g = v
          ..b = v;
      }
      expect(isGraphic(wall), isFalse);
    });

    test('is left alone', () async {
      expect(
        await shrinkImage(
          bytes,
          const ShrinkPlan(
            longestEdge: 100,
            jpegQuality: 72,
            maxBytes: null,
            keepGraphics: true,
          ),
        ),
        isNull,
      );
    });

    test('over a limit keeps its size and gives up a little quality', () async {
      final shrunk = await shrinkImage(
        bytes,
        const ShrinkPlan(longestEdge: 100, jpegQuality: 72, maxBytes: 60000),
      );
      final image = decode(shrunk!.bytes);
      expect((image.width, image.height), (360, 200));
    });
  });

  test('a turned photo comes out upright and without its metadata', () async {
    final before = File(
      '../weft_attachments/test/samples/photo_turned_gps.jpg',
    ).readAsBytesSync();
    final shrunk = await shrinkImage(
      before,
      const ShrinkPlan(longestEdge: 160, jpegQuality: 85, maxBytes: null),
    );
    final image = decode(shrunk!.bytes);
    expect((image.width, image.height), (120, 160));
    // The red field is at the top left when it is the right way up.
    expect(image.getPixel(20, 30).r, greaterThan(150));
    expect(image.getPixel(100, 130).r, lessThan(100));
    expect(image.exif.isEmpty, isTrue);
    expect(jpegOrientation(shrunk.bytes), 1);
  });

  test('the preview of a photo carries no metadata either', () async {
    final preview = await rasteriseThumbnail(
      File(
        '../weft_attachments/test/samples/photo_turned_gps.jpg',
      ).readAsBytesSync(),
      const ThumbnailSpec(shouldGenerate: true, width: 80, height: 80),
    );
    expect(decode(preview!.bytes).exif.isEmpty, isTrue);
    expect(preview.dimensions, const MediaDimensions(60, 80));
  });

  test('bytes that are not a photo come back as null', () async {
    expect(
      await shrinkImage(
        Uint8List.fromList(List.filled(64, 7)),
        const ShrinkPlan(longestEdge: 100, jpegQuality: 85, maxBytes: null),
      ),
      isNull,
    );
  });

  test('a limit no photo can meet comes back as null', () async {
    expect(
      await shrinkImage(
        photo(400, 400),
        const ShrinkPlan(longestEdge: null, jpegQuality: 85, maxBytes: 10),
      ),
      isNull,
    );
  });
}
