import 'dart:io';

import 'package:add_2_calendar/add_2_calendar.dart' as cal;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:weft_domain/weft_domain.dart';

/// Puts one event into the device's calendar, however this platform does that.
///
/// Phones open the system calendar's event editor prefilled; desktop produces
/// an `.ics` and hands it to the share sheet, which every calendar app takes.
/// [uid] keeps an invitation's own identity in that file; without one, the
/// event gets a uid derived from its title and start. [location] prefills the
/// editor's place on phones.
Future<void> addToDeviceCalendar({
  required String title,
  required DateTime start,
  DateTime? end,
  bool allDay = false,
  String? uid,
  String? location,
}) async {
  final isMobile =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  final until = end ?? start.add(const Duration(hours: 1));

  // Android goes through Weft's own channel: it *starts* the editor intent
  // rather than asking whether one is visible first — package visibility
  // restricts querying, never starting, and the query is exactly what kept
  // answering "no calendar" on devices that plainly have one.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      final opened = await const MethodChannel('com.bostrot.weft/calendar')
          .invokeMethod<bool>('insertEvent', {
            'title': title,
            'startMs': start.millisecondsSinceEpoch,
            'endMs': until.millisecondsSinceEpoch,
            'allDay': allDay,
            'location': ?location,
          });
      if (opened == true) return;
    } on Object catch (error) {
      debugPrint('weft: calendar editor did not open: $error');
    }
    // No calendar app at all: fall through to the .ics share sheet.
  } else if (isMobile) {
    final opened = await cal.Add2Calendar.addEvent2Cal(
      cal.Event(
        title: title,
        startDate: start,
        endDate: until,
        allDay: allDay,
        location: location,
      ),
    );
    if (opened) return;
  }

  // UTC times, not floating ones — a floating time is read on the
  // receiver's clock — and a uid that is the same for the same event, so
  // sharing it twice updates the entry instead of adding another.
  final ics = buildIcsEvent(
    uid: uid ?? stableIcsUid(title, start, allDay: allDay),
    title: title,
    start: start,
    end: end,
    allDay: allDay,
  );
  final dir = await getTemporaryDirectory();
  final file = File(p.join(dir.path, 'weft-event.ics'));
  await file.writeAsString(ics);
  await SharePlus.instance.share(
    ShareParams(files: [XFile(file.path, mimeType: 'text/calendar')]),
  );
}
