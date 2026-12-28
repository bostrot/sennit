import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

/// A day in the year, with the year it first happened when that is known: a
/// birthday as an address book or the user writes it.
///
/// Stored as `YYYY-MM-DD`, or `--MM-DD` without a year (the vCard form the
/// address books use for a birthday whose year nobody entered).
@immutable
class YearlyDate {
  const YearlyDate(this.month, this.day, {this.year});

  /// `YYYY-MM-DD` or `--MM-DD`, or null for anything that is not a real day.
  /// February 29 is a real day; April 31 is not.
  static YearlyDate? parse(String? raw) {
    final text = raw?.trim() ?? '';
    final match = RegExp(
      r'^(?:(\d{4})|--)-?(\d{1,2})-?(\d{1,2})$',
    ).firstMatch(text);
    if (match == null) return null;
    final year = match[1] == null ? null : int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (month < 1 || month > 12 || day < 1) return null;
    // Checked against a leap year, so February 29 passes without a year.
    if (day > _daysIn(year ?? 2000, month)) return null;
    if (year != null && (year < 1800 || year > 9999)) return null;
    return YearlyDate(month, day, year: year);
  }

  final int month;
  final int day;

  /// The year it first happened — a birth year — or null when unknown.
  final int? year;

  /// The form [parse] reads.
  String encode() {
    String two(int n) => n.toString().padLeft(2, '0');
    return year == null
        ? '--${two(month)}-${two(day)}'
        : '${year.toString().padLeft(4, '0')}-${two(month)}-${two(day)}';
  }

  /// The day it falls on in [inYear], as (month, day).
  ///
  /// February 29 falls on February 28 in a year without one: a birthday is
  /// celebrated before the day it would be missing, not after.
  (int, int) dayIn(int inYear) {
    if (month == 2 && day == 29 && !isLeapYear(inYear)) return (2, 28);
    return (month, day);
  }

  /// How old someone born on this date turns in [inYear], or null without a
  /// year.
  int? ageIn(int inYear) {
    final born = year;
    if (born == null || inYear <= born) return null;
    return inYear - born;
  }

  YearlyDate withYear(int? year) => YearlyDate(month, day, year: year);

  @override
  bool operator ==(Object other) =>
      other is YearlyDate &&
      other.month == month &&
      other.day == day &&
      other.year == year;

  @override
  int get hashCode => Object.hash(month, day, year);

  @override
  String toString() => 'YearlyDate(${encode()})';
}

bool isLeapYear(int year) =>
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);

int _daysIn(int year, int month) => switch (month) {
  2 => isLeapYear(year) ? 29 : 28,
  4 || 6 || 9 || 11 => 30,
  _ => 31,
};

/// A calendar day, without a time or a time zone: what "today" is where the
/// user is.
@immutable
class CalendarDay implements Comparable<CalendarDay> {
  const CalendarDay(this.year, this.month, this.day);

  /// The day [wallClock] is on, read from its fields — a local `DateTime`, or
  /// a `TZDateTime` in any zone.
  CalendarDay.of(DateTime wallClock)
    : year = wallClock.year,
      month = wallClock.month,
      day = wallClock.day;

  final int year;
  final int month;
  final int day;

  /// [days] later (or earlier, negative), across months and years.
  CalendarDay plus(int days) {
    // UTC has no daylight saving, so adding whole days never lands on the
    // wrong date.
    final next = DateTime.utc(year, month, day + days);
    return CalendarDay(next.year, next.month, next.day);
  }

  /// Days from this one to [other]; negative when [other] is earlier.
  int daysUntil(CalendarDay other) => DateTime.utc(
    other.year,
    other.month,
    other.day,
  ).difference(DateTime.utc(year, month, day)).inDays;

  /// `YYYY-MM-DD`.
  String get key {
    String two(int n) => n.toString().padLeft(2, '0');
    return '$year-${two(month)}-${two(day)}';
  }

  @override
  int compareTo(CalendarDay other) => daysUntil(other).sign * -1;

  @override
  bool operator ==(Object other) =>
      other is CalendarDay &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => key;
}

