import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  group('group photo from room features', () {
    test('refused only where the bridge says so', () {
      expect(
        groupPhotoRefusedByFeatures([
          {
            'state': {
              'm.room.avatar': {'level': -2},
            },
          },
        ]),
        isTrue,
      );
      expect(
        groupPhotoRefusedByFeatures([
          {
            'state': {
              'm.room.avatar': {'level': 0},
            },
          },
        ]),
        isTrue,
      );
      expect(
        groupPhotoRefusedByFeatures([
          {
            'state': {
              'm.room.avatar': {'level': 2},
            },
          },
        ]),
        isFalse,
      );
      // Nothing listed: the bridge may still carry it.
      expect(
        groupPhotoRefusedByFeatures([
          {
            'state': {
              'm.room.name': {'level': 2},
            },
          },
        ]),
        isFalse,
      );
      expect(groupPhotoRefusedByFeatures(const []), isFalse);
      expect(
        groupPhotoRefusedByFeatures([
          {'state': 'nonsense'},
        ]),
        isFalse,
      );
    });
  });

  group('room avatar content', () {
    test('a picture carries its url and info', () {
      expect(
        roomAvatarContent(
          Uri.parse('mxc://example.org/abc'),
          size: 1200,
          width: 512,
          height: 512,
        ),
        {
          'url': 'mxc://example.org/abc',
          'info': {'mimetype': 'image/png', 'size': 1200, 'w': 512, 'h': 512},
        },
      );
    });

    test('no picture is an empty content', () {
      expect(roomAvatarContent(null), isEmpty);
    });
  });
}
