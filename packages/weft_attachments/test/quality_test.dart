import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/fixtures.dart';

void main() {
  AttachmentSource photo({
    required int width,
    required int height,
    int sizeBytes = 2 * 1024 * 1024,
    String filename = 'IMG_0001.jpg',
  }) => AttachmentSource(
    filename: filename,
    sizeBytes: sizeBytes,
    header: Uint8List.fromList(jpeg(width: width, height: height)),
  );

  group('MediaQuality.fromId', () {
    test('reads what it stored', () {
      for (final q in MediaQuality.values) {
        expect(MediaQuality.fromId(q.id), q);
      }
    });

    test('nothing chosen, or anything unknown, is the standard', () {
      expect(MediaQuality.fromId(null), MediaQuality.standard);
      expect(MediaQuality.fromId('ultra'), MediaQuality.standard);
    });

    test('what older versions stored still means the same', () {
      expect(MediaQuality.fromId('high'), MediaQuality.standard);
      expect(MediaQuality.fromId('data_saver'), MediaQuality.smaller);
      expect(MediaQuality.fromId('original'), MediaQuality.original);
    });
  });

  group('planShrink', () {
    test('the original and a file go untouched, over a limit too', () {
      final big = photo(width: 4000, height: 3000, sizeBytes: 40 << 20);
      const limit = MediaLimit(maxBytes: 10 << 20);
      expect(
        planShrink(big, quality: MediaQuality.original, limit: limit),
        isNull,
      );
      expect(
        planShrink(
          big.sentAs(asFile: true),
          quality: MediaQuality.smaller,
          limit: limit,
        ),
        isNull,
      );
    });

    test('the standard and the smaller one cap the longest edge', () {
      final source = photo(width: 3000, height: 4000);
      final standard = planShrink(source, quality: MediaQuality.standard);
      expect(standard?.longestEdge, 2560);
      expect(standard?.maxBytes, isNull);
      expect(
        planShrink(source, quality: MediaQuality.smaller)?.longestEdge,
        1280,
      );
    });

    test('the lower of the two limits counts', () {
      final source = photo(width: 4000, height: 3000, sizeBytes: 12 << 20);
      ShrinkPlan? plan(int server) => planShrink(
        source,
        quality: MediaQuality.standard,
        limit: const MediaLimit(maxBytes: 10 << 20),
        maxUploadBytes: server,
      );
      expect(plan(8 << 20)?.maxBytes, 8 << 20);
      expect(plan(50 << 20)?.maxBytes, 10 << 20);
      expect(plan(0)?.maxBytes, 10 << 20);
    });

    test('a small photo is left alone, however many pixels it has', () {
      for (final source in [
        photo(width: 1200, height: 900, sizeBytes: 400 * 1024),
        photo(width: 6000, height: 4000, sizeBytes: 250 * 1024),
      ]) {
        expect(planShrink(source, quality: MediaQuality.smaller), isNull);
      }
    });

    test('a heavy photo inside the size cap is still re-encoded', () {
      expect(
        planShrink(
          photo(width: 2000, height: 1500, sizeBytes: 4 << 20),
          quality: MediaQuality.standard,
        ),
        isNotNull,
      );
    });

    test('a PNG keeps its text sharp unless it would not go at all', () {
      final screenshot = AttachmentSource(
        filename: 'Screenshot.png',
        sizeBytes: 4 << 20,
        header: Uint8List.fromList(png(width: 3400, height: 2200)),
      );
      expect(
        planShrink(screenshot, quality: MediaQuality.smaller)?.keepGraphics,
        isTrue,
      );
      expect(
        planShrink(
          screenshot,
          quality: MediaQuality.standard,
          limit: const MediaLimit(maxBytes: 1000 * 1000),
        )?.keepGraphics,
        isFalse,
      );
    });

    test('HEIC always becomes something others can show', () {
      final heic = AttachmentSource(
        filename: 'IMG_1.HEIC',
        sizeBytes: 100 * 1024,
        header: Uint8List.fromList(isoBaseMedia(brand: 'heic')),
      );
      expect(
        planShrink(heic, quality: MediaQuality.standard)?.mustConvert,
        isTrue,
      );
      expect(planShrink(heic, quality: MediaQuality.original), isNull);
      // A messenger that turns HEIC away would get nothing at all.
      final refused = planShrink(
        heic,
        quality: MediaQuality.original,
        limit: const MediaLimit(mimeTypes: {'image/jpeg', 'image/png'}),
      );
      expect(refused?.mustConvert, isTrue);
      expect(refused?.longestEdge, isNull);
    });

    test('only still photos are touched', () {
      final sources = {
        'party.gif': gif(width: 4000, height: 4000),
        'clip.mp4': isoBaseMedia(brand: 'isom'),
        'moving.webp': [...webpExtended(width: 4000, height: 4000)]
          ..[20] |= 0x02,
        'notes.pdf': pdf(),
      };
      for (final MapEntry(:key, :value) in sources.entries) {
        expect(
          planShrink(
            AttachmentSource(
              filename: key,
              sizeBytes: 30 << 20,
              header: Uint8List.fromList(value),
            ),
            quality: MediaQuality.smaller,
            limit: const MediaLimit(maxBytes: 10 << 20),
          ),
          isNull,
          reason: key,
        );
      }
    });
  });

  test('an animated PNG is told from a still one', () {
    final still = png(width: 10, height: 10);
    // The control chunk stands right behind the header chunk.
    final moving = [
      ...still.sublist(0, 33),
      ...[0, 0, 0, 8],
      ...'acTL'.codeUnits,
      ...List.filled(12, 0),
      ...still.sublist(33),
    ];
    expect(isAnimatedImage(Uint8List.fromList(still)), isFalse);
    expect(isAnimatedImage(Uint8List.fromList(moving)), isTrue);
  });

  group('isWorthShrinking', () {
    const plan = ShrinkPlan(longestEdge: 2560, jpegQuality: 85, maxBytes: null);
    bool worth(int before, int after, [ShrinkPlan p = plan]) =>
        isWorthShrinking(oldBytes: before, newBytes: after, plan: p);

    test('a result as large as the original is thrown away', () {
      expect(worth(1000, 1200), isFalse);
      expect(worth(1000, 950), isFalse);
      expect(worth(1000, 600), isTrue);
    });

    test('under a limit, fitting is what counts', () {
      const limited = ShrinkPlan(
        longestEdge: 2560,
        jpegQuality: 85,
        maxBytes: 990,
      );
      expect(worth(1000, 985, limited), isTrue);
      expect(worth(1000, 995, limited), isFalse);
    });

    test('a format nobody can show is converted at any size', () {
      const convert = ShrinkPlan(
        longestEdge: 2560,
        jpegQuality: 85,
        maxBytes: null,
        mustConvert: true,
      );
      expect(worth(1000, 3000, convert), isTrue);
    });
  });

  group('mediaLimitFor', () {
    test('the bridge knows better than the table', () {
      final limit = mediaLimitFor(
        ChatNetwork.whatsapp,
        MessageKind.image,
        features: [
          {
            'file': {
              'm.image': {
                'max_size': 2000,
                'mime_types': {'image/jpeg': 2, 'image/heic': -2},
              },
            },
          },
        ],
      );
      expect(limit.maxBytes, 2000);
      expect(limit.accepts('image/jpeg'), isTrue);
      expect(limit.accepts('image/heic'), isFalse);
    });

    test('a bridge that says nothing falls back to the table', () {
      expect(
        mediaLimitFor(ChatNetwork.discord, MessageKind.video).maxBytes,
        10 << 20,
      );
      expect(
        mediaLimitFor(
          ChatNetwork.discord,
          MessageKind.image,
          features: [
            {'poll': 2},
          ],
        ).maxBytes,
        10 << 20,
      );
      final matrix = mediaLimitFor(ChatNetwork.matrix, MessageKind.video);
      expect(matrix.maxBytes, isNull);
      expect(matrix.accepts('video/webm'), isTrue);
    });

    test('wildcards accept', () {
      const limit = MediaLimit(mimeTypes: {'video/*'});
      expect(limit.accepts('video/mp4'), isTrue);
      expect(limit.accepts('image/png'), isFalse);
    });

    test('nonsense from a bridge is no limit', () {
      final limit = mediaLimitFor(
        ChatNetwork.matrix,
        MessageKind.image,
        features: [
          {
            'file': {
              'm.image': {'max_size': 'big', 'mime_types': []},
            },
          },
        ],
      );
      expect(limit.maxBytes, isNull);
      expect(limit.accepts('image/png'), isTrue);
    });
  });
}
