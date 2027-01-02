/// The device calendar screen: the explanation before the system prompt, the
/// way back after a refusal, and the choice of calendars.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/device_calendar_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const tall = Size(500, 1800);

  testWidgets('says why before the system prompt, then lists calendars', (
    tester,
  ) async {
    final calendar = FakeNativeCalendar(accessNow: CalendarAccess.notAsked);
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: WeftStores.inMemory(),
      nativeCalendar: calendar,
    );

    expect(find.textContaining(en.deviceCalendarIntro), findsOneWidget);
    expect(calendar.requests, 0, reason: 'no prompt before the tap');

    await tester.tap(find.text(en.deviceCalendarAllow));
    await tester.pumpAndSettle();

    expect(calendar.requests, 1);
    expect(find.text(en.deviceCalendarGranted), findsOneWidget);
    expect(find.text('Familie'), findsNWidgets(2)); // use + target
    expect(find.text('Holidays'), findsOneWidget); // read-only: use only
    expect(find.textContaining(en.deviceCalendarReadOnly), findsOneWidget);
  });

  testWidgets('"Show in phone calendar" asks only when switched on', (
    tester,
  ) async {
    final calendar = FakeNativeCalendar(accessNow: CalendarAccess.notAsked);
    final stores = WeftStores.inMemory();
    showAdvanced(stores);
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: stores,
      nativeCalendar: calendar,
    );
    expect(find.text(en.deviceCalendarMirrorTitle), findsOneWidget);
    expect(calendar.requests, 0);

    await tester.tap(find.text(en.deviceCalendarMirrorTitle));
    await tester.pumpAndSettle();
    expect(calendar.requests, 1);
    expect(stores.settings.getBool(WeftSettings.calendarMirror), isTrue);
    expect(
      (await calendar.calendars()).where((c) => c.name == 'Sennit'),
      hasLength(1),
    );

    await tester.tap(find.text(en.deviceCalendarMirrorTitle));
    await tester.pumpAndSettle();
    expect(stores.settings.getBool(WeftSettings.calendarMirror), isFalse);
    expect(
      (await calendar.calendars()).where((c) => c.name == 'Sennit'),
      isEmpty,
    );
  });

  testWidgets('write-only access offers the upgrade', (tester) async {
    final calendar = FakeNativeCalendar(accessNow: CalendarAccess.writeOnly);
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: WeftStores.inMemory(),
      nativeCalendar: calendar,
    );
    expect(find.text(en.deviceCalendarWriteOnly), findsOneWidget);
    await tester.tap(find.text(en.deviceCalendarAllowFull));
    await tester.pumpAndSettle();
    expect(find.text(en.deviceCalendarGranted), findsOneWidget);
  });

  testWidgets('a refusal for good points at the system settings', (
    tester,
  ) async {
    final calendar = FakeNativeCalendar(accessNow: CalendarAccess.denied);
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: WeftStores.inMemory(),
      nativeCalendar: calendar,
    );
    expect(find.text(en.deviceCalendarDenied), findsOneWidget);
    await tester.tap(find.text(en.commonSettings));
    await tester.pump();
    expect(calendar.settingsOpened, 1);
    expect(calendar.requests, 0);
  });

  testWidgets('desktop says where its calendars are instead', (tester) async {
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: WeftStores.inMemory(),
      nativeCalendar: FakeNativeCalendar(accessNow: CalendarAccess.unsupported),
    );
    expect(find.text(en.deviceCalendarUnsupported), findsOneWidget);
    expect(find.text(en.deviceCalendarAllow), findsNothing);
  });

  testWidgets('unticking a calendar and choosing a target are saved', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    await pumpWeft(
      tester,
      const DeviceCalendarScreen(),
      size: tall,
      stores: stores,
      nativeCalendar: FakeNativeCalendar(),
    );

    await tester.tap(find.byKey(const ValueKey('use-holidays')));
    await tester.pumpAndSettle();
    expect(NativeCalendarChoice.of(stores.settings).readIds, {'home', 'work'});

    await tester.tap(find.byKey(const ValueKey('target-work')));
    await tester.pumpAndSettle();
    expect(
      stores.settings.getString(WeftSettings.calendarNativeTarget),
      'work',
    );

    // Ticking it again means "all", so a calendar added later is used too.
    await tester.tap(find.byKey(const ValueKey('use-holidays')));
    await tester.pumpAndSettle();
    expect(NativeCalendarChoice.of(stores.settings).readIds, isNull);

    expect(stores.settings.getBool(WeftSettings.calendarNativeForAi), isFalse);
    await tester.scrollUntilVisible(
      find.text(en.integrationsCalendarForAiTitle),
      200,
    );
    await tester.tap(find.text(en.integrationsCalendarForAiTitle));
    await tester.pumpAndSettle();
    expect(stores.settings.getBool(WeftSettings.calendarNativeForAi), isTrue);
  });
}
