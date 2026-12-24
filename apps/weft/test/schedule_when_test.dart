import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/schedule/when.dart';

/// What "tomorrow at nine" is, worked out by the app.
void main() {
  final berlin = WallClock.named('Europe/Berlin')!;

  /// Thursday, 24 December 2026, 13:00 in Berlin.
  final thursday = DateTime.utc(2026, 12, 24, 12);

  ResolvedMoment when(
    String? day,
    String? time, {
    DateTime? now,
    int? inMinutes,
    String? timeZone,
    DateTime? fallback,
  }) => resolveMoment(
    day: day,
    time: time,
    inMinutes: inMinutes,
    timeZone: timeZone,
    now: now ?? thursday,
    clock: berlin,
    fallback: fallback,
  );

  test('days and times as people say them', () {
    final cases = <(String, String), DateTime>{
      ('morgen', '9'): DateTime.utc(2026, 12, 25, 8),
      ('tomorrow', '09:00'): DateTime.utc(2026, 12, 25, 8),
      ('Übermorgen', '18.30'): DateTime.utc(2026, 12, 26, 17, 30),
      ('Freitag', '9 Uhr'): DateTime.utc(2026, 12, 25, 8),
      ('am Freitag', '9 Uhr 15'): DateTime.utc(2026, 12, 25, 8, 15),
      ('Monday', '9 pm'): DateTime.utc(2026, 12, 28, 20),
      ('heute', '14:00'): DateTime.utc(2026, 12, 24, 13),
      ('mañana', '9:00'): DateTime.utc(2026, 12, 25, 8),
      ('शुक्रवार', '09:00'): DateTime.utc(2026, 12, 25, 8),
      ('星期五', '09:00'): DateTime.utc(2026, 12, 25, 8),
      ('الجمعة', '09:00'): DateTime.utc(2026, 12, 25, 8),
      ('2027-01-02', '00:30'): DateTime.utc(2027, 1, 1, 23, 30),
      ('2.1.', '12:00'): DateTime.utc(2027, 1, 2, 11),
      ('tomorrow', 'noon'): DateTime.utc(2026, 12, 25, 11),
    };
    for (final MapEntry(key: (day, time), :value) in cases.entries) {
      final result = when(day, time);
      expect(result.moment, value, reason: '$day $time: ${result.problem}');
    }
    expect(when('morgen um 9 Uhr', null).moment, cases[('morgen', '9')]);
    expect(when('2026-12-25T09:00', null).moment, cases[('morgen', '9')]);
    expect(when(null, '14:00').moment, cases[('heute', '14:00')]);
    expect(
      when(null, null, inMinutes: 90).moment,
      DateTime.utc(2026, 12, 24, 13, 30),
    );
  });

  test('what is missing or could mean two things is asked about', () {
    for (final (day, time) in const [
      (null, null),
      ('tomorrow', null),
      ('tomorrow', 'in the morning'),
      ('tomorrow', '25:00'),
      ('tomorrow', '13 pm'),
      ('soon', '09:00'),
      ('next week', '09:00'),
      ('3/4/2027', '09:00'),
      ('2027-02-30', '09:00'),
      ('next friday', '09:00'),
      // Another zone than the one that was asked for.
      ('2026-12-25', '09:00Z'),
    ]) {
      final result = when(day, time);
      expect(result.moment, isNull, reason: '$day $time');
      expect(result.problem, isNotEmpty);
    }
    expect(when('2026-12-25T09:00:00+00:00', null).moment, isNull);
    // On a Friday morning "Friday at nine" is today or in a week; in the
    // afternoon it can only be in a week.
    final early = DateTime.utc(2026, 12, 25, 6);
    expect(when('friday', '09:00', now: early).problem, contains('or'));
    expect(
      when('friday', '09:00', now: DateTime.utc(2026, 12, 25, 14)).moment,
      DateTime.utc(2027, 1, 1, 8),
    );
  });

  test('the past is refused, and so is more than a year ahead', () {
    expect(when('today', '09:00').problem, contains('past'));
    expect(when(null, '09:00').problem, contains('already passed'));
    expect(when('2026-12-23', '09:00').problem, contains('past'));
    expect(when(null, null, inMinutes: 0).problem, contains('past'));
    expect(when('2028-01-01', '09:00').problem, contains('year'));
  });

  test('nine o’clock stays nine o’clock when the clocks change', () {
    // Saturday before the clocks go forward, and before they go back.
    expect(
      when('tomorrow', '09:00', now: DateTime.utc(2027, 3, 27, 12)).moment,
      DateTime.utc(2027, 3, 28, 7),
    );
    expect(
      when('tomorrow', '09:00', now: DateTime.utc(2026, 10, 24, 12)).moment,
      DateTime.utc(2026, 10, 25, 8),
    );
    // 02:30 does not exist in the first night and comes twice in the second.
    expect(
      when('tomorrow', '02:30', now: DateTime.utc(2027, 3, 27, 12)).problem,
      contains('does not exist'),
    );
    expect(
      when('tomorrow', '02:30', now: DateTime.utc(2026, 10, 24, 12)).moment,
      DateTime.utc(2026, 10, 25, 0, 30),
    );
  });

  test('the time of another place, and one half of a time changed', () {
    expect(
      when('tomorrow', '09:00', timeZone: 'Asia/Tokyo').moment,
      DateTime.utc(2026, 12, 25),
    );
    expect(when('tomorrow', '09:00', timeZone: 'Mars').problem, isNotNull);
    final before = DateTime.utc(2026, 12, 28, 8);
    expect(
      when('tuesday', null, fallback: before).moment,
      DateTime.utc(2026, 12, 29, 8),
    );
    expect(
      when(null, '18:00', fallback: before).moment,
      DateTime.utc(2026, 12, 28, 17),
    );
  });

  test('a moment is said with its zone', () {
    expect(
      spokenMoment(berlin.read(DateTime.utc(2026, 12, 25, 8))),
      'Friday, 2026-12-25 09:00 (CET, UTC+01:00)',
    );
    expect(
      zoneLabel(berlin.read(DateTime.utc(2027, 7, 1, 8))),
      'CEST, UTC+02:00',
    );
  });

  test('yesterday is past', () {
    for (final day in ['yesterday', 'gestern', 'ayer']) {
      expect(when(day, '09:00').problem, contains('past'));
    }
  });
}
