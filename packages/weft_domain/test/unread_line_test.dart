import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

DateTime _at(int minute) => DateTime.utc(2026, 12, 29, 8, minute);

/// Message number [n] of [room], sent at minute [n].
WeftMessage _m(
  int n, {
  String room = '!a:x',
  bool own = false,
  bool redacted = false,
  bool notice = false,
  int? minute,
}) => WeftMessage(
  eventId: '$room$n',
  roomId: room,
  network: ChatNetwork.signal,
  senderId: own ? '@me:x' : '@anna:x',
  senderName: own ? 'Me' : 'Anna',
  timestamp: _at(minute ?? n),
  kind: MessageKind.text,
  isOwn: own,
  redacted: redacted,
  isNetworkNotice: notice,
  body: 'message $n',
);

ReadPoint _read(int n, {String room = '!a:x', bool timed = true}) =>
    (roomId: room, eventId: '$room$n', at: timed ? _at(n) : null);

String? _line(List<ReadPoint> points, List<WeftMessage> newestFirst) =>
    (UnreadLine(points)..follow(newestFirst)).eventId;

void main() {
  test('goes above the oldest message past the read point', () {
    expect(_line([_read(2)], [_m(4), _m(3), _m(2), _m(1)]), '!a:x3');
    expect(
      _line([_read(2, timed: false)], [_m(4), _m(3), _m(2), _m(1)]),
      '!a:x3',
    );
  });

  test('nothing unread draws none, then or for later arrivals', () {
    final line = UnreadLine([_read(2)])..follow([_m(2), _m(1)]);
    expect(line.eventId, isNull);
    line.follow([_m(3), _m(2), _m(1)]);
    expect(line.eventId, isNull);
  });

  test('no read point known draws none', () {
    expect(_line([], [_m(2), _m(1)]), isNull);
    expect(_line([_read(9, room: '!b:x')], [_m(2), _m(1)]), isNull);
    expect(_line([_read(9, timed: false)], [_m(2), _m(1)]), isNull);
  });

  test('the furthest read point counts', () {
    expect(_line([_read(1), _read(3)], [_m(4), _m(3), _m(2), _m(1)]), '!a:x4');
    // A receipt on something that is no message, further on than one that is.
    expect(
      _line(
        [_read(1), (roomId: '!a:x', eventId: r'$reaction', at: _at(3))],
        [_m(4), _m(3), _m(2), _m(1)],
      ),
      '!a:x4',
    );
  });

  test('a bridge clock behind the read point does not hide a message', () {
    expect(_line([_read(5)], [_m(6, minute: 3), _m(5), _m(4)]), '!a:x6');
  });

  test('own, deleted and network lines are not what is new', () {
    expect(
      _line(
        [_read(1)],
        [
          _m(5),
          _m(4, own: true),
          _m(3, redacted: true),
          _m(2, notice: true),
          _m(1),
        ],
      ),
      '!a:x5',
    );
    expect(_line([_read(1)], [_m(2, own: true), _m(1)]), isNull);
  });

  test('waits for an older message, and moves up with the history', () {
    final line = UnreadLine([_read(2)])..follow([_m(5), _m(4)]);
    expect(line.eventId, isNull);
    line.follow([_m(5), _m(4), _m(3), _m(2), _m(1)]);
    expect(line.eventId, '!a:x3');
  });

  test('an empty list settles nothing', () {
    final line = UnreadLine([_read(1)])..follow(const []);
    line.follow([_m(2), _m(1)]);
    expect(line.eventId, '!a:x2');
  });

  test('stays put when messages arrive, or the newest unread is deleted', () {
    final line = UnreadLine([_read(1)])..follow([_m(3), _m(2), _m(1)]);
    line.follow([_m(5), _m(4, own: true), _m(3), _m(2), _m(1)]);
    expect(line.eventId, '!a:x2');
    line.follow([_m(5), _m(2), _m(1)]);
    expect(line.eventId, '!a:x2');
  });

  test('a merged chat goes by each room of its own', () {
    WeftMessage b(int n) => _m(n, room: '!b:x');
    expect(
      _line(
        [_read(4), _read(1, room: '!b:x')],
        [b(5), _m(4), b(3), _m(2), b(1)],
      ),
      '!b:x3',
    );
  });
}
