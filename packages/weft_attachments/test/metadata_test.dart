import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:weft_attachments/weft_attachments.dart';

import 'support/fixtures.dart';

/// The files in `test/samples` were drawn for these tests: two coloured
/// fields, turned the way a phone stores them, "filmed" at 12.3456 N
/// 65.4321 E by a camera called TestCamera.
Uint8List sample(String name) => File('test/samples/$name').readAsBytesSync();

bool contains(Uint8List bytes, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= bytes.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (bytes[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// The tag that points at the location in an EXIF block, big-endian.
const gpsTag = [0x88, 0x25, 0x00, 0x04];

void main() {
  group('a JPEG', () {
    test('loses the location and the camera, and stays turned', () {
      final before = sample('photo_turned_gps.jpg');
      expect(contains(before, gpsTag), isTrue);
      expect(contains(before, ascii.encode('TestCamera')), isTrue);
      expect(jpegOrientation(before), 6);

      final after = stripImageMetadata(before);
      expect(contains(after, gpsTag), isFalse);
      expect(contains(after, ascii.encode('TestCamera')), isFalse);
      expect(jpegOrientation(after), 6);
      expect(after.length, lessThan(before.length));
      // As shown, so upright: the event carries these.
      expect(probeImageDimensions(after), const MediaDimensions(240, 320));
    });

    test('keeps the picture bit for bit', () {
      List<int> scan(Uint8List b) {
        for (var i = 0; i + 1 < b.length; i++) {
          if (b[i] == 0xFF && b[i + 1] == 0xDA) return b.sublist(i);
        }
        return const [];
      }

      final before = sample('photo_turned_gps.jpg');
      final after = stripImageMetadata(before);
      expect(scan(after), isNotEmpty);
      expect(scan(after), scan(before));
    });

    test('loses what was appended behind it', () {
      final before = sample('photo_turned_gps.jpg');
      final film = Uint8List.fromList([
        ...before,
        ...sample('video_turned_gps.mov'),
      ]);
      expect(stripImageMetadata(film), stripImageMetadata(before));
    });

    test('without metadata comes back untouched', () {
      final clean = stripImageMetadata(sample('photo_turned_gps.jpg'));
      expect(stripImageMetadata(clean).length, clean.length);
    });
  });

  test('a HEIC keeps its size and loses only the location', () {
    final before = sample('photo_turned_gps.heic');
    // Degrees, minutes and seconds, as EXIF writes them: 12/1 ...
    const twelveDegrees = [0, 0, 0, 12, 0, 0, 0, 1];
    expect(contains(before, twelveDegrees), isTrue);
    final after = stripImageMetadata(before);
    expect(contains(after, twelveDegrees), isFalse);
    expect(after.length, before.length);
    expect(contains(after, ascii.encode('TestCamera')), isTrue);
  });

  test('a PNG loses its text and its EXIF, not its picture', () {
    final before = sample('transparent.png');
    List<int> chunk(String type, List<int> data) => [
      0,
      0,
      0,
      data.length,
      ...ascii.encode(type),
      ...data,
      0,
      0,
      0,
      0,
    ];
    final tagged = Uint8List.fromList([
      ...before.sublist(0, 33),
      ...chunk('tEXt', ascii.encode('Location\x0012.3456')),
      ...before.sublist(33),
    ]);
    final after = stripImageMetadata(tagged);
    expect(contains(after, ascii.encode('12.3456')), isFalse);
    expect(after, stripImageMetadata(before));
    expect(probeImageDimensions(after), const MediaDimensions(200, 200));
  });

  test('a WebP loses its EXIF chunk and says so in its header', () {
    List<int> le(int v) => [v & 255, (v >> 8) & 255, (v >> 16) & 255, 0];
    final before = webpExtended(width: 40, height: 30);
    final exif = [...ascii.encode('EXIF'), ...le(4), 1, 2, 3, 4];
    final tagged = Uint8List.fromList([...before, ...exif])..[20] |= 0x08;
    tagged.setRange(4, 8, le(tagged.length - 8));
    final after = stripImageMetadata(tagged);
    expect(contains(after, ascii.encode('EXIF')), isFalse);
    expect(after[20] & 0x08, 0);
    expect(probeImageDimensions(after), const MediaDimensions(40, 30));
  });

  test('a GIF is left alone', () {
    final party = Uint8List.fromList(gif(width: 10, height: 10));
    expect(identical(stripImageMetadata(party), party), isTrue);
  });

  test('a video loses the location without changing its length', () {
    final bytes = sample('video_turned_gps.mov');
    final length = bytes.length;
    expect(contains(bytes, ascii.encode('+12.3456')), isTrue);
    expect(blankVideoMetadata(bytes), isTrue);
    expect(contains(bytes, ascii.encode('+12.3456')), isFalse);
    expect(contains(bytes, ascii.encode('Sample')), isFalse);
    expect(bytes.length, length);
    // Still a video, as long as before.
    expect(probeVideoDurationMs(bytes), closeTo(2000, 100));
    expect(blankVideoMetadata(bytes), isFalse);
  });

  test('files cut off anywhere never throw', () {
    for (final name in [
      'photo_turned_gps.jpg',
      'photo_turned_gps.heic',
      'transparent.png',
    ]) {
      final whole = sample(name);
      for (var end = 0; end < whole.length; end += 37) {
        final part = Uint8List.fromList(whole.sublist(0, end));
        expect(() => stripImageMetadata(part), returnsNormally, reason: name);
        expect(() => jpegOrientation(part), returnsNormally, reason: name);
      }
    }
    final film = sample('video_turned_gps.mov');
    for (var end = 0; end < film.length; end += 211) {
      final part = Uint8List.fromList(film.sublist(0, end));
      expect(() => blankVideoMetadata(part), returnsNormally);
    }
  });
}
