import 'package:flutter/foundation.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/date_symbols.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// The clock on the wall of one place.
///
/// The app's own zone is the device's; a named one is there for "nine
/// o'clock in Tokyo", and for tests that cannot move the machine.
@immutable
class WallClock {
  const WallClock._(this._location);

  /// The device's own time zone.
  static const WallClock device = WallClock._(null);

  /// The zone called [name] in the IANA database, or null when there is none.
  static WallClock? named(String name) {
    if (!_ready) {
      tzdata.initializeTimeZones();
      _ready = true;
    }
    final location = tz.timeZoneDatabase.locations[name.trim()];
    return location == null ? null : WallClock._(location);
  }

  static bool _ready = false;

  final tz.Location? _location;

  /// The moment the clock shows these numbers. Not checked: around a clock
  /// change it is some moment near them.
  DateTime at(int year, int month, int day, [int hour = 0, int minute = 0]) {
    final location = _location;
    return location == null
        ? DateTime(year, month, day, hour, minute)
        : tz.TZDateTime(location, year, month, day, hour, minute);
  }

  /// What this clock shows at [moment].
  DateTime read(DateTime moment) {
    final location = _location;
    return location == null
        ? moment.toLocal()
        : tz.TZDateTime.from(moment, location);
  }
}

/// "CET, UTC+01:00": the zone [local] is in, for a card and for a model.
String zoneLabel(DateTime local) {
  final offset = local.timeZoneOffset;
  final minutes = offset.inMinutes.abs();
  final utc = minutes == 0
      ? 'UTC'
      : 'UTC${offset.isNegative ? '-' : '+'}'
            '${(minutes ~/ 60).toString().padLeft(2, '0')}:'
            '${(minutes % 60).toString().padLeft(2, '0')}';
  final name = local.timeZoneName;
  return name.isEmpty || name == 'UTC' || name.startsWith(RegExp('[+-]'))
      ? utc
      : '$name, $utc';
}

/// "Friday, 2026-12-25 09:00 (CET, UTC+01:00)", for a model or a program.
String spokenMoment(DateTime moment) {
  final local = moment is tz.TZDateTime ? moment : moment.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  // Without DateFormat: a program may ask before the app has loaded any
  // language.
  return '${_englishDays[local.weekday - 1]}, '
      '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)} (${zoneLabel(local)})';
}

const List<String> _englishDays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

/// A moment worked out from what somebody said, or why there is none.
@immutable
class ResolvedMoment {
  const ResolvedMoment.at(DateTime this.moment) : problem = null;
  const ResolvedMoment.unclear(String this.problem) : moment = null;

  final DateTime? moment;

  /// What to ask or tell the user, in words for a model.
  final String? problem;
}

/// The furthest ahead a message can be scheduled, as in the date picker.
const Duration kScheduleHorizon = Duration(days: 365);

