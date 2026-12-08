/// The device calendar layer: what it reads, what it keeps out of prompts,
/// and how the user's choice of calendars is applied.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/agenda/ics_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';

void main() {
  final monday = DateTime(2026, 12, 7);

  DeviceEvent event(
    String id,
    int fromHour,
    int toHour, {
    String calendar = 'home',
    bool busy = true,
    bool cancelled = false,
  }) => DeviceEvent(
    id: id,
    calendarId: calendar,
    title: 'Zahnarzt $id',
    start: monday.add(Duration(hours: fromHour)),
    end: monday.add(Duration(hours: toHour)),
    busy: busy,
    cancelled: cancelled,
  );

  group('invite links', () {
    test('a uid survives the trip through the event url', () {
      const uid = 'weft-1764612345@weft.bostrot.com';
      final url = inviteLinkUrl(uid);
      expect(url, startsWith('sennit://invite/'));
      expect(inviteUidFromUrl(url), uid);
    });

    test('an event Sennit did not write has no invite uid', () {
      expect(inviteUidFromUrl(null), isNull);
      expect(inviteUidFromUrl('https://meet.example/abc'), isNull);
      expect(event('a', 9, 10).inviteUid, isNull);
    });
  });

  group('busy times', () {
    test(
      'free and cancelled events do not block time, touching ones merge',
      () {
        final busy = busyFromDeviceEvents([
          event('a', 9, 10),
          event('b', 10, 11),
          event('c', 12, 13, busy: false),
          event('d', 14, 15, cancelled: true),
        ]);
        expect(busy, hasLength(1));
        expect(busy.single.start, monday.add(const Duration(hours: 9)));
        expect(busy.single.end, monday.add(const Duration(hours: 11)));
      },
    );

    test('a busy block carries no title', () {
      // BusyBlock has no field for one; this pins that it stays that way
      // for what the device calendar hands the AI.
      final block = event('a', 9, 10).busyBlock;
      expect(block.toString(), isNot(contains('Zahnarzt')));
    });

    test('without read access the device calendar is never busy', () async {
      final calendar = FakeNativeCalendar(
        accessNow: CalendarAccess.writeOnly,
        events: [event('a', 9, 10)],
      );
      final busy = await NativeBusyCalendar(
        calendar,
      ).busyBetween(monday, monday.add(const Duration(days: 1)));
      expect(busy, isEmpty);
    });

    test('only the chosen calendars count', () async {
      final calendar = FakeNativeCalendar(
        events: [
          event('a', 9, 10),
          event('b', 12, 13, calendar: 'work'),
        ],
      );
      final busy = await NativeBusyCalendar(
        calendar,
        calendarIds: {'work'},
      ).busyBetween(monday, monday.add(const Duration(days: 1)));
      expect(busy.single.start, monday.add(const Duration(hours: 12)));
    });

    test('shared and device calendars answer as one', () async {
      final device = NativeBusyCalendar(
        FakeNativeCalendar(events: [event('a', 9, 10)]),
      );
      final shared = _FixedBusy([
        BusyBlock(
          start: monday.add(const Duration(hours: 10)),
          end: monday.add(const Duration(hours: 12)),
        ),
      ]);
      final busy = await BusyCalendarGroup([
        device,
        shared,
      ]).busyBetween(monday, monday.add(const Duration(days: 1)));
      expect(busy.single.start, monday.add(const Duration(hours: 9)));
      expect(busy.single.end, monday.add(const Duration(hours: 12)));
    });

    test('the AI section names times and never titles', () async {
      final now = monday.add(const Duration(hours: 8));
      final section = await calendarContextFor(
        calendar: NativeBusyCalendar(
          FakeNativeCalendar(events: [event('a', 9, 10)]),
        ),
        enabled: true,
        transcript: const ['Anna: are you free monday at 9?'],
        clock: () => now,
      );
      expect(section, isNotNull);
      expect(section, isNot(contains('Zahnarzt')));
    });
  });

  group('which calendar', () {
    const calendars = FakeNativeCalendar.defaultCalendars;

    test('unset reads everything and writes to the primary', () {
      const choice = NativeCalendarChoice();
      expect(calendars.every((c) => choice.reads(c.id)), isTrue);
      expect(choice.targetIn(calendars)!.id, 'home');
    });

    test('a chosen target wins while it exists and takes writes', () {
      expect(
        const NativeCalendarChoice(targetId: 'work').targetIn(calendars)!.id,
        'work',
      );
      // Gone, or read-only: back to the primary.
      expect(
        const NativeCalendarChoice(targetId: 'gone').targetIn(calendars)!.id,
        'home',
      );
      expect(
        const NativeCalendarChoice(
          targetId: 'holidays',
        ).targetIn(calendars)!.id,
        'home',
      );
    });

    test('a synced calendar beats a primary one kept on the phone', () {
      // A phone maker's local "My calendar" comes first and Android calls it
      // primary, like the Google account's own calendar.
      const phone = [
        DeviceCalendarInfo(
          id: '1',
          name: 'My calendar',
          account: 'My calendar',
          accountType: 'LOCAL',
          localOnly: true,
          primary: true,
        ),
        DeviceCalendarInfo(
          id: '2',
          name: 'Holidays in Germany',
          account: 'me@gmail.example',
          accountType: 'com.google',
          readOnly: true,
        ),
        DeviceCalendarInfo(
          id: '3',
          name: 'Family',
          account: 'me@gmail.example',
          accountType: 'com.google',
        ),
        DeviceCalendarInfo(
          id: '4',
          name: 'me@gmail.example',
          account: 'me@gmail.example',
          accountType: 'com.google',
          primary: true,
        ),
      ];
      expect(const NativeCalendarChoice().targetIn(phone)!.id, '4');
      // Without the primary, any synced one before the local calendar.
      expect(
        const NativeCalendarChoice().targetIn([
          for (final c in phone)
            if (c.id != '4') c,
        ])!.id,
        '3',
      );
      // Only local calendars: the primary one of those.
      expect(const NativeCalendarChoice().targetIn([phone.first])!.id, '1');
      // What the user picked still wins.
      expect(
        const NativeCalendarChoice(targetId: '1').targetIn(phone)!.id,
        '1',
      );
    });

    test('only Android local accounts count as kept on the phone', () {
      expect(isLocalAccountType('LOCAL'), isTrue);
      expect(isLocalAccountType('local'), isTrue);
      expect(isLocalAccountType('com.google'), isFalse);
      expect(isLocalAccountType(null), isFalse);
    });

    test('no writable calendar means no target', () {
      expect(
        const NativeCalendarChoice().targetIn([
          const DeviceCalendarInfo(id: 'x', name: 'X', readOnly: true),
        ]),
        isNull,
      );
    });

    test('the choice round-trips through settings, and stays local', () {
      final stores = WeftStores.inMemory();
      NativeCalendarChoice.saveReadIds(stores.settings, {'work', 'home'});
      NativeCalendarChoice.saveTarget(stores.settings, 'work');
      final choice = NativeCalendarChoice.of(stores.settings);
      expect(choice.readIds, {'home', 'work'});
      expect(choice.targetId, 'work');
      expect(choice.reads('holidays'), isFalse);

      NativeCalendarChoice.saveReadIds(stores.settings, null);
      expect(NativeCalendarChoice.of(stores.settings).readIds, isNull);

      for (final key in [
        WeftSettings.calendarNativeRead,
        WeftSettings.calendarNativeTarget,
        WeftSettings.calendarNativeForAi,
      ]) {
        expect(key, startsWith('calendar.'));
      }
    });
  });
}

class _FixedBusy implements BusyCalendar {
  _FixedBusy(this.blocks);

  final List<BusyBlock> blocks;

  @override
  Future<List<BusyBlock>> busyBetween(DateTime from, DateTime to) async =>
      blocks;
}
