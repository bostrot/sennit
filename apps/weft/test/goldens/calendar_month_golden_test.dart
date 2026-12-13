import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_design/weft_design.dart';

import '../support/fake_native_calendar.dart';
import '../support/golden_harness.dart';

/// Goldens for the calendar's month grid: a busy December with today on the
/// 11th, so the frame shows past chips muted and later ones filled, a week
/// off as one bar across two rows, a day with more than fits, the greyed
/// days of November and January, and in Arabic the whole grid mirrored.
void main() {
  setUpAll(loadGoldenFonts);

  final today = DateTime(2026, 12, 11);

  const calendars = [
    DeviceCalendarInfo(id: 'home', name: 'Home', colorHex: '#2E7D32'),
    DeviceCalendarInfo(id: 'work', name: 'Work', colorHex: '#283593'),
    DeviceCalendarInfo(id: 'bins', name: 'Bins', colorHex: '#8D6E63'),
    DeviceCalendarInfo(id: 'friends', name: 'Friends', colorHex: '#C2185B'),
    DeviceCalendarInfo(id: 'kids', name: 'Kids', colorHex: '#F57C00'),
  ];

  var next = 0;
  DeviceEvent at(String calendar, String title, int month, int day, int hour) {
    final start = DateTime(2026, month, day, hour);
    return DeviceEvent(
      id: 'e${next++}',
      calendarId: calendar,
      title: title,
      start: start,
      end: start.add(const Duration(hours: 1)),
    );
  }

  DeviceEvent days(String calendar, String title, DateTime first, int count) =>
      DeviceEvent(
        id: 'e${next++}',
        calendarId: calendar,
        title: title,
        start: first,
        end: DateTime(first.year, first.month, first.day + count),
        allDay: true,
      );

  List<DeviceEvent> december() => [
    at('work', 'Standup', 11, 30, 9),
    at('bins', 'Paper bin', 12, 1, 7),
    at('friends', 'Lunch with Mia', 12, 1, 12),
    at('bins', 'Compost', 12, 2, 7),
    at('work', 'Review', 12, 2, 14),
    at('bins', 'Recycling', 12, 3, 7),
    at('work', 'Planning', 12, 4, 10),
    at('home', 'Dinner', 12, 5, 19),
    at('friends', 'Concert', 12, 6, 20),
    at('bins', 'Paper bin', 12, 7, 7),
    at('work', 'Standup', 12, 7, 9),
    at('work', '1:1', 12, 8, 11),
    at('bins', 'Compost', 12, 9, 7),
    at('work', 'Workshop', 12, 9, 13),
    at('bins', 'General waste', 12, 10, 7),
    at('friends', 'Climbing', 12, 11, 8),
    at('work', 'Standup', 12, 11, 9),
    at('work', 'Retro', 12, 11, 15),
    at('friends', 'Birthday Ana', 12, 13, 15),
    at('kids', 'Nativity play', 12, 14, 10),
    at('work', 'Standup', 12, 14, 9),
    at('home', 'Physio', 12, 14, 17),
    at('bins', 'General waste', 12, 15, 7),
    at('bins', 'Compost', 12, 16, 7),
    for (var h = 7; h < 13; h++) at('work', 'Hand-over $h', 12, 17, h),
    at('work', 'Year end', 12, 18, 16),
    at('friends', 'Christmas market', 12, 18, 18),
    at('kids', 'Swim gala', 12, 19, 9),
    at('friends', 'Party', 12, 20, 20),
    at('bins', 'Paper bin', 12, 21, 7),
    at('home', 'Winter solstice', 12, 21, 16),
    days('work', 'Out of office', DateTime(2026, 12, 23), 12),
    at('bins', 'Recycling', 12, 23, 7),
    at('home', 'Christmas Eve', 12, 24, 18),
    at('home', 'Christmas Day', 12, 25, 12),
    at('home', 'Boxing Day', 12, 26, 12),
    at('bins', 'Compost', 12, 29, 7),
    at('home', 'New Year’s Eve', 12, 31, 20),
    DeviceEvent(
      id: 'ny',
      calendarId: 'home',
      title: 'New Year',
      start: DateTime(2027, 1, 1, 12),
      end: DateTime(2027, 1, 1, 13),
    ),
  ];

  Future<void> frame(
    WidgetTester tester, {
    required WeftThemeMode mode,
    required String suffix,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      CalendarScreen(
        key: ValueKey('${variant.name}_$suffix'),
        initialDay: today,
        today: today,
      ),
      size: const Size(420, 900),
      mode: mode,
      variant: variant,
      stores: stores,
      nativeCalendar: FakeNativeCalendar(
        calendars: calendars,
        events: december(),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('calendar_month_${variant.name}_$suffix.png'),
    );
  }

  testWidgets('the month grid, both themes', (tester) async {
    await frame(tester, mode: WeftThemeMode.light, suffix: 'light');
    await frame(tester, mode: WeftThemeMode.dark, suffix: 'dark');
  });

  testWidgets('the month grid mirrors in Arabic', (tester) async {
    final rtl = weftAccessibilityVariants.firstWhere((v) => v.name == 'rtl');
    await frame(
      tester,
      mode: WeftThemeMode.light,
      suffix: 'light',
      variant: rtl,
    );
    await frame(tester, mode: WeftThemeMode.dark, suffix: 'dark', variant: rtl);
  });
}