/// Works out the moment meant by [day] ("morgen", "friday", "2026-12-25")
/// and [time] ("09:00", "9 Uhr", "9 pm"), or by [inMinutes].
///
/// The arithmetic is here and not with the model: models are bad at which
/// date Friday is, and do not know when the clocks change. What could mean
/// two moments is not guessed. [fallback] fills in for the half that is
/// missing when an existing time is being changed.
ResolvedMoment resolveMoment({
  String? day,
  String? time,
  int? inMinutes,
  String? timeZone,
  required DateTime now,
  WallClock clock = WallClock.device,
  DateTime? fallback,
}) {
  const ask = ResolvedMoment.unclear;
  final zone = timeZone?.trim() ?? '';
  if (zone.isNotEmpty) {
    final named = WallClock.named(zone);
    if (named == null) {
      return ask(
        'There is no time zone of that name. Leave time_zone out for the '
        "user's own time, or ask which place they mean.",
      );
    }
    clock = named;
  }
  var dayText = _plain(day);
  var timeText = _plain(time);

  if (inMinutes != null) {
    if (dayText.isNotEmpty || timeText.isNotEmpty) {
      return ask('Pass either in_minutes, or day and time, not both.');
    }
    if (inMinutes <= 0) {
      return ask('That time is in the past. Ask for a new one.');
    }
    final moment = now.add(Duration(minutes: inMinutes));
    return inMinutes > kScheduleHorizon.inMinutes
        ? ask(_tooFar)
        : ResolvedMoment.at(moment.toUtc());
  }

  // "2026-12-25T09:00", and "tomorrow at 9:00" in the wrong field.
  if (timeText.isEmpty && dayText.isNotEmpty) {
    final iso = RegExp(r'^(\d{4}-\d{2}-\d{2})[t ](\S+)$').firstMatch(dayText);
    final both = RegExp(
      r'^(.*?\D)(?:\s(?:um|at|a las|a la|à|às|as|@|,))?\s+'
      r'(\d{1,2}(?::\d{2}|\s*(?:am|pm|uhr|h\b))\S*(?:\s*uhr)?)$',
    ).firstMatch(dayText);
    if (iso != null) {
      dayText = iso[1]!;
      timeText = iso[2]!;
    } else if (both != null) {
      dayText = both[1]!.trim();
      timeText = both[2]!;
    }
  }
  final before = fallback == null ? null : clock.read(fallback);
  if (dayText.isEmpty && timeText.isEmpty) {
    return ask('No day and no time was given. Ask the user when.');
  }

  final int hour;
  final int minute;
  if (timeText.isEmpty) {
    if (before == null) {
      return ask('No clock time was given. Ask the user at what time.');
    }
    (hour, minute) = (before.hour, before.minute);
  } else {
    final read = _readTime(timeText);
    if (read == null) {
      return ask(
        '"time" must be a clock time like 09:00 or 18:30, without a zone. If '
        'the user did not say one, ask them.',
      );
    }
    (hour, minute) = read;
  }

  final today = clock.read(now);
  final List<(int, int, int)> days;
  if (dayText.isEmpty) {
    days = [
      before == null
          ? (today.year, today.month, today.day)
          : (before.year, before.month, before.day),
    ];
  } else {
    final read = _readDay(dayText, today);
    if (read == null) {
      return ask(
        '"day" must be today, tomorrow, a weekday, or a date like 2026-12-25. '
        'If it is not clear which day the user means, ask them.',
      );
    }
    days = read;
  }

  final moments = <DateTime>[];
  String? gap;
  for (final (year, month, date) in days) {
    final moment = _exact(clock, year, month, date, hour, minute);
    if (moment == null) {
      gap =
          'That clock time does not exist on that day, because the clocks go '
          'forward then. Ask the user for another time.';
    } else if (moment.isAfter(now)) {
      moments.add(moment);
    }
  }
  if (moments.isEmpty) {
    if (gap != null) return ask(gap);
    return ask(
      dayText.isEmpty && before == null
          ? 'That time has already passed today. Ask the user which day they '
                'mean.'
          : 'That time is in the past. Nothing can be scheduled for it. Ask '
                'the user for a new one.',
    );
  }
  if (moments.length > 1) {
    return ask(
      'That could be ${moments.map(spokenMoment).join(' or ')}. Ask the user '
      'which one, then pass it as a date.',
    );
  }
  final moment = moments.single;
  if (moment.difference(now) > kScheduleHorizon) return ask(_tooFar);
  return ResolvedMoment.at(moment.toUtc());
}

const String _tooFar =
    'That is more than a year ahead, further than Sennit schedules.';

/// The moment [clock] shows these numbers; the first one when the clocks go
/// back over them, null when they go forward over them.
DateTime? _exact(
  WallClock clock,
  int year,
  int month,
  int day,
  int hour,
  int minute,
) {
  bool shows(DateTime moment) {
    final read = clock.read(moment);
    return read.year == year &&
        read.month == month &&
        read.day == day &&
        read.hour == hour &&
        read.minute == minute;
  }

  final moment = clock.at(year, month, day, hour, minute);
  if (!shows(moment)) return null;
  // Lord Howe moves by half an hour, everywhere else by a whole one.
  for (final back in const [Duration(hours: 1), Duration(minutes: 30)]) {
    final earlier = moment.subtract(back);
    if (shows(earlier)) return earlier;
  }
  return moment;
}

String _plain(String? text) => (text ?? '')
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'[.,]$'), '');

(int, int)? _readTime(String text) {
  if (const {'noon', 'midday', 'mittag', 'mittags'}.contains(text)) {
    return (12, 0);
  }
  final match = RegExp(
    r'^(?:um |at )?(\d{1,2})(?:[:.](\d{2}))?(?::\d{2})?\s*'
    r'(am|pm|a\.m|p\.m|uhr|h)?(?:\s*(\d{2}))?$',
  ).firstMatch(text);
  if (match == null) return null;
  var hour = int.parse(match[1]!);
  final half = match[3]?.replaceAll('.', '');
  // "9 Uhr 30".
  final after = match[4];
  if (after != null && (match[2] != null || (half != 'uhr' && half != 'h'))) {
    return null;
  }
  final minute = int.parse(match[2] ?? after ?? '0');
  if (half == 'am' || half == 'pm') {
    if (hour < 1 || hour > 12) return null;
    hour = hour % 12 + (half == 'pm' ? 12 : 0);
  }
  return hour > 23 || minute > 59 ? null : (hour, minute);
}

