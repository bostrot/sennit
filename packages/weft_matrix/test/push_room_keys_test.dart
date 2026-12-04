import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  StoredRoomKey key(String room, String session) =>
      (roomId: room, sessionId: session);

  group('selectPushRoomKeys', () {
    test('takes the newest keys of each listed room', () {
      final stored = [
        key('!a', 'a1'),
        key('!b', 'b1'),
        key('!a', 'a2'),
        key('!a', 'a3'),
        key('!a', 'a4'),
      ];
      final picked = selectPushRoomKeys(
        stored,
        rooms: {'!a', '!b'},
        perRoom: 2,
      );
      expect(picked.map((k) => k.sessionId), ['a4', 'a3', 'b1']);
    });

    test('leaves out rooms the inbox does not list', () {
      final picked = selectPushRoomKeys(
        [key('!left', 'x'), key('!a', 'a1')],
        rooms: {'!a'},
      );
      expect(picked.map((k) => k.sessionId), ['a1']);
    });

    test('stops at the overall limit, newest first', () {
      final stored = [for (var i = 0; i < 10; i++) key('!r$i', 's$i')];
      final picked = selectPushRoomKeys(
        stored,
        rooms: {for (var i = 0; i < 10; i++) '!r$i'},
        max: 3,
      );
      expect(picked.map((k) => k.sessionId), ['s9', 's8', 's7']);
    });

    test('nothing listed, nothing exported', () {
      expect(selectPushRoomKeys([key('!a', 'a1')], rooms: {}), isEmpty);
    });
  });

  test('a key serialises as the extension reads it', () {
    expect(const PushRoomKey(roomId: '!a', export: 'AQ').toJson(), {
      'room': '!a',
      'key': 'AQ',
    });
  });
}
