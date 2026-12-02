/// The calendar screen: the agenda, the month strip and the day view over the
/// device calendar — read-only, with a tap opening the system calendar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kalender/kalender.dart' show KalenderView;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  final today = DateTime.now();
  final day = DateTime(today.year, today.month, today.day);

  DeviceEvent event(
    String id,
    String title, {
    int dayOffset = 0,
    int hour = 10,
    int hours = 1,
    String calendar = 'home',
    String? url,
    bool allDay = false,
    bool cancelled = false,
  }) {
    final start = DateTime(day.year, day.month, day.day + dayOffset, hour);
    return DeviceEvent(
      id: id,
      calendarId: calendar,
      title: title,
      start: allDay ? DateTime(start.year, start.month, start.day) : start,
      end: allDay
          ? DateTime(start.year, start.month, start.day + 1)
          : start.add(Duration(hours: hours)),
      allDay: allDay,
      url: url,
      location: id == 'a' ? 'Praxis Dr. Weiß' : null,
      cancelled: cancelled,
    );
  }

  late FakeNativeCalendar device;

  setUp(() {
    device = FakeNativeCalendar(
      events: [
        event('a', 'Zahnarzt', hour: 9),
        event(
          'b',
          'Grillen bei Tom',
          dayOffset: 2,
          hour: 18,
          url: inviteLinkUrl('weft-1@weft.bostrot.com'),
        ),
        event('c', 'Konferenz', dayOffset: 3, calendar: 'work', allDay: true),
        event('d', 'Abgesagt', dayOffset: 1, cancelled: true),
      ],
    );
  });

  Future<void> pump(WidgetTester tester) => pumpWeft(
    tester,
    CalendarScreen(initialDay: day),
    size: const Size(420, 900),
    stores: WeftStores.inMemory(),
    nativeCalendar: device,
  );

  testWidgets('the agenda lists what is coming, by day', (tester) async {
    await pump(tester);
    expect(find.text('Zahnarzt'), findsOneWidget);
    expect(find.textContaining('Praxis Dr. Weiß'), findsOneWidget);
    expect(find.text('Grillen bei Tom'), findsOneWidget);
    expect(find.text('Konferenz'), findsOneWidget);
    expect(find.text('Abgesagt'), findsNothing, reason: 'cancelled');
    // Only the invitation carries the chat mark.
    expect(find.byTooltip(en.calendarFromChat), findsOneWidget);
  });

  testWidgets('only the chosen calendars show', (tester) async {
    final stores = WeftStores.inMemory();
    stores.settings.setJson('calendar.native_read', {
      'ids': ['work'],
    });
    await pumpWeft(
      tester,
      CalendarScreen(initialDay: day),
      size: const Size(420, 900),
      stores: stores,
      nativeCalendar: device,
    );
    expect(find.text('Zahnarzt'), findsNothing);
    expect(find.text('Konferenz'), findsOneWidget);
  });

  testWidgets('a tap opens the event in the system calendar', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Grillen bei Tom'));
    await tester.pump();
    expect(device.opened, ['b']);
  });

  testWidgets('the month strip marks days with events for screen readers', (
    tester,
  ) async {
    await pump(tester);
    final label = find.bySemanticsLabel(RegExp('${today.day}.*1 event'));
    expect(label, findsWidgets);
  });

  testWidgets('the day view draws the day read-only', (tester) async {
    await pump(tester);
    await tester.tap(find.text(en.calendarDay));
    await tester.pumpAndSettle();
    expect(find.byType(KalenderView), findsOneWidget);
    expect(find.textContaining('Zahnarzt'), findsWidgets);
  });

  testWidgets('without read access it points at the settings', (tester) async {
    device.accessNow = CalendarAccess.writeOnly;
    await pump(tester);
    expect(find.text(en.calendarAccessNeeded), findsOneWidget);
    expect(find.text(en.deviceCalendarTitle), findsOneWidget);
  });
}
