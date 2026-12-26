import 'dart:convert';

/// One event as an iCalendar file, written the way strict clients read it.
/// Every `.ics` Sennit makes comes from here.
///
/// Times go out in UTC (`…Z`): a floating time (no zone at all) is read on
/// the *receiver's* clock and lands at the wrong hour for anyone elsewhere.
/// All-day events are dates, which have no zone by definition. Text is
/// escaped and lines are folded at 75 octets per RFC 5545 §3.1.
///
/// The file names nobody: chat people have no calendar address, and a Matrix
/// id or a phone number is not the reader's business. So it is never a
/// `METHOD:REQUEST`, which has to name an organizer.
///
/// [method] `PUBLISH` marks a file sent to other people; leave it null for
/// one the user opens themselves. [cancelled] calls the event off
/// (`METHOD:CANCEL`, `STATUS:CANCELLED`). A changed event keeps its [uid] and
/// goes out with a higher [sequence].
String buildIcsEvent({
  required String uid,
  required String title,
  required DateTime start,
  DateTime? end,
  bool allDay = false,
  String? method,
  bool cancelled = false,
  int sequence = 0,
  DateTime? stamp,
  String? location,
  String? description,
}) {
  // The end is exclusive and has to be after the start.
  final until = end != null && end.isAfter(start)
      ? end
      : allDay
      ? DateTime(start.year, start.month, start.day + 1)
      : start.add(const Duration(hours: 1));

  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Sennit//EN',
    'CALSCALE:GREGORIAN',
    if (cancelled) 'METHOD:CANCEL' else if (method != null) 'METHOD:$method',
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
    if (cancelled) 'STATUS:CANCELLED',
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

/// The file name of an event's `.ics`: its [title] without what a file
/// system, a path or a shell would trip over, and short enough for every
/// network.
///
/// The receiving Sennit compares names made here to tell an invitation's own
/// file from any other, so the same title must always give the same name.
String calendarFileName(String title) {
  final safe = title
      // Separators, reserved characters, controls, and the marks that turn
      // the reading direction, which can disguise an extension.
      .replaceAll(
        RegExp(
          r'[\\/:*?"<>|\x00-\x1F\x7F\u200E\u200F\u202A-\u202E\u2066-\u2069]',
        ),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ');
  final short = String.fromCharCodes(
    safe.runes.take(60),
  ).replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  return '${short.isEmpty ? 'event' : short}.ics';
}

String _two(int n) => n.toString().padLeft(2, '0');

String _date(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}${_two(t.month)}${_two(t.day)}';

String _utc(DateTime t) {
  final u = t.toUtc();
  return '${_date(u)}T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
}

/// A TEXT value (RFC 5545 §3.3.11): backslash, semicolon, comma and line
/// breaks escaped. Other control characters may not be in a file at all.
String _text(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,')
    .replaceAll(RegExp(r'\r\n|\r|\n'), r'\n')
    .replaceAll(RegExp(r'[\x00-\x08\x0B-\x1F\x7F]'), '');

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
