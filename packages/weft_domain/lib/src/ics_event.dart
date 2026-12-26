import 'dart:convert';

/// Someone named in an iCalendar event: the organizer or an attendee.
///
/// [uri] is a calendar user address (RFC 5545 §3.3.3). Chat people have no
/// mail address, so Matrix users go in as `matrix:u/alice:example.org`
/// (RFC 9420's sibling, the registered `matrix:` scheme) — enough for a strict
/// client to accept the invitation and show who sent it, and honest about
/// where an answer has to go.
class IcsPerson {
  const IcsPerson({required this.uri, this.name});

  /// A calendar user address for a Matrix user id (`@alice:example.org`).
  factory IcsPerson.matrix(String userId, {String? name}) => IcsPerson(
    uri: 'matrix:u/${userId.startsWith('@') ? userId.substring(1) : userId}',
    name: name,
  );

  final String uri;
  final String? name;
}

/// One event as an iCalendar file, written the way strict clients read it.
///
/// Times go out in UTC (`…Z`): a floating time (no zone at all) is read on
/// the *receiver's* clock and lands at the wrong hour for anyone elsewhere.
/// All-day events are dates, which have no zone by definition. Text is
/// escaped and lines are folded at 75 octets per RFC 5545 §3.1.
///
/// [method] `REQUEST` is an invitation, and RFC 5546 requires it to name an
/// [organizer]; without one, strict clients reject it or demote it to a
/// plain publish. Leave [method] null for a file that only adds an event.
String buildIcsEvent({
  required String uid,
  required String title,
  required DateTime start,
  DateTime? end,
  bool allDay = false,
  String? method,
  IcsPerson? organizer,
  List<IcsPerson> attendees = const [],
  int sequence = 0,
  DateTime? stamp,
  String? location,
  String? description,
}) {
  if (method == 'REQUEST' && organizer == null) {
    throw ArgumentError.value(method, 'method', 'REQUEST needs an organizer');
  }
  final until =
      end ??
      (allDay
          ? DateTime(start.year, start.month, start.day + 1)
          : start.add(const Duration(hours: 1)));

  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Sennit//EN',
    'CALSCALE:GREGORIAN',
    if (method != null) 'METHOD:$method',
    'BEGIN:VEVENT',
    'UID:${_text(uid)}',
    'DTSTAMP:${_utc(stamp ?? DateTime.now())}',
    if (allDay) ...[
      'DTSTART;VALUE=DATE:${_date(start)}',
      'DTEND;VALUE=DATE:${_date(until)}',
    ] else ...[
      'DTSTART:${_utc(start)}',
      'DTEND:${_utc(until)}',
    ],
    if (sequence > 0) 'SEQUENCE:$sequence',
    'SUMMARY:${_text(title)}',
    if (location != null && location.isNotEmpty) 'LOCATION:${_text(location)}',
    if (description != null && description.isNotEmpty)
      'DESCRIPTION:${_text(description)}',
    if (organizer != null) 'ORGANIZER${_cn(organizer)}:${organizer.uri}',
    for (final attendee in attendees)
      'ATTENDEE${_cn(attendee)};ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;'
          'RSVP=TRUE:${attendee.uri}',
    'END:VEVENT',
    'END:VCALENDAR',
  ];
  return '${lines.map(_fold).join('\r\n')}\r\n';
}

/// A UID that stays the same for the same event, so exporting it twice
/// updates the calendar entry instead of adding a second one.
///
/// Two 32-bit FNV-1a passes over the title and the start instant: no crypto
/// needed, only stability across runs, devices and the web build, where an
/// int is a double and a 64-bit multiply would lose bits.
String stableIcsUid(String title, DateTime start, {bool allDay = false}) {
  final key = allDay
      ? '$title|${_date(start)}'
      : '$title|${start.toUtc().millisecondsSinceEpoch}';
  final bytes = utf8.encode(key);
  String fnv(int seed) {
    var hash = seed;
    for (final byte in bytes) {
      hash ^= byte;
      // hash * 16777619, spelled in shifts that stay exact on the web.
      hash =
          (hash +
              (hash << 1) +
              (hash << 4) +
              (hash << 7) +
              (hash << 8) +
              (hash << 24)) &
          0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  return 'sennit-${fnv(0x811c9dc5)}${fnv(0x01000193)}@weft.bostrot.com';
}

String _two(int n) => n.toString().padLeft(2, '0');

String _date(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}${_two(t.month)}${_two(t.day)}';

String _utc(DateTime t) {
  final u = t.toUtc();
  return '${_date(u)}T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
}

/// A TEXT value (RFC 5545 §3.3.11): backslash, semicolon, comma and line
/// breaks escaped.
String _text(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,')
    .replaceAll(RegExp(r'\r\n|\r|\n'), r'\n');

/// A quoted CN parameter; quotes cannot be escaped in a parameter, so they go.
String _cn(IcsPerson person) {
  final name = person.name
      ?.replaceAll('"', "'")
      .replaceAll(RegExp(r'[\r\n]'), ' ');
  return name == null || name.isEmpty ? '' : ';CN="$name"';
}

/// Folds [line] at 75 octets, never inside a UTF-8 sequence.
String _fold(String line) {
  final out = StringBuffer();
  var octets = 0;
  for (final rune in line.runes) {
    final size = utf8.encode(String.fromCharCode(rune)).length;
    if (octets + size > 75) {
      out.write('\r\n ');
      octets = 1;
    }
    out.writeCharCode(rune);
    octets += size;
  }
  return out.toString();
}