const Map<String, int> _dayWords = {
  // Only to say that it is past.
  'yesterday': -1, 'gestern': -1, 'ayer': -1, 'hier': -1, 'ontem': -1, //
  '昨天': -1, 'أمس': -1,
  'today': 0, 'heute': 0, 'hoy': 0, "aujourd'hui": 0, 'aujourd’hui': 0, //
  'hoje': 0, 'आज': 0, '今天': 0, 'اليوم': 0,
  'tomorrow': 1, 'morgen': 1, 'mañana': 1, 'manana': 1, 'demain': 1, //
  'amanhã': 1, 'amanha': 1, 'कल': 1, '明天': 1, 'غدا': 1, 'غدًا': 1, 'غداً': 1,
  'day after tomorrow': 2, 'the day after tomorrow': 2, 'übermorgen': 2, //
  'uebermorgen': 2, 'pasado mañana': 2, 'après-demain': 2,
  'depois de amanhã': 2, 'परसों': 2, '后天': 2, 'بعد غد': 2,
};

/// The languages whose weekdays are understood: the app's own.
const List<String> _languages = [
  'en', 'de', 'es', 'fr', 'pt', 'hi', 'zh', 'ar', //
];

/// Weekday names to `DateTime.weekday`.
final Map<String, int> _weekdays = () {
  final symbols = dateTimeSymbolMap().cast<String, DateSymbols>();
  return {
    for (final language in _languages)
      for (final names in [
        symbols[language]?.WEEKDAYS,
        symbols[language]?.STANDALONEWEEKDAYS,
        symbols[language]?.SHORTWEEKDAYS,
      ])
        // Sunday first there, last here.
        if (names != null)
          for (final (i, name) in names.indexed)
            name.toLowerCase().replaceAll(RegExp(r'\.$'), ''): i == 0 ? 7 : i,
  };
}();

/// The days [text] can mean, or null when it is none.
List<(int, int, int)>? _readDay(String text, DateTime today) {
  (int, int, int) ahead(int days) {
    // In UTC, where every day has 24 hours.
    final day = DateTime.utc(today.year, today.month, today.day + days);
    return (day.year, day.month, day.day);
  }

  if (_dayWords[text] case final days?) return [ahead(days)];

  final date = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(text);
  if (date != null) {
    return _date(int.parse(date[1]!), int.parse(date[2]!), int.parse(date[3]!));
  }
  // The German way, with or without the year.
  final german = RegExp(
    r'^(\d{1,2})\.\s?(\d{1,2})\.?(\d{4})?$',
  ).firstMatch(text);
  if (german != null) {
    final (day, month) = (int.parse(german[1]!), int.parse(german[2]!));
    if (german[3] case final year?) return _date(int.parse(year), month, day);
    final passed =
        month < today.month || (month == today.month && day < today.day);
    return _date(today.year + (passed ? 1 : 0), month, day);
  }

  final named = text.replaceFirst(
    RegExp(r'^(?:on|this|am|diesen|kommenden|coming|el|este|le|ce) '),
    '',
  );
  final weekday = _weekdays[named];
  if (weekday != null) {
    final days = (weekday - today.weekday) % 7;
    // Said on a Friday, "Friday" is today or in a week. Whichever of them
    // has passed is dropped later.
    return days == 0 ? [ahead(0), ahead(7)] : [ahead(days)];
  }
  final next = RegExp(
    r'^(?:next|nächsten|nächster|naechsten|nächste) (.+)$',
  ).firstMatch(text);
  if (_weekdays[next?[1]] case final weekday?) {
    // The coming one for some, the one after it for others.
    final days = (weekday - today.weekday) % 7;
    return days == 0 ? [ahead(7)] : [ahead(days), ahead(days + 7)];
  }
  return null;
}

/// The day, or null for one the calendar does not have.
List<(int, int, int)>? _date(int year, int month, int day) {
  final date = DateTime.utc(year, month, day);
  return date.year == year && date.month == month && date.day == day
      ? [(year, month, day)]
      : null;
}