/// The holidays Sennit can send greetings for.
///
/// To add one, add an entry here with the day it falls on in a given year —
/// a fixed date as [christmas] does, or a computed one (Easter, a lunar new
/// year) from the year — and give it a name in `l10n_labels.dart`; the
/// planner, the settings and the prompt pick it up from this list.
enum Holiday {
  christmas('christmas', 'Christmas'),
  newYear('new_year', 'New Year');

  const Holiday(this.id, this.englishName);

  /// What it is stored under.
  final String id;

  /// Its name in the prompt, which is English whatever the app language.
  final String englishName;

  /// The day it falls on in [year].
  CalendarDay dayIn(int year) => switch (this) {
    christmas => CalendarDay(year, 12, 25),
    newYear => CalendarDay(year, 1, 1),
  };

  static Holiday? byId(String id) => values.firstWhereOrNull((h) => h.id == id);
}

/// What a greeting is for.
enum OccasionKind { birthday, holiday }

/// The default time a greeting is prepared: 09:00.
const int kOccasionDefaultMinuteOfDay = 9 * 60;

/// How long after the set time a greeting may still be sent by itself. Later
/// the same day — Sennit was closed, the phone was off — it is only prepared
/// as a draft: a greeting sent hours late looks like what it is.
const Duration kOccasionAutoSendGrace = Duration(hours: 1);

/// What the user chose about occasions and greetings, as one JSON blob in
/// [kOccasionSettingsKey].
@immutable
class OccasionSettings {
  const OccasionSettings({
    this.enabled = true,
    this.minuteOfDay = kOccasionDefaultMinuteOfDay,
    this.autoSend = false,
    this.autoSendChats = const {},
    this.manualOnlyChats = const {},
    this.holidays = const {},
    this.holidayChats = const {},
    this.templates = const {},
  });

  factory OccasionSettings.fromJson(Map<String, Object?>? json) {
    if (json == null) return const OccasionSettings();
    Set<String> strings(Object? raw) =>
        raw is List ? {...raw.whereType<String>()} : const {};
    final minute = json['minuteOfDay'];
    return OccasionSettings(
      enabled: json['enabled'] is bool ? json['enabled']! as bool : true,
      minuteOfDay: minute is int && minute >= 0 && minute < 24 * 60
          ? minute
          : kOccasionDefaultMinuteOfDay,
      autoSend: json['autoSend'] == true,
      autoSendChats: strings(json['autoSendChats']),
      manualOnlyChats: strings(json['manualOnlyChats']),
      holidays: {for (final id in strings(json['holidays'])) ?Holiday.byId(id)},
      holidayChats: strings(json['holidayChats']),
      templates: switch (json['templates']) {
        final Map<String, Object?> raw => {
          for (final MapEntry(:key, :value) in raw.entries)
            if (value is String && value.trim().isNotEmpty) key: value,
        },
        _ => const {},
      },
    );
  }

  /// Whether birthdays and holidays are looked out for at all.
  final bool enabled;

  /// When on the day the greeting is prepared, in minutes after midnight,
  /// local time wherever the user is that day.
  final int minuteOfDay;

  /// Whether greetings are sent by themselves for everyone not in
  /// [manualOnlyChats]. Off, only [autoSendChats] get theirs sent.
  final bool autoSend;

  /// Chat ids whose greetings are sent by themselves although [autoSend] is
  /// off.
  final Set<String> autoSendChats;

  /// Chat ids whose greetings stay drafts although [autoSend] is on.
  final Set<String> manualOnlyChats;

  /// The holidays the user wants greetings for. None until they choose.
  final Set<Holiday> holidays;

  /// The chat ids that get holiday greetings.
  final Set<String> holidayChats;

  /// The user's own templates for greetings written without AI, by
  /// [occasionTemplateId]; an occasion missing here uses the built-in one.
  /// `{name}` is replaced by the first name.
  final Map<String, String> templates;

  /// The user's template for [kind] (and [holiday]), or null.
  String? templateFor(OccasionKind kind, {Holiday? holiday}) =>
      templates[occasionTemplateId(kind, holiday: holiday)];

