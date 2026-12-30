/// Handing an event to a calendar app the user picks: what each platform is
/// given, and that the file it is given goes away again.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/agenda/device_calendar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const calendar = MethodChannel('com.bostrot.weft/calendar');
  const sharing = MethodChannel('dev.fluttercommunity.plus/share');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final start = DateTime.utc(2027, 1, 9, 18);

  late Directory temp;
  late List<MethodCall> calls;
  late bool found;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('weft-calendar-app');
    calls = [];
    found = true;
    messenger
      ..setMockMethodCallHandler(paths, (_) async => temp.path)
      ..setMockMethodCallHandler(calendar, (call) async {
        calls.add(call);
        return found;
      })
      ..setMockMethodCallHandler(sharing, (call) async {
        calls.add(call);
        return 'done';
      });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    for (final channel in [paths, calendar, sharing]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    temp.deleteSync(recursive: true);
  });

  Future<void> open() => openInCalendarApp(
    title: 'Board games',
    start: start,
    end: start.add(const Duration(hours: 2)),
    uid: 'weft-1@weft.bostrot.com',
    location: 'Main St 1',
    description: 'Bring snacks',
    chooserTitle: 'Open in calendar app',
    origin: const Rect.fromLTWH(1, 2, 48, 48),
  );

  test('Android: the chooser gets the fields and the file', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await open();
    final call = calls.single;
    expect(call.method, 'chooseApp');
    final arguments = call.arguments as Map;
    expect(arguments['title'], 'Board games');
    expect(arguments['startMs'], start.millisecondsSinceEpoch);
    expect(
      arguments['endMs'],
      start.add(const Duration(hours: 2)).millisecondsSinceEpoch,
    );
    expect(arguments['allDay'], isFalse);
    expect(arguments['location'], 'Main St 1');
    expect(arguments['description'], 'Bring snacks');
    expect(arguments['chooserTitle'], 'Open in calendar app');
    final file = File(arguments['icsPath'] as String);
    // The one folder CalendarFileProvider serves.
    expect(p.isWithin(p.join(temp.path, 'calendar-events'), file.path), isTrue);
    final ics = file.readAsStringSync();
    expect(ics, contains('UID:weft-1@weft.bostrot.com'));
    expect(ics, contains('DTSTART:20270109T180000Z'));
    expect(ics, contains('DTEND:20270109T200000Z'));
    expect(ics, contains('SUMMARY:Board games'));
    expect(ics, contains('LOCATION:Main St 1'));
    expect(ics, contains('DESCRIPTION:Bring snacks'));
  });

  test('Android: the share sheet when no calendar app is there', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    found = false;
    await open();
    expect(calls.map((c) => c.method), ['chooseApp', isNot('chooseApp')]);
  });

  test('Android: without a chooser the default editor opens', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await addToDeviceCalendar(title: 'Board games', start: start);
    expect(calls.single.method, 'insertEvent');
    expect((calls.single.arguments as Map).keys, isNot(contains('icsPath')));
    expect(temp.listSync(), isEmpty);
  });

  test('iPhone: the share sheet gets the file, from the button', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await open();
    final arguments = calls.single.arguments as Map;
    expect(arguments['mimeTypes'], ['text/calendar']);
    expect((arguments['paths'] as List).single, endsWith('.ics'));
    expect(arguments['originWidth'], 48);
  });

  test('event files go after an hour, newer ones stay', () async {
    final folder = Directory(p.join(temp.path, 'calendar-events'))
      ..createSync();
    final old = File(p.join(folder.path, 'old.ics'))
      ..writeAsStringSync('x')
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
    final fresh = File(p.join(folder.path, 'fresh.ics'))
      ..writeAsStringSync('x');
    await removeOldEventFiles();
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);

    await removeOldEventFiles(age: Duration.zero);
    expect(folder.listSync(), isEmpty);
  });
}
