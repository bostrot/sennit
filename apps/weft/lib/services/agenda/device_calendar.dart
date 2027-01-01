import 'dart:io';

import 'package:add_2_calendar/add_2_calendar.dart' as cal;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_domain/weft_domain.dart';

/// Puts one event into the device's calendar, however this platform does that.
///
/// Phones open the system calendar's event editor prefilled; desktop produces
/// an `.ics` and hands it to the share sheet, which every calendar app takes.
/// [uid] keeps an invitation's own identity in that file; without one, the
/// event gets a uid derived from its title and start. [location] prefills the
/// editor's place on phones. With a [chooserTitle], Android asks which
/// calendar app gets the event, every time, instead of going straight to the
/// default one.
Future<void> addToDeviceCalendar({
  required String title,
  required DateTime start,
  DateTime? end,
  bool allDay = false,
  String? uid,
  String? location,
  String? description,
  String? chooserTitle,
}) async {
  final isMobile =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  final until = end ?? start.add(const Duration(hours: 1));

  Future<File> icsFile() => _writeEventFile(
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    uid: uid,
    location: location,
    description: description,
  );

  // Android goes through Weft's own channel: it *starts* the editor intent
  // rather than asking whether one is visible first — package visibility
  // restricts querying, never starting, and the query is exactly what kept
  // answering "no calendar" on devices that plainly have one.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      final opened = await const MethodChannel('com.bostrot.weft/calendar')
          .invokeMethod<bool>(
            chooserTitle == null ? 'insertEvent' : 'chooseApp',
            {
              'title': title,
              'startMs': start.millisecondsSinceEpoch,
              'endMs': until.millisecondsSinceEpoch,
              'allDay': allDay,
              'location': ?location,
              'description': ?description,
              if (chooserTitle != null) ...{
                'chooserTitle': chooserTitle,
                'icsPath': (await icsFile()).path,
              },
            },
          );
      if (opened == true) return;
    } on Object catch (error) {
      debugPrint('weft: calendar editor did not open: ${error.runtimeType}');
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
        description: description,
      ),
    );
    if (opened) return;
  }

  await _shareEventFile(await icsFile());
}

/// Whether this platform has a way to hand an event to a calendar app the
/// user picks. Not the browser, which can start none.
bool get canOpenInCalendarApp =>
    !kIsWeb && defaultTargetPlatform != TargetPlatform.fuchsia;

/// Hands one event to a calendar app the user picks, to be saved there.
///
/// For apps that keep their own calendar and never read the device's, such
/// as an end-to-end encrypted one: an event in the device calendar does not
/// reach them.
///
/// - Android: the system's app chooser, over every app that has an event
///   editor to prefill and those that only take an `.ics` file.
/// - iOS: the share sheet with the `.ics` file.
/// - Desktop: the `.ics` file opened with its default app.
///
/// [origin] is where the button is, for the iPad's share sheet. Throws when
/// nothing could be opened.
Future<void> openInCalendarApp({
  required String title,
  required DateTime start,
  required String chooserTitle,
  DateTime? end,
  bool allDay = false,
  String? uid,
  String? location,
  String? description,
  Rect? origin,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    return addToDeviceCalendar(
      title: title,
      start: start,
      end: end,
      allDay: allDay,
      uid: uid,
      location: location,
      description: description,
      chooserTitle: chooserTitle,
    );
  }
  final file = await _writeEventFile(
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    uid: uid,
    location: location,
    description: description,
  );
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return _shareEventFile(file, origin: origin);
  }
  if (!await launchUrl(file.uri)) {
    throw const FileSystemException('no app opens calendar files');
  }
}

/// [openInCalendarApp] as a value, for the provider tests replace.
typedef OpenInCalendarApp =
    Future<void> Function({
      required String title,
      required DateTime start,
      required String chooserTitle,
      DateTime? end,
      bool allDay,
      String? uid,
      String? location,
      String? description,
      Rect? origin,
    });

/// Where event files wait for the app that reads them. `CalendarFileProvider`
/// serves this folder and no other (`res/xml/calendar_file_paths.xml`).
Future<Directory> _eventFiles() async =>
    Directory(p.join((await getTemporaryDirectory()).path, 'calendar-events'));

/// Deletes the event files written more than [age] ago. Not sooner: the app
/// they went to may still be waiting for an unlock or a sign-in to read them.
Future<void> removeOldEventFiles({
  Duration age = const Duration(hours: 1),
}) async {
  try {
    final folder = await _eventFiles();
    if (!folder.existsSync()) return;
    final before = DateTime.now().subtract(age);
    await for (final entry in folder.list()) {
      final written = entry.statSync().modified;
      if (!written.isAfter(before)) await entry.delete(recursive: true);
    }
  } on Object catch (error) {
    debugPrint('weft: old event files not removed: ${error.runtimeType}');
  }
}

/// Writes the event as an `.ics` file, in a folder of its own so that a file
/// another app is still reading is never overwritten.
///
/// UTC times, not floating ones — a floating time is read on the receiver's
/// clock — and a uid that is the same for the same event, so handing it over
/// twice updates the entry instead of adding another.
Future<File> _writeEventFile({
  required String title,
  required DateTime start,
  required DateTime? end,
  required bool allDay,
  required String? uid,
  required String? location,
  required String? description,
}) async {
  await removeOldEventFiles();
  final ics = buildIcsEvent(
    uid: uid ?? stableIcsUid(title, start, allDay: allDay),
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    location: location,
    description: description,
  );
  final folder = await (await _eventFiles()).create(recursive: true);
  final own = await folder.createTemp();
  return File(p.join(own.path, 'event.ics')).writeAsString(ics);
}

Future<void> _shareEventFile(File file, {Rect? origin}) =>
    SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/calendar')],
        sharePositionOrigin: origin,
      ),
    );
