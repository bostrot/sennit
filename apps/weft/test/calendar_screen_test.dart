/// The calendar screen: the agenda, the month strip and the day view over the
/// device calendar — a tap shows the event, with "Open in calendar app" and
/// "Delete", and a swipe deletes. The month grid has its own tests in
/// `month_grid_test.dart`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kalender/kalender.dart' show KalenderView;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/settings_paths.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/services/agenda/ics_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_store/weft_store.dart';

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
        event('h', 'Feiertag', dayOffset: 4, calendar: 'holidays'),
      ],
    );
  });

  /// Switches the screen to [label]'s view through its menu.
  Future<void> view(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip(en.calendarView));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  /// The screen in the agenda, where most of these tests start.
  Future<void> pump(WidgetTester tester) async {
    await pumpWeft(
      tester,
      CalendarScreen(initialDay: day),
      size: const Size(420, 900),
      stores: WeftStores.inMemory(),
      nativeCalendar: device,
    );
    await view(tester, en.calendarAgenda);
  }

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
    await view(tester, en.calendarAgenda);
    expect(find.text('Zahnarzt'), findsNothing);
    expect(find.text('Konferenz'), findsOneWidget);
  });

  testWidgets('a tap shows the event, which opens in the calendar app', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Grillen bei Tom'));
    await tester.pumpAndSettle();
    expect(find.text(en.calendarEventDelete), findsOneWidget);
    // A tap stays in Sennit: leaving for the calendar app is the button's
    // job, so back from a mere look never lands in another app.
    expect(device.opened, isEmpty);
    await tester.tap(find.text(en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(device.opened, ['b']);
  });

  Future<void> confirmDelete(WidgetTester tester) async {
    expect(find.text(en.calendarDeleteConfirmTitle), findsOneWidget);
    await tester.tap(find.text(en.commonDelete));
    await tester.pumpAndSettle();
  }

  testWidgets('delete in the sheet removes the event, and Undo puts it back', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Zahnarzt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.calendarEventDelete));
    await tester.pumpAndSettle();
    await confirmDelete(tester);

    expect(device.deleted, ['a']);
    expect(device.stored.where((e) => e.title == 'Zahnarzt'), isEmpty);
    expect(find.text('Zahnarzt'), findsNothing, reason: 'sheet and row gone');
    expect(find.text(en.calendarEventDeleted), findsOneWidget);

    await tester.tap(find.text(en.calendarUndo));
    await tester.pumpAndSettle();
    final back = device.stored.singleWhere((e) => e.title == 'Zahnarzt');
    expect(back.calendarId, 'home');
    expect(back.location, 'Praxis Dr. Weiß');
    expect(find.text('Zahnarzt'), findsOneWidget, reason: 'read again');
  });

  testWidgets('cancelling the question deletes nothing', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Zahnarzt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.calendarEventDelete));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.commonCancel));
    await tester.pumpAndSettle();
    expect(device.deleted, isEmpty);
    expect(device.stored.where((e) => e.title == 'Zahnarzt'), hasLength(1));
  });

  testWidgets('a swipe deletes after asking', (tester) async {
    await pump(tester);
    await tester.drag(find.text('Konferenz'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    await confirmDelete(tester);
    expect(device.deleted, ['c']);
    expect(find.text('Konferenz'), findsNothing);
  });

  testWidgets('in Arabic the swipe runs left to right and asks in Arabic', (
    tester,
  ) async {
    final ar = lookupAppL10n(const Locale('ar'));
    await pumpWeft(
      tester,
      CalendarScreen(initialDay: day),
      size: const Size(420, 900),
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      stores: WeftStores.inMemory(),
      nativeCalendar: device,
    );
    await tester.tap(find.byTooltip(ar.calendarView));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ar.calendarAgenda).last);
    await tester.pumpAndSettle();
    // Right to left, "end to start" is a drag to the right.
    await tester.drag(find.text('Konferenz'), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(find.text(ar.calendarDeleteConfirmTitle), findsOneWidget);
    await tester.tap(find.text(ar.commonDelete));
    await tester.pumpAndSettle();
    expect(device.deleted, ['c']);
    expect(find.text(ar.calendarEventDeleted), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a read-only calendar says why and offers the calendar app', (
    tester,
  ) async {
    await pump(tester);
    await tester.drag(find.text('Feiertag'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text(en.calendarDeleteConfirmTitle), findsNothing);
    expect(find.text('Feiertag'), findsOneWidget, reason: 'no swipe');

    await tester.tap(find.text('Feiertag'));
    await tester.pumpAndSettle();
    expect(find.text(en.calendarReadOnly), findsOneWidget);
    expect(find.text(en.calendarEventDelete), findsNothing);
    await tester.tap(find.text(en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(device.opened, ['h']);
    expect(device.deleted, isEmpty);
  });

  testWidgets('a calendar that keeps the event says so and keeps the row', (
    tester,
  ) async {
    device.ignoreDeletes = true;
    await pump(tester);
    await tester.tap(find.text('Zahnarzt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.calendarEventDelete));
    await tester.pumpAndSettle();
    await confirmDelete(tester);

    expect(find.text(en.calendarDeleteFailed), findsOneWidget);
    expect(find.text(en.calendarEventDeleted), findsNothing);
    expect(find.text('Zahnarzt'), findsOneWidget, reason: 'row kept');
    await tester.tap(find.widgetWithText(SnackBarAction, en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(device.opened, ['a']);
  });

  testWidgets('a repeating event deletes this occurrence, without Undo', (
    tester,
  ) async {
    device.stored.add(
      DeviceEvent(
        id: 'y@1',
        calendarId: 'home',
        title: 'Yoga',
        start: DateTime(day.year, day.month, day.day, 7),
        end: DateTime(day.year, day.month, day.day, 8),
        recurring: true,
      ),
    );
    await pump(tester);
    await tester.tap(find.text('Yoga'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.calendarEventDelete));
    await tester.pumpAndSettle();
    expect(find.textContaining(en.calendarDeleteConfirmOccurrence), findsOne);
    await confirmDelete(tester);
    expect(device.deleted, ['y@1']);
    expect(find.text(en.calendarEventDeleted), findsOneWidget);
    expect(find.text(en.calendarUndo), findsNothing);
  });

  testWidgets('the month strip marks days with events for screen readers', (
    tester,
  ) async {
    await pump(tester);
    final label = find.bySemanticsLabel(RegExp('${today.day}.*1 event'));
    expect(label, findsWidgets);
  });

  testWidgets('the day view draws the day without editing', (tester) async {
    await pump(tester);
    await view(tester, en.calendarDay);
    expect(find.byType(KalenderView), findsOneWidget);
    expect(find.textContaining('Zahnarzt'), findsWidgets);
  });

  testWidgets('without read access it points at the settings', (tester) async {
    device.accessNow = CalendarAccess.writeOnly;
    await pump(tester);
    expect(find.text(en.calendarAccessNeeded), findsOneWidget);
    expect(find.text(en.deviceCalendarTitle), findsOneWidget);
  });

  group('shared (ICS) calendars', () {
    String stamp(DateTime t, {bool date = false}) {
      String two(int n) => n.toString().padLeft(2, '0');
      final d = '${t.year}${two(t.month)}${two(t.day)}';
      return date ? d : '${d}T${two(t.hour)}${two(t.minute)}00';
    }

    // Floating local times, so the events land on the days the test means
    // in whatever zone it runs in.
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    final feed = parseIcs(
      'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n'
      'BEGIN:VEVENT\r\nUID:run\r\nSUMMARY:Lauftreff\r\n'
      'LOCATION:Stadtpark\r\n'
      'DTSTART:${stamp(DateTime(day.year, day.month, day.day, 12))}\r\n'
      'DTEND:${stamp(DateTime(day.year, day.month, day.day, 13))}\r\n'
      'RRULE:FREQ=WEEKLY\r\n'
      'END:VEVENT\r\n'
      // Holiday feeds mark their events free.
      'BEGIN:VEVENT\r\nUID:hol\r\nSUMMARY:Brückentag\r\n'
      'TRANSP:TRANSPARENT\r\n'
      'DTSTART;VALUE=DATE:${stamp(tomorrow, date: true)}\r\n'
      'DTEND;VALUE=DATE:${stamp(tomorrow.add(const Duration(days: 1)), date: true)}\r\n'
      'END:VEVENT\r\n'
      'END:VCALENDAR\r\n',
    );

    Future<void> pumpShared(WidgetTester tester, {String? mode}) async {
      await pumpWeft(
        tester,
        CalendarScreen(initialDay: day),
        size: const Size(420, 900),
        stores: WeftStores.inMemory(),
        nativeCalendar: device,
        sharedCalendar: _FixedShared(feed),
      );
      if (mode != null) await view(tester, mode);
    }

    testWidgets('their events show in the agenda next to the device\'s', (
      tester,
    ) async {
      await pumpShared(tester, mode: en.calendarAgenda);
      expect(find.text('Zahnarzt'), findsOneWidget);
      expect(find.text('Lauftreff'), findsOneWidget);
      expect(find.textContaining('Stadtpark'), findsOneWidget);
      expect(find.text('Brückentag'), findsOneWidget);
    });

    testWidgets('they show in the month grid', (tester) async {
      await pumpShared(tester);
      expect(find.textContaining('Lauftreff'), findsWidgets);
      expect(find.textContaining('Brückentag'), findsWidgets);
    });

    testWidgets('they show in the day view', (tester) async {
      await pumpShared(tester, mode: en.calendarDay);
      expect(find.textContaining('Lauftreff'), findsWidgets);
    });

    testWidgets('their sheet says they are read only, with no buttons', (
      tester,
    ) async {
      await pumpShared(tester, mode: en.calendarAgenda);
      await tester.drag(find.text('Brückentag'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.text(en.calendarDeleteConfirmTitle), findsNothing);

      await tester.tap(find.text('Brückentag'));
      await tester.pumpAndSettle();
      expect(find.text(en.calendarSharedReadOnly), findsOneWidget);
      expect(find.text(en.calendarEventDelete), findsNothing);
      expect(find.text(en.eventSheetOpenApp), findsNothing);
      expect(device.deleted, isEmpty);
    });

    testWidgets('they show without access to the device calendar', (
      tester,
    ) async {
      device.accessNow = CalendarAccess.denied;
      await pumpShared(tester, mode: en.calendarAgenda);
      expect(find.text(en.calendarAccessNeeded), findsNothing);
      expect(find.text('Zahnarzt'), findsNothing);
      expect(find.text('Brückentag'), findsOneWidget);
    });

    testWidgets('one that cannot be read leaves the others, is named, and '
        'loads on Try again', (tester) async {
      var down = true;
      String ics(String title) =>
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:x\r\nSUMMARY:$title\r\n'
          'DTSTART:${stamp(DateTime(day.year, day.month, day.day, 12))}\r\n'
          'DTEND:${stamp(DateTime(day.year, day.month, day.day, 13))}\r\n'
          'END:VEVENT\r\nEND:VCALENDAR\r\n';
      IcsCalendar calendar(String name, http.Response Function() answer) =>
          IcsCalendar(
            url: Uri.parse('https://cal.example/$name.ics'),
            client: MockClient((_) async => answer()),
          );
      await pumpWeft(
        tester,
        CalendarScreen(initialDay: day),
        size: const Size(420, 900),
        stores: WeftStores.inMemory(),
        nativeCalendar: device,
        sharedCalendar: IcsCalendarGroup([
          calendar('a', () => http.Response(ics('Chor'), 200)),
          calendar(
            'b',
            () => down
                ? http.Response('', 503)
                : http.Response(ics('Lauftreff'), 200),
          ),
        ]),
      );
      await view(tester, en.calendarAgenda);
      expect(find.text('Zahnarzt'), findsOneWidget);
      expect(find.text('Chor'), findsOneWidget);
      expect(find.text('Lauftreff'), findsNothing);
      expect(find.text(en.calendarSharedFailed(1)), findsOneWidget);

      down = false;
      await tester.tap(find.text(en.settingsTryAgain));
      await tester.pumpAndSettle();
      expect(find.text('Chor'), findsOneWidget);
      expect(find.text('Lauftreff'), findsOneWidget);
      expect(find.text(en.calendarSharedFailed(1)), findsNothing);
    });

    testWidgets('one that answers late shows once it does', (tester) async {
      final feed =
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:x\r\nSUMMARY:Chor\r\n'
          'DTSTART:${stamp(DateTime(day.year, day.month, day.day, 12))}\r\n'
          'DTEND:${stamp(DateTime(day.year, day.month, day.day, 13))}\r\n'
          'END:VEVENT\r\nEND:VCALENDAR\r\n';
      await pumpWeft(
        tester,
        CalendarScreen(initialDay: day),
        size: const Size(420, 900),
        stores: WeftStores.inMemory(),
        nativeCalendar: device,
        sharedCalendar: IcsCalendar(
          url: Uri.parse('https://cal.example/a.ics'),
          client: MockClient(
            (_) => Future.delayed(
              const Duration(seconds: 8),
              () => http.Response(feed, 200),
            ),
          ),
        ),
        settle: false,
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Chor'), findsNothing);
      await tester.pump(const Duration(seconds: 8));
      await view(tester, en.calendarAgenda);
      expect(find.text('Chor'), findsOneWidget);
    });

    testWidgets('lost links are told, also without calendar access', (
      tester,
    ) async {
      device.accessNow = CalendarAccess.denied;
      await pumpWeft(
        tester,
        CalendarScreen(initialDay: day),
        size: const Size(420, 900),
        stores: WeftStores.inMemory(lostSecrets: {SecretStore.calendarIcsUrl}),
        nativeCalendar: device,
      );
      expect(
        find.text(en.calendarSharedLinksLost(SettingsPaths.integrations(en))),
        findsOneWidget,
      );
    });

    testWidgets('one that cannot be read leaves the device events', (
      tester,
    ) async {
      final failing = _FixedShared(feed)..fail = true;
      await pumpWeft(
        tester,
        CalendarScreen(initialDay: day),
        size: const Size(420, 900),
        stores: WeftStores.inMemory(),
        nativeCalendar: device,
        sharedCalendar: failing,
      );
      await view(tester, en.calendarAgenda);
      expect(find.text('Zahnarzt'), findsOneWidget);
      expect(find.text('Lauftreff'), findsNothing);
    });
  });
}

class _FixedShared implements SharedCalendar {
  _FixedShared(this.events);

  final IcsEventSet events;
  bool fail = false;

  @override
  Future<IcsEventSet> load({bool force = false}) async =>
      fail ? throw const IcsFetchException('down') : events;

  @override
  Future<List<BusyBlock>> busyBetween(DateTime from, DateTime to) async =>
      events.busyBetween(from, to);

  @override
  void dispose() {}
}
