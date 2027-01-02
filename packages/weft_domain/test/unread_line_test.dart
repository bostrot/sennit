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
  bool auto = false,
  ChatNetwork network = ChatNetwork.signal,
  int? minute,
}) => WeftMessage(
  eventId: '$room$n',
  roomId: room,
  network: network,
  senderId: own ? '@me:x' : '@anna:x',
  senderName: own ? 'Me' : 'Anna',
  timestamp: _at(minute ?? n),
  kind: MessageKind.text,
  isOwn: own,
  isAutoReply: auto,
  redacted: redacted,
  isNetworkNotice: notice,
  body: 'message $n',
);

EventPoint _point(int n, {String room = '!a:x', bool timed = true}) =>
    (eventId: '$room$n', at: timed ? _at(n) : null);

/// [room] read up to message [n].
RoomRead _read(int n, {String room = '!a:x', bool timed = true}) => RoomRead(
  room,
  readTo: [_point(n, room: room, timed: timed)],
);

/// The room marked unread from message [n].
RoomRead _from(int n, {bool timed = false}) =>
    RoomRead('!a:x', unreadFrom: _point(n, timed: timed));

String? _line(List<RoomRead> rooms, List<WeftMessage> newestFirst) =>
    (UnreadLine(rooms)..follow(newestFirst)).eventId;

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
    expect(
      _line(
        [
          RoomRead('!a:x', readTo: [_point(1), _point(3)]),
        ],
        [_m(4), _m(3), _m(2), _m(1)],
      ),
      '!a:x4',
    );
    // A receipt on something that is no message, further on than one that is.
    expect(
      _line(
        [
          RoomRead(
            '!a:x',
            readTo: [_point(1), (eventId: r'$reaction', at: _at(3))],
          ),
        ],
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
          _m(4, own: true, auto: true),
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

  group('an own message', () {
    test('means that what came before it was read', () {
      expect(_line([_read(1)], [_m(3, own: true), _m(2), _m(1)]), isNull);
      expect(
        _line([_read(1)], [_m(4), _m(3, own: true), _m(2), _m(1)]),
        '!a:x4',
      );
    });

    test('does not when a machine wrote it', () {
      expect(
        _line([_read(1)], [_m(3, own: true, auto: true), _m(2), _m(1)]),
        '!a:x2',
      );
    });

    test('goes for its own room only', () {
      expect(
        _line(
          [_read(1), _read(2, room: '!b:x')],
          [_m(4, own: true), _m(3, room: '!b:x'), _m(2, room: '!b:x'), _m(1)],
        ),
        '!b:x3',
      );
    });

    test('sent during the visit leaves the line where it is', () {
      final line = UnreadLine([_read(1)])..follow([_m(2), _m(1)]);
      line.follow([_m(3, own: true), _m(2), _m(1)]);
      expect(line.eventId, '!a:x2');
    });
  });

  group('marked unread from a message', () {
    test('the line goes above it, whatever was answered since', () {
      expect(
        _line([_from(2)], [_m(4), _m(3, own: true), _m(2), _m(1)]),
        '!a:x2',
      );
    });

    test('waits until the message is loaded when nothing dates it', () {
      final line = UnreadLine([_from(2)])..follow([_m(5), _m(4)]);
      expect(line.eventId, isNull);
      expect(line.isFurtherBack, isTrue);
      // An arrival is not what it waits for.
      line.follow([_m(6), _m(5), _m(4)]);
      expect(line.eventId, isNull);
      line.follow([_m(6), _m(5), _m(4), _m(3), _m(2), _m(1)]);
      expect(line.eventId, '!a:x2');
      expect(line.isFurtherBack, isFalse);
    });

    test('goes by the time when the message is gone', () {
      final line = UnreadLine([_from(2, timed: true)]);
      line.follow([_m(4), _m(3), _m(1)]);
      expect(line.eventId, '!a:x3');
      expect(line.isFurtherBack, isFalse);
    });
  });

  group('marked unread from a message the list leaves out', () {
    final all = [_m(5), _m(4), _m(3), _m(2), _m(1)];
    final shown = [_m(5), _m(4), _m(2), _m(1)];

    test('the line goes to the next one, by the time of the loaded one', () {
      final line = UnreadLine([_from(3)])..follow(shown, loaded: all);
      expect(line.eventId, '!a:x4');
      expect(line.isFurtherBack, isFalse);
    });

    test('also when it loads without changing the list', () {
      final line = UnreadLine([_from(3)])..follow(shown, loaded: shown);
      expect(line.eventId, isNull);
      expect(line.isFurtherBack, isTrue);
      line.follow(shown, loaded: all);
      expect(line.eventId, '!a:x4');
    });

    test('one that never turns up can be given up, and still turn up', () {
      final line = UnreadLine([_from(3)])
        ..follow([_m(5), _m(4)])
        ..giveUp();
      expect(line.isFurtherBack, isFalse);
      line.follow(all);
      expect(line.eventId, '!a:x3');
    });

    test('one whose time is known is not given up', () {
      final line = UnreadLine([_from(3, timed: true)])
        ..follow([_m(5), _m(4)])
        ..giveUp();
      expect(line.isFurtherBack, isTrue);
    });
  });

  test('a read point neither loaded nor dated settles nothing', () {
    final line = UnreadLine([_read(2, timed: false)])..follow([_m(5), _m(4)]);
    expect(line.eventId, isNull);
    line.follow([_m(5), _m(4), _m(3), _m(2), _m(1)]);
    expect(line.eventId, '!a:x3');
  });

  test('nor does it in a merged chat with older messages of another room', () {
    final other = _m(1, room: '!b:x');
    for (final room in [_read(2, timed: false), _from(3)]) {
      final line = UnreadLine([room, _read(1, room: '!b:x')])
        ..follow([_m(5), _m(4), other]);
      expect(line.eventId, isNull);
      line.follow([_m(5), _m(4), other, _m(3, minute: 0), _m(2, minute: 0)]);
      expect(line.eventId, '!a:x3');
    }
  });

  group('a room without a read point', () {
    WeftMessage b(int n, {bool own = false}) =>
        _m(n, room: '!b:x', own: own, network: ChatNetwork.sms);

    test('has as many new messages as it says are waiting', () {
      expect(
        _line(
          [_read(4), const RoomRead('!b:x', waiting: 2)],
          [b(6), _m(5), _m(4), b(3), b(2), _m(1)],
        ),
        '!b:x3',
      );
      expect(
        _line(
          [_read(4), const RoomRead('!b:x')],
          [b(6), _m(5), _m(4), b(3), _m(1)],
        ),
        '!a:x5',
      );
    });

    test('goes on counting in older messages, not in arrivals', () {
      final line = UnreadLine([const RoomRead('!b:x', waiting: 3)])
        ..follow([b(6), b(5)]);
      expect(line.eventId, isNull);
      expect(line.isFurtherBack, isTrue);
      line.follow([b(7), b(6), b(5)]);
      line.follow([b(7), b(6), b(5), b(4), b(3), b(2)]);
      expect(line.eventId, '!b:x4');
    });

    test('an answer in it says it was read, but not a text message', () {
      expect(
        _line(
          [const RoomRead('!a:x', waiting: 2)],
          [_m(4), _m(3, own: true), _m(2), _m(1)],
        ),
        '!a:x4',
      );
      // Sennit's own automatic replies carry no mark there.
      expect(
        _line(
          [const RoomRead('!b:x', waiting: 2)],
          [b(4), b(3, own: true), b(2), b(1)],
        ),
        '!b:x2',
      );
    });
  });

  test('a late message with an older time does not move the line', () {
    final line = UnreadLine([_read(2)])..follow([_m(5), _m(4), _m(2), _m(1)]);
    expect(line.eventId, '!a:x4');
    line.follow([_m(5), _m(4), _m(3), _m(2), _m(1)]);
    expect(line.eventId, '!a:x4');
    // Nor does it start one.
    final none = UnreadLine([_read(2)])..follow([_m(2), _m(1)]);
    none.follow([_m(3, minute: 1), _m(2), _m(1)]);
    none.follow([_m(3, minute: 1), _m(2), _m(1), _m(0)]);
    expect(none.eventId, isNull);
  });

  test('when its message is deleted it goes to the next unread one', () {
    final messages = [_m(4), _m(3), _m(2), _m(1)];
    final line = UnreadLine([_read(1)])..follow(messages);
    expect(line.eventId, '!a:x2');
    line.follow([_m(4), _m(3), _m(2, redacted: true), _m(1)]);
    expect(line.eventId, '!a:x3');
    line.follow([_m(4), _m(1)]);
    expect(line.eventId, '!a:x4');
    line.follow([_m(1)]);
    expect(line.eventId, isNull);
  });

  test('a deleted read point leaves the line where it is', () {
    final line = UnreadLine([_read(2, timed: false)])
      ..follow([_m(3), _m(2), _m(1)]);
    line.follow([_m(3), _m(1), _m(0)]);
    expect(line.eventId, '!a:x3');
  });

  test('all there is being new leaves no line, and says where to go', () {
    final line = UnreadLine([_read(1)])..follow([_m(4), _m(3)]);
    expect(line.eventId, isNull);
    expect(line.oldestUnread, '!a:x3');
    expect(line.isFurtherBack, isTrue);
  });
}
