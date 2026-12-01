/// A group chat linked to a device calendar: the link is kept per chat, the
/// header bar shows the calendar's next event, and invitations accepted in the
/// group are saved there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/calendar/group_calendar.dart';
import 'package:weft/services/agenda/invite_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  final now = DateTime.now();

  DeviceEvent event(
    String id,
    String title, {
    required Duration from,
    String calendar = 'home',
    bool cancelled = false,
  }) => DeviceEvent(
    id: id,
    calendarId: calendar,
    title: title,
    start: now.add(from),
    end: now.add(from + const Duration(hours: 1)),
    cancelled: cancelled,
  );

  const family = Chat(
    id: 'family',
    title: 'Familie',
    sources: [ChatSource(roomId: '!family:x', network: ChatNetwork.whatsapp)],
    isGroup: true,
  );

  late FakeNativeCalendar device;
  late WeftStores stores;

  setUp(() {
    stores = WeftStores.inMemory();
    device = FakeNativeCalendar(
      events: [
        event('past', 'Vorbei', from: const Duration(hours: -3)),
        event(
          'off',
          'Abgesagt',
          from: const Duration(hours: 2),
          cancelled: true,
        ),
        event(
          'work',
          'Standup',
          from: const Duration(hours: 1),
          calendar: 'work',
        ),
        event('next', 'Grillen bei Tom', from: const Duration(days: 2)),
        event('later', 'Oma besuchen', from: const Duration(days: 5)),
        event('far', 'Urlaub', from: const Duration(days: 30)),
      ],
    );
  });

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        nativeCalendarProvider.overrideWithValue(device),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('a link is kept per chat, and taken away again', () {
    saveCalendarPin(stores.settings, 'family', 'home');
    saveCalendarPin(stores.settings, 'work-chat', 'work');
    expect(container().read(calendarPinsProvider), {
      'family': 'home',
      'work-chat': 'work',
    });
    saveCalendarPin(stores.settings, 'family', null);
    expect(container().read(calendarPinsProvider), {'work-chat': 'work'});
    expect(WeftSettings.calendarChatPins, startsWith('calendar.'));
  });

  test('the next event comes from the linked calendar only', () async {
    saveCalendarPin(stores.settings, 'family', 'home');
    final next = await container().read(
      groupNextEventProvider('family').future,
    );
    expect(next!.title, 'Grillen bei Tom');
  });

  test('nothing is next for an unlinked chat or without access', () async {
    expect(
      await container().read(groupNextEventProvider('family').future),
      isNull,
    );
    saveCalendarPin(stores.settings, 'family', 'home');
    device.accessNow = CalendarAccess.writeOnly;
    expect(
      await container().read(groupNextEventProvider('family').future),
      isNull,
    );
  });

  test('an invitation accepted in a linked group lands there', () async {
    final calendar = InviteCalendar(
      calendar: device,
      settings: stores.settings,
      targetFor: (calendars) => calendars.first,
    );
    final result = await calendar.save(
      CalendarInvite(uid: 'u1', title: 'Elternabend', start: now),
      calendarId: 'work',
    );
    expect(result.calendarName, 'Work');
    expect(device.stored.last.calendarId, 'work');

    // A read-only calendar cannot take it; the chosen one does.
    await calendar.save(
      CalendarInvite(uid: 'u2', title: 'Ferien', start: now),
      calendarId: 'holidays',
    );
    expect(device.stored.last.calendarId, 'home');
  });

  testWidgets('the header bar shows the next event of a linked group', (
    tester,
  ) async {
    saveCalendarPin(stores.settings, 'family', 'home');
    await pumpWeft(
      tester,
      const Scaffold(body: GroupNextEventBar(chat: family)),
      size: const Size(500, 200),
      stores: stores,
      nativeCalendar: device,
    );
    expect(find.textContaining('Grillen bei Tom'), findsOneWidget);
    expect(find.textContaining('Next:'), findsOneWidget);
  });

  testWidgets('no link, no bar', (tester) async {
    await pumpWeft(
      tester,
      const Scaffold(body: GroupNextEventBar(chat: family)),
      size: const Size(500, 200),
      stores: stores,
      nativeCalendar: device,
    );
    expect(find.textContaining('Next:'), findsNothing);
  });

  testWidgets('the info row links the group to a calendar', (tester) async {
    await pumpWeft(
      tester,
      const Scaffold(body: GroupCalendarTile(chat: family)),
      size: const Size(500, 900),
      stores: stores,
      nativeCalendar: device,
    );
    expect(find.text(en.groupCalendarNone), findsOneWidget);
    await tester.tap(find.text(en.groupCalendarTitle));
    await tester.pumpAndSettle();
    expect(find.text(en.groupCalendarExplain), findsOneWidget);
    // Read-only calendars cannot take invitations, so they are not offered.
    expect(find.byKey(const ValueKey('pin-holidays')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('pin-home')));
    await tester.pumpAndSettle();
    expect(stores.settings.getJson(WeftSettings.calendarChatPins), {
      'family': 'home',
    });
    expect(find.text('Familie'), findsOneWidget);
  });
}