  /// [text] as the template for [kind], or the built-in one again when null.
  OccasionSettings withTemplate(
    OccasionKind kind, {
    Holiday? holiday,
    String? text,
  }) {
    final id = occasionTemplateId(kind, holiday: holiday);
    final next = {...templates}..remove(id);
    if (text != null && text.trim().isNotEmpty) next[id] = text.trim();
    return copyWith(templates: next);
  }

  /// Whether [chatId]'s greetings are sent by themselves.
  bool sendsAutomatically(String chatId) {
    if (manualOnlyChats.contains(chatId)) return false;
    return autoSend || autoSendChats.contains(chatId);
  }

  /// [chatId] set to send by itself, or not, whatever the global switch says.
  OccasionSettings withChatAutoSend(String chatId, {required bool on}) =>
      copyWith(
        autoSendChats: on
            ? {...autoSendChats, chatId}
            : ({...autoSendChats}..remove(chatId)),
        manualOnlyChats: on
            ? ({...manualOnlyChats}..remove(chatId))
            : (autoSend ? {...manualOnlyChats, chatId} : manualOnlyChats),
      );

  OccasionSettings withHolidayChat(String chatId, {required bool on}) =>
      copyWith(
        holidayChats: on
            ? {...holidayChats, chatId}
            : ({...holidayChats}..remove(chatId)),
      );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'minuteOfDay': minuteOfDay,
    'autoSend': autoSend,
    'autoSendChats': [...autoSendChats]..sort(),
    'manualOnlyChats': [...manualOnlyChats]..sort(),
    'holidays': [
      for (final h in Holiday.values)
        if (holidays.contains(h)) h.id,
    ],
    'holidayChats': [...holidayChats]..sort(),
    if (templates.isNotEmpty) 'templates': templates,
  };

  OccasionSettings copyWith({
    bool? enabled,
    int? minuteOfDay,
    bool? autoSend,
    Set<String>? autoSendChats,
    Set<String>? manualOnlyChats,
    Set<Holiday>? holidays,
    Set<String>? holidayChats,
    Map<String, String>? templates,
  }) => OccasionSettings(
    enabled: enabled ?? this.enabled,
    minuteOfDay: minuteOfDay ?? this.minuteOfDay,
    autoSend: autoSend ?? this.autoSend,
    autoSendChats: autoSendChats ?? this.autoSendChats,
    manualOnlyChats: manualOnlyChats ?? this.manualOnlyChats,
    holidays: holidays ?? this.holidays,
    holidayChats: holidayChats ?? this.holidayChats,
    templates: templates ?? this.templates,
  );

  @override
  bool operator ==(Object other) =>
      other is OccasionSettings &&
      const DeepCollectionEquality().equals(other.toJson(), toJson());

  @override
  int get hashCode => const DeepCollectionEquality().hash(toJson());
}

/// One conversation as the planner sees it.
@immutable
class OccasionTarget {
  const OccasionTarget({
    required this.chatId,
    this.birthday,
    this.holidays = false,
    this.autoSend = false,
    bool? sendBirthday,
    this.samePerson = const {},
    this.wait = false,
  }) : sendBirthday = sendBirthday ?? autoSend;

  final String chatId;

  /// The person's birthday, or null — always null for a group.
  final YearlyDate? birthday;

  /// Whether the chat gets holiday greetings.
  final bool holidays;

  /// Whether its greetings are sent by themselves.
  final bool autoSend;

  /// Whether the greeting for [birthday] is. Not for one out of the address
  /// book until the user said so: it is then prepared as a draft.
  final bool sendBirthday;

  /// Ids of other chats, and of rooms, with the same person. Whoever was
  /// greeted on their birthday in one of them was greeted.
  final Set<String> samePerson;

  /// Whether to leave a birthday greeting for later, as long as it could still
  /// be sent then: it is not certain yet whose it is.
  final bool wait;
}

/// A greeting due for one chat on one day.
@immutable
class DueOccasion {
  const DueOccasion({
    required this.chatId,
    required this.kind,
    required this.day,
    required this.send,
    this.holiday,
    this.age,
  });

  final String chatId;
  final OccasionKind kind;
  final Holiday? holiday;

