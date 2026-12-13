/// The calendar's month grid: weeks from Monday with ISO week numbers, the
/// events as chips on their days, an event over several days as one bar
/// across them, and what does not fit counted as "+n".
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/features/calendar/month_grid.dart';
import 'package:weft/services/agenda/native_calendar.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  DeviceEvent timed(String id, DateTime start, {int hours = 1}) => DeviceEvent(
    id: id,
    calendarId: 'home',
    title: id,
    start: start,
    end: start.add(Duration(hours: hours)),
  );

  DeviceEvent allDay(String id, DateTime first, int days) => DeviceEvent(
    id: id,
    calendarId: 'work',
    title: id,
    start: first,
    end: DateTime(first.year, first.month, first.day + days),
    allDay: true,
  );

  group('dates', () {
    test('ISO week numbers', () {
      expect(isoWeekNumber(DateTime(2026, 12, 11)), 50);
      expect(isoWeekNumber(DateTime(2026, 12, 28)), 53);
      expect(isoWeekNumber(DateTime(2027, 1, 3)), 53, reason: 'a Sunday');
      expect(isoWeekNumber(DateTime(2027, 1, 4)), 1);
      expect(isoWeekNumber(DateTime(2024, 12, 30)), 1);
    });

    test('weeks start on Monday', () {
      expect(mondayOf(DateTime(2026, 12, 13)), DateTime(2026, 12, 7));
      expect(mondayOf(DateTime(2026, 12, 7)), DateTime(2026, 12, 7));
      expect(mondayOf(DateTime(2026, 12, 1)), DateTime(2026, 11, 30));
    });

    test('an event ending at midnight ends the day before', () {
      final event = allDay('a', DateTime(2026, 12, 23), 3);
      expect(lastDayOf(event), DateTime(2026, 12, 25));
      expect(
        lastDayOf(timed('b', DateTime(2026, 12, 23, 23), hours: 2)),
        DateTime(2026, 12, 24),
      );
    });
  });

  group('layout', () {
    final monday = DateTime(2026, 12, 21);

    test('a bar over several days takes the top lane, the rest go under', () {
      final slots = layoutWeek([
        timed('single', DateTime(2026, 12, 23, 9)),
        allDay('away', DateTime(2026, 12, 23), 5),
        timed('monday', DateTime(2026, 12, 21, 8)),
      ], monday);
      final byId = {for (final s in slots) s.event.id: s};
      expect(byId['away']!.lane, 0);
      expect(byId['away']!.start, 2);
      expect(byId['away']!.span, 5);
      expect(byId['single']!.lane, 1, reason: 'under the bar');
      expect(byId['monday']!.lane, 0, reason: 'no bar over Monday');
    });

    test('a bar from the week before or into the next is cut square', () {
      final slots = layoutWeek([
        allDay('away', DateTime(2026, 12, 19), 12),
      ], monday);
      expect(slots.single.start, 0);
      expect(slots.single.span, 7);
      expect(slots.single.continuesBefore, isTrue);
      expect(slots.single.continuesAfter, isTrue);
    });

    test('events outside the week are left out', () {
      expect(
        layoutWeek([timed('next', DateTime(2026, 12, 28, 9))], monday),
        isEmpty,
      );
    });

    test('what does not fit is counted per day', () {
      final slots = layoutWeek([
        for (var i = 0; i < 5; i++) timed('e$i', DateTime(2026, 12, 22, 8 + i)),
        timed('other', DateTime(2026, 12, 23, 8)),
      ], monday);
      final (:shown, :hidden) = fitWeek(slots, 3);
      // Tuesday: two shown and "+3" in the third lane.
      expect(hidden[1], 3);
      expect(shown.where((s) => s.start == 1), hasLength(2));
      expect(hidden[2], 0);
      expect(shown.where((s) => s.start == 2), hasLength(1));
    });

    test('a bar hidden on a full day is counted on all its days', () {
      final slots = layoutWeek([
        timed('a', DateTime(2026, 12, 21, 8)),
        timed('b', DateTime(2026, 12, 21, 9)),
        allDay('bar', DateTime(2026, 12, 21), 2),
      ], monday);
      // Bar in lane 0; a, b under it on Monday. Two lanes: Monday is full.
      final (:shown, :hidden) = fitWeek(slots, 2);
      expect(hidden[0], 2);
      expect(shown.map((s) => s.event.id), ['bar']);
      expect(hidden[1], 0);
    });
  });

  group('screen', () {
    final today = DateTime(2026, 12, 11);
    late FakeNativeCalendar device;

    setUp(() {
      device = FakeNativeCalendar(
        events: [
          timed('Zahnarzt', DateTime(2026, 12, 11, 9)),
          timed('Grillen', DateTime(2026, 12, 3, 18)),
          allDay('Urlaub', DateTime(2026, 12, 23), 5),
        ],
      );
    });

    Future<void> pump(WidgetTester tester) => pumpWeft(
      tester,
      CalendarScreen(initialDay: today, today: today),
      size: const Size(420, 900),
      stores: WeftStores.inMemory(),
      nativeCalendar: device,
    );

    testWidgets('the month opens as a grid with week numbers', (tester) async {
      await pump(tester);
      expect(find.byType(MonthGrid), findsOneWidget);
      expect(find.text('December'), findsOneWidget);
      expect(find.text('Zahnarzt'), findsOneWidget);
      expect(find.text('Grillen'), findsOneWidget);
      expect(find.text('Urlaub'), findsOneWidget, reason: 'one bar');
      expect(find.text('50'), findsOneWidget);
      expect(find.bySemanticsLabel(en.calendarWeekNumber(50)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap on an event shows it, with Delete', (tester) async {
      await pump(tester);
      await tester.tap(find.text('Zahnarzt'));
      await tester.pumpAndSettle();
      expect(find.text(en.calendarEventDelete), findsOneWidget);
      await tester.tap(find.text(en.calendarEventDelete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.commonDelete));
      await tester.pumpAndSettle();
      expect(device.deleted, ['Zahnarzt']);
      expect(find.text('Zahnarzt'), findsNothing, reason: 'gone from the grid');
    });

    testWidgets('a tap on a day lists its events and offers a new one', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.bySemanticsLabel(RegExp(r'Friday, December 11')));
      await tester.pumpAndSettle();
      expect(find.text('Friday, December 11'), findsOneWidget);
      expect(find.text('Zahnarzt'), findsNWidgets(2), reason: 'grid + sheet');
      expect(find.text(en.calendarNewEvent), findsOneWidget);

      // The event from the list opens its own sheet.
      await tester.tap(find.text('Zahnarzt').last);
      await tester.pumpAndSettle();
      expect(find.text(en.eventSheetOpenApp), findsOneWidget);
    });

    testWidgets('+ opens the calendar app for a new event', (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.bostrot.weft/calendar'),
        (call) async {
          calls.add(call);
          return true;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('com.bostrot.weft/calendar'),
          null,
        ),
      );
      await pump(tester);
      await tester.tap(find.bySemanticsLabel(RegExp(r'Tuesday, December 15')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.calendarNewEvent));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'insertEvent');
      final args = calls.single.arguments as Map;
      expect(
        DateTime.fromMillisecondsSinceEpoch(args['startMs'] as int),
        DateTime(2026, 12, 15, 9),
      );
    });

    testWidgets('scrolling moves the month, and today brings it back', (
      tester,
    ) async {
      await pump(tester);
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, -1500),
        3000,
      );
      await tester.pumpAndSettle();
      expect(find.text('December'), findsNothing);
      await tester.tap(find.byTooltip(en.calendarToday));
      await tester.pumpAndSettle();
      expect(find.text('December'), findsOneWidget);
      expect(find.text('Zahnarzt'), findsOneWidget);
    });

    testWidgets('the grid builds only the weeks in view', (tester) async {
      // A busy calendar: many events a day for a year.
      device.stored.addAll([
        for (var d = 0; d < 365; d++)
          for (var h = 0; h < 8; h++)
            timed('busy $d $h', DateTime(2026, 6, 1 + d, 8 + h)),
      ]);
      await pump(tester);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('busy'), findsWidgets);
      // About six weeks drawn, not a year.
      expect(find.text('+5'), findsWidgets);
      expect(
        find.bySemanticsLabel(RegExp('^Week ')).evaluate().length,
        lessThan(12),
      );
    });
  });
}
