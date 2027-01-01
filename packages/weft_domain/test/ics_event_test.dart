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

    test('a file for other people names nobody', () {
      final ics = buildIcsEvent(
        uid: 'u',
        title: 'Dinner',
        start: DateTime.utc(2026, 8, 22, 17),
        method: 'PUBLISH',
        stamp: stamp,
      );
      expect(ics, contains('METHOD:PUBLISH\r\n'));
      expect(ics, isNot(contains('ORGANIZER')));
      expect(ics, isNot(contains('ATTENDEE')));
      expect(ics, isNot(contains('VALARM')));
      expect(ics, isNot(contains('SEQUENCE')));
    });

    test('a cancellation has the method, the status and the sequence', () {
      final ics = buildIcsEvent(
        uid: 'u',
        title: 'Dinner',
        start: DateTime.utc(2026, 8, 22, 17),
        method: 'PUBLISH',
        cancelled: true,
        sequence: 90,
        stamp: stamp,
      );
      expect(ics, contains('METHOD:CANCEL\r\n'));
      expect('METHOD'.allMatches(ics), hasLength(1));
      expect(ics, contains('STATUS:CANCELLED\r\n'));
      expect(ics, contains('SEQUENCE:90\r\n'));
    });

    test('an end that is not after the start is not written', () {
      final start = DateTime.utc(2026, 8, 22, 17);
      final timed = buildIcsEvent(
        uid: 'u',
        title: 't',
        start: start,
        end: start,
      );
      expect(timed, contains('DTEND:20260822T180000Z\r\n'));
      final day = DateTime(2026, 12, 24);
      final allDay = buildIcsEvent(
        uid: 'u',
        title: 't',
        start: day,
        end: day,
        allDay: true,
      );
      expect(allDay, contains('DTEND;VALUE=DATE:20261225\r\n'));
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

  test('file names keep the title and lose what a path trips over', () {
    expect(calendarFileName('Dinner'), 'Dinner.ics');
    expect(
      calendarFileName('Müllers Grillfest 🎉'),
      'Müllers Grillfest 🎉.ics',
    );
    expect(calendarFileName('../a/b\\c:"d"\n?'), 'a b c d.ics');
    expect(calendarFileName('invoice\u202Efdp'), 'invoice fdp.ics');
    expect(calendarFileName(' ...  '), 'event.ics');
    expect(calendarFileName('🎉' * 90), '${'🎉' * 60}.ics');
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