  /// The day it is for.
  final CalendarDay day;

  /// Whether it may be sent by itself now: the chat sends automatically and
  /// the set time is no more than [kOccasionAutoSendGrace] ago. Otherwise it
  /// is prepared as a draft.
  final bool send;

  /// The age turned, for a birthday whose year is known.
  final int? age;

  /// What the ledger remembers it by. Per day, so it is prepared once however
  /// often the planner runs, on however many devices, and in whichever time
  /// zone the user is when it does.
  String get key => occasionKey(chatId, kind, day, holiday: holiday);

  @override
  bool operator ==(Object other) =>
      other is DueOccasion && other.key == key && other.send == send;

  @override
  int get hashCode => Object.hash(key, send);

  @override
  String toString() => 'DueOccasion($key, send: $send)';
}

String occasionKey(
  String chatId,
  OccasionKind kind,
  CalendarDay day, {
  Holiday? holiday,
}) => '${holiday?.id ?? kind.name}|${day.key}|$chatId';

/// The ledger day a key is for, or null when it cannot be read.
CalendarDay? occasionKeyDay(String key) {
  final parts = key.split('|');
  if (parts.length < 3) return null;
  final date = YearlyDate.parse(parts[1]);
  final year = date?.year;
  if (date == null || year == null) return null;
  return CalendarDay(year, date.month, date.day);
}

/// How long a birthday greeting counts as this year's: well over the time a
/// birthday can move by, well under a year.
const int kBirthdayGreetedDays = 300;

/// What the planner decided at one moment.
@immutable
class OccasionPlan {
  const OccasionPlan({this.due = const [], this.next});

  /// Greetings to prepare now, at most one per chat and occasion per day.
  final List<DueOccasion> due;

  /// The next moment something will be due, as a wall-clock time on the
  /// user's clock; null when nothing is coming within a year.
  final ({CalendarDay day, int minuteOfDay})? next;
}

/// What is due at [now] and when to look again.
///
/// [now] is read by its fields — year, month, day, hour, minute — so it is
/// the user's local wall clock: a plain local `DateTime`, or a `TZDateTime`
/// in the zone the user is in. A greeting is for the occasion's day wherever
/// the user is that day, at [OccasionSettings.minuteOfDay] on their clock.
///
/// Only today counts. A day that went by with Sennit closed is not caught up
/// on later: a greeting for yesterday is late, and a late one is not prepared,
/// let alone sent. Today, once the set time has passed, it is due once —
/// [handled] holds the keys of those already prepared — and may be sent by
/// itself only within [kOccasionAutoSendGrace] of the set time. Nobody gets a
/// second birthday greeting by itself within [kBirthdayGreetedDays], also when
/// the birthday or the chat is another one by then.
OccasionPlan planOccasions({
  required DateTime now,
  required OccasionSettings settings,
  required Iterable<OccasionTarget> targets,
  Set<String> handled = const {},
}) {
  if (!settings.enabled) return const OccasionPlan();
  final today = CalendarDay.of(now);
  final minuteNow = now.hour * 60 + now.minute;
  final passed = minuteNow >= settings.minuteOfDay;
  final lateBy = Duration(minutes: minuteNow - settings.minuteOfDay);
  final onTime = passed && lateBy <= kOccasionAutoSendGrace;
  final targetList = targets.toList(growable: false);

  final due = <DueOccasion>[];
  if (passed) {
    final holidaysToday = [
      for (final h in Holiday.values)
        if (settings.holidays.contains(h) && h.dayIn(today.year) == today) h,
    ];
    for (final target in targetList) {
      final birthday = target.birthday;
      if (birthday != null && _fallsOn(birthday, today)) {
        final occasion = DueOccasion(
          chatId: target.chatId,
          kind: OccasionKind.birthday,
          day: today,
          send:
              target.sendBirthday &&
              onTime &&
              !_greeted(target, today, handled),
          age: birthday.ageIn(today.year),
        );
        final done = [target.chatId, ...target.samePerson].any(
          (chat) =>
              handled.contains(occasionKey(chat, OccasionKind.birthday, today)),
        );
        if (!done && !(onTime && target.wait)) due.add(occasion);
      }
      if (!target.holidays) continue;
      for (final holiday in holidaysToday) {
        final occasion = DueOccasion(
          chatId: target.chatId,
          kind: OccasionKind.holiday,
          holiday: holiday,
          day: today,
          send: target.autoSend && onTime,
        );
        if (!handled.contains(occasion.key)) due.add(occasion);
      }
    }
  }

  // The next day with anything on it, at the set time — today's when that is
  // still to come.
  CalendarDay? nextDay;
  for (var offset = passed ? 1 : 0; offset <= 366; offset++) {
    final day = today.plus(offset);
    if (_anythingOn(day, settings, targetList)) {
      nextDay = day;
      break;
    }
  }
  return OccasionPlan(
    due: due,
    next: nextDay == null
        ? null
        : (day: nextDay, minuteOfDay: settings.minuteOfDay),
  );
}

