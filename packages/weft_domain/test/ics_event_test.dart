import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  final stamp = DateTime.utc(2026, 12, 1, 18);

  String unfold(String ics) => ics.replaceAll('\r\n ', '');

  group('buildIcsEvent', () {
    test('times go out in UTC, never floating', () {
      final ics = buildIcsEvent(
        uid: 'u1@weft.bostrot.com',
        title: 'Dinner',
        start: DateTime.utc(2026, 8, 22, 17, 30),
        end: DateTime.utc(2026, 8, 22, 19),
        stamp: stamp,
      );
      expect(ics, contains('DTSTART:20260822T173000Z\r\n'));
      expect(ics, contains('DTEND:20260822T190000Z\r\n'));
      expect(ics, contains('UID:u1@weft.bostrot.com\r\n'));
      expect(ics, contains('DTSTAMP:20261201T180000Z\r\n'));
      expect(ics, isNot(contains('METHOD')));
      expect(ics, endsWith('END:VCALENDAR\r\n'));
    });

    test('a local time is converted, not relabelled', () {
      final local = DateTime(2026, 8, 22, 19, 30);
      final ics = buildIcsEvent(
        uid: 'u',
        title: 't',
        start: local,
        stamp: stamp,
      );
      final utc = local.toUtc();
      final hh = utc.hour.toString().padLeft(2, '0');
      expect(ics, contains('T${hh}3000Z'));
    });

    test('all-day events are dates with an exclusive end', () {
      final ics = buildIcsEvent(
        uid: 'u',
        title: 'Holiday',
        start: DateTime(2026, 12, 24),
        allDay: true,
        stamp: stamp,
      );
      expect(ics, contains('DTSTART;VALUE=DATE:20261224\r\n'));
      expect(ics, contains('DTEND;VALUE=DATE:20261225\r\n'));
    });

    test('a REQUEST names its organizer and attendees', () {
      final ics = buildIcsEvent(
        uid: 'u',
        title: 'Dinner',
        start: DateTime.utc(2026, 8, 22, 17),
        method: 'REQUEST',
        organizer: IcsPerson.matrix('@alice:example.org', name: 'Alice'),
        attendees: [IcsPerson.matrix('@bob:example.org', name: 'Bob "B"')],
        stamp: stamp,
      );
      final flat = unfold(ics);
      expect(flat, contains('METHOD:REQUEST\r\n'));
      expect(
        flat,
        contains('ORGANIZER;CN="Alice":matrix:u/alice:example.org\r\n'),
      );
      expect(
        flat,
        contains(
          'ATTENDEE;CN="Bob \'B\'";ROLE=REQ-PARTICIPANT;'
          'PARTSTAT=NEEDS-ACTION;RSVP=TRUE:matrix:u/bob:example.org\r\n',
        ),
      );
    });

    test('a REQUEST without an organizer is refused', () {
      expect(
        () => buildIcsEvent(
          uid: 'u',
          title: 't',
          start: DateTime.utc(2026),
          method: 'REQUEST',
        ),
        throwsArgumentError,
      );
    });

    test('text is escaped and long lines are folded at 75 octets', () {
      final title = 'Grillen, bei Tom; mit \\ Backslash\nund Zeile ${'ä' * 60}';
      final ics = buildIcsEvent(
        uid: 'u',
        title: title,
        start: DateTime.utc(2026),
        stamp: stamp,
      );
      for (final line in ics.split('\r\n')) {
        expect(line.codeUnits.length, lessThanOrEqualTo(75));
        expect(
          // UTF-8 octets, which is what the limit is about.
          Uri.encodeFull(line).replaceAll(RegExp('%..'), '.').length,
          lessThanOrEqualTo(75),
        );
      }
      expect(
        unfold(ics),
        contains(r'SUMMARY:Grillen\, bei Tom\; mit \\ Backslash\nund Zeile '),
      );
    });
  });

  test('place and description go in, and stay out when there are none', () {
    final full = buildIcsEvent(
      uid: 'u',
      title: 'Dinner',
      start: DateTime.utc(2026),
      location: 'Main St 1, Springfield',
      description: 'Bring salad;\nand bread',
    );
    expect(full, contains(r'LOCATION:Main St 1\, Springfield'));
    expect(full, contains(r'DESCRIPTION:Bring salad\;\nand bread'));
    final bare = buildIcsEvent(
      uid: 'u',
      title: 'Dinner',
      start: DateTime.utc(2026),
    );
    expect(bare, isNot(contains('LOCATION')));
    expect(bare, isNot(contains('DESCRIPTION')));
  });

  group('stableIcsUid', () {
    test('the same event gets the same uid', () {
      final start = DateTime.utc(2026, 8, 22, 17, 30);
      expect(stableIcsUid('Dinner', start), stableIcsUid('Dinner', start));
      expect(
        stableIcsUid('Dinner', start),
        matches(RegExp(r'^sennit-[0-9a-f]{16}@weft\.bostrot\.com$')),
      );
    });

    test('a different title or time gets a different uid', () {
      final start = DateTime.utc(2026, 8, 22, 17, 30);
      final uid = stableIcsUid('Dinner', start);
      expect(stableIcsUid('Lunch', start), isNot(uid));
      expect(
        stableIcsUid('Dinner', start.add(const Duration(minutes: 1))),
        isNot(uid),
      );
    });
  });
}