/// Whether [target] had a birthday greeting in the last
/// [kBirthdayGreetedDays].
bool _greeted(OccasionTarget target, CalendarDay today, Set<String> handled) {
  final ends = [
    for (final chat in [target.chatId, ...target.samePerson]) '|$chat',
  ];
  return handled.any((key) {
    if (!key.startsWith('${OccasionKind.birthday.name}|') ||
        !ends.any(key.endsWith)) {
      return false;
    }
    final day = occasionKeyDay(key);
    return day != null && day.daysUntil(today).abs() < kBirthdayGreetedDays;
  });
}

bool _fallsOn(YearlyDate date, CalendarDay day) {
  final (month, d) = date.dayIn(day.year);
  return month == day.month && d == day.day;
}

bool _anythingOn(
  CalendarDay day,
  OccasionSettings settings,
  List<OccasionTarget> targets,
) {
  final holiday =
      settings.holidays.any((h) => h.dayIn(day.year) == day) &&
      targets.any((t) => t.holidays);
  if (holiday) return true;
  return targets.any((t) => t.birthday != null && _fallsOn(t.birthday!, day));
}

/// One birthday coming up, for the settings list.
typedef UpcomingBirthday = ({String chatId, CalendarDay day, int? age});

/// The birthdays in the next [days] days from [today], soonest first; today's
/// included.
List<UpcomingBirthday> upcomingBirthdays({
  required CalendarDay today,
  required Iterable<OccasionTarget> targets,
  int days = 60,
}) {
  final out = <UpcomingBirthday>[];
  for (final target in targets) {
    final birthday = target.birthday;
    if (birthday == null) continue;
    for (final year in [today.year, today.year + 1]) {
      final (month, d) = birthday.dayIn(year);
      final day = CalendarDay(year, month, d);
      final until = today.daysUntil(day);
      if (until < 0 || until > days) continue;
      out.add((chatId: target.chatId, day: day, age: birthday.ageIn(year)));
      break;
    }
  }
  out.sort((a, b) {
    final byDay = a.day.compareTo(b.day);
    return byDay != 0 ? byDay : a.chatId.compareTo(b.chatId);
  });
  return out;
}

/// What a template is stored under: `birthday`, or the holiday's id.
String occasionTemplateId(OccasionKind kind, {Holiday? holiday}) =>
    switch (kind) {
      OccasionKind.birthday => 'birthday',
      OccasionKind.holiday => holiday?.id ?? 'holiday',
    };

/// [template] with `{name}` filled in. A missing name takes the placeholder
/// out together with the comma that sets it off, before or after it, so
/// "Happy birthday, {name}!" becomes "Happy birthday!" and "{name}，生日快乐！"
/// becomes "生日快乐！".
String fillGreetingTemplate(String template, {String? name}) {
  var text = template;
  if (name == null || name.trim().isEmpty) {
    text = text
        .replaceAll(RegExp(r'\s*[,،，]\s*\{name\}'), '')
        .replaceAll(RegExp(r'\{name\}\s*[,،，]\s*'), '')
        .replaceAll('{name}', '');
  } else {
    text = text.replaceAll('{name}', name.trim());
  }
  return text.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim();
}
