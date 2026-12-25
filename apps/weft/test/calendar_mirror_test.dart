/// The "Sennit" calendar in the phone's calendar store: entries to provider
/// rows and back, updates, deletes, and never a duplicate — and the rest of
/// Sennit reading the phone without it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/agenda/calendar_mirror.dart';
import 'package:weft/services/agenda/ics_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';

void main() {
  final now = DateTime(2026, 12, 6, 12);
  final start = DateTime(2026, 12, 12, 19);

  MirrorEntry entry({
    String key = 'invite:a',
    String title = 'Grillen bei Tom',
    DateTime? at,
    bool tentative = true,
  }) => MirrorEntry(
    key: key,
    title: title,
    start: at ?? start,
    end: (at ?? start).add(const Duration(hours: 1)),
    tentative: tentative,
  );

  DeviceEvent row(String id, MirrorEntry entry, {String calendarId = 'own'}) =>
      DeviceEvent(
        id: id,
        calendarId: calendarId,
        title: entry.title,
        start: entry.start,
        end: entry.end,
        url: mirrorLinkUrl(entry.key),
      );

  group('planMirror', () {
    test('an entry becomes a row with its key in the URL', () {
      final plan = planMirror(desired: [entry()], existing: const []);
      expect(plan.creates.single.key, 'invite:a');
      final draft = plan.creates.single.draft;
      expect(draft.url, mirrorLinkUrl('invite:a'));
      expect(mirrorKeyFromUrl(draft.url), 'invite:a');
      expect(draft.inviteUid, isNull, reason: 'not the user-saved event');
      expect(draft.tentative, isTrue);
    });

    test('a row that shows its entry is left alone', () {
      final e = entry();
      final plan = planMirror(
        desired: [e],
        existing: [row('1', e)],
        signatures: {e.key: e.signature},
      );
      expect(plan.isEmpty, isTrue);
    });

    test('a moved entry updates its row in place', () {
      final before = entry();
      final after = entry(at: start.add(const Duration(days: 1)));
      final plan = planMirror(
        desired: [after],
        existing: [row('1', before)],
        signatures: {before.key: before.signature},
      );
      expect(plan.creates, isEmpty);
      expect(plan.deletes, isEmpty);
      expect(plan.updates.single.id, '1');
      expect(plan.updates.single.entry.start, after.start);
    });

    test('a change only the signature sees still updates', () {
      final before = entry();
      final answered = entry(tentative: false);
      final plan = planMirror(
        desired: [answered],
        existing: [row('1', before)],
        signatures: {before.key: before.signature},
      );
      expect(plan.updates.single.id, '1');
    });

    test('a row whose entry is gone is deleted', () {
      final plan = planMirror(desired: const [], existing: [row('1', entry())]);
      expect(plan.deletes, ['1']);
    });

    test('a key held twice keeps one row', () {
      final e = entry();
      final plan = planMirror(
        desired: [e],
        existing: [row('1', e), row('2', e)],
        signatures: {e.key: e.signature},
      );
      expect(plan.creates, isEmpty);
      expect(plan.deletes, ['2']);
    });

    test('an entry listed twice is written once', () {
      final plan = planMirror(desired: [entry(), entry()], existing: const []);
      expect(plan.creates, hasLength(1));
    });

    test('rows Sennit did not write are never touched', () {
      final plan = planMirror(
        desired: const [],
        existing: [
          DeviceEvent(
            id: 'mine',
            calendarId: 'own',
            title: 'Added by hand',
            start: start,
            end: start.add(const Duration(hours: 1)),
          ),
        ],
      );
      expect(plan.isEmpty, isTrue);
    });

    test('kept keys survive a source that could not be read', () {
      final plan = planMirror(
        desired: const [],
        existing: [row('1', entry(key: 'ics:x@1'))],
        keep: (key) => key.startsWith('ics:'),
      );
      expect(plan.deletes, isEmpty);
    });
  });

  group('CalendarMirror', () {
    late FakeNativeCalendar device;
    late WeftStores stores;
    late CalendarMirror mirror;
    SharedCalendar? shared;

    CalendarInvite invite({
      String uid = 'weft-1',
      String title = 'Grillen bei Tom',
      DateTime? at,
      bool cancelled = false,
    }) => CalendarInvite(
      uid: uid,
      title: title,
      start: at ?? start,
      cancelled: cancelled,
    );

    List<DeviceEvent> own() => [
      for (final event in device.stored)
        if (event.calendarId == mirror.calendarId) event,
    ];

    setUp(() {
      device = FakeNativeCalendar();
      stores = WeftStores.inMemory();
      shared = null;
      mirror = CalendarMirror(
        calendar: device,
        settings: stores.settings,
        subscribed: () => shared,
        subscribedLost: () => stores.calendarLinksLost,
        now: () => now,
      );
    });

    test('turning on makes one "Sennit" calendar and fills it', () async {
      await mirror.noteInvite(invite());
      expect(device.stored, isEmpty, reason: 'off: remembered only');

      expect(await mirror.enable(), MirrorOutcome.ready);
      final calendars = await device.calendars();
      expect(calendars.where((c) => c.name == 'Sennit'), hasLength(1));
      final event = own().single;
      expect(event.title, 'Grillen bei Tom');
      expect(event.start, start);
      expect(event.end, start.add(const Duration(hours: 1)));
      expect(event.tentative, isTrue);
      expect(device.reminders[event.id], [CalendarMirror.inviteReminder]);
    });

    test('without full access nothing is made', () async {
      device.accessNow = CalendarAccess.writeOnly;
      expect(await mirror.enable(), MirrorOutcome.noAccess);
      expect(stores.settings.getBool(WeftSettings.calendarMirror), isFalse);
      expect(device.deletedCalendars, isEmpty);
    });

    test('syncing again never duplicates', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      await mirror.sync();
      await mirror.sync();
      expect(own(), hasLength(1));
    });

    test('a reschedule moves the same row', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      final id = own().single.id;
      final later = start.add(const Duration(days: 2));
      await mirror.noteInvite(invite(at: later));
      expect(own().single.id, id);
      expect(own().single.start, later);
    });

    test('cancelled and declined invitations leave', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      await mirror.noteInvite(invite(uid: 'weft-2', title: 'Kino'));
      expect(own(), hasLength(2));

      await mirror.noteInvite(invite(cancelled: true));
      expect(own().single.title, 'Kino');

      await mirror.noteDeclined(invite(uid: 'weft-2', title: 'Kino'));
      expect(own(), isEmpty);

      // A move after declining does not bring it back.
      await mirror.noteInvite(invite(uid: 'weft-2', title: 'Kino', at: now));
      expect(own(), isEmpty);
    });

    test('an accepted invitation is only in the user\'s calendar', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      expect(own(), hasLength(1));
      stores.settings.setJson(WeftSettings.calendarInviteLinks, {
        'weft-1': 'e99',
      });
      await mirror.sync();
      expect(own(), isEmpty);
    });

    test('a row deleted in another app comes back on sync', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      await device.delete(own().single.id);
      await mirror.sync();
      expect(own(), hasLength(1));
    });

    test('removing takes the calendar and its events away', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      final id = mirror.calendarId!;
      await mirror.disable();
      expect(device.deletedCalendars, [id]);
      expect(device.stored, isEmpty);
      expect(mirror.calendarId, isNull);
      expect(stores.settings.getBool(WeftSettings.calendarMirror), isFalse);
    });

    test('a calendar lost to the user is made again', () async {
      await mirror.enable();
      await mirror.noteInvite(invite());
      await device.deleteCalendar(mirror.calendarId!);
      await mirror.sync();
      expect(own(), hasLength(1));
      final calendars = await device.calendars();
      expect(calendars.where((c) => c.name == 'Sennit'), hasLength(1));
    });

    test('subscribed calendars come in only when asked', () async {
      shared = _FixedShared(
        parseIcs(
          'BEGIN:VCALENDAR\r\n'
          'BEGIN:VEVENT\r\n'
          'UID:standup\r\n'
          'SUMMARY:Stand-up\\, team\r\n'
          'LOCATION:Raum 2\r\n'
          'DTSTART:20261208T090000Z\r\n'
          'DTEND:20261208T091500Z\r\n'
          'RRULE:FREQ=DAILY;COUNT=3\r\n'
          'END:VEVENT\r\n'
          'END:VCALENDAR\r\n',
        ),
      );
      await mirror.enable();
      expect(own(), isEmpty);

      stores.settings.setBool(
        WeftSettings.calendarMirrorSubscribed,
        value: true,
      );
      await mirror.sync();
      expect(own(), hasLength(3));
      expect(own().first.title, 'Stand-up, team');
      expect(own().first.location, 'Raum 2');
      expect(own().first.tentative, isFalse);

      await mirror.sync();
      expect(own(), hasLength(3), reason: 'no duplicates');

      stores.settings.setBool(
        WeftSettings.calendarMirrorSubscribed,
        value: false,
      );
      await mirror.sync();
      expect(own(), isEmpty);
    });

    test('free events of a subscribed calendar stay out', () async {
      shared = _FixedShared(
        parseIcs(
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:h\r\nSUMMARY:Holiday\r\n'
          'TRANSP:TRANSPARENT\r\n'
          'DTSTART:20261208T090000Z\r\nDTEND:20261208T100000Z\r\n'
          'END:VEVENT\r\nBEGIN:VEVENT\r\nUID:y\r\nSUMMARY:Yoga\r\n'
          'DTSTART:20261209T090000Z\r\nDTEND:20261209T100000Z\r\n'
          'END:VEVENT\r\nEND:VCALENDAR\r\n',
        ),
      );
      stores.settings.setBool(
        WeftSettings.calendarMirrorSubscribed,
        value: true,
      );
      await mirror.enable();
      expect([for (final event in own()) event.title], ['Yoga']);
    });

    test('a shared calendar that fails keeps its rows', () async {
      final working = _FixedShared(
        parseIcs(
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:x\r\nSUMMARY:Yoga\r\n'
          'DTSTART:20261208T090000Z\r\nDTEND:20261208T100000Z\r\n'
          'END:VEVENT\r\nEND:VCALENDAR\r\n',
        ),
      );
      shared = working;
      stores.settings.setBool(
        WeftSettings.calendarMirrorSubscribed,
        value: true,
      );
      await mirror.enable();
      expect(own(), hasLength(1));

      working.fail = true;
      await mirror.sync();
      expect(own(), hasLength(1));

      // Nor does losing the links empty it; removing them does.
      shared = null;
      stores.lostSecrets.add(SecretStore.calendarIcsUrl);
      await mirror.sync();
      expect(own(), hasLength(1));
      stores.lostSecrets.clear();
      await mirror.sync();
      expect(own(), isEmpty);
    });
  });

  group('WithoutOwnCalendar', () {
    test('the rest of Sennit never reads the "Sennit" calendar', () async {
      final device = FakeNativeCalendar();
      final stores = WeftStores.inMemory();
      final mirror = CalendarMirror(
        calendar: device,
        settings: stores.settings,
        now: () => now,
      );
      await mirror.enable();
      await mirror.noteInvite(
        CalendarInvite(uid: 'weft-1', title: 'Grillen', start: start),
      );
      final reader = WithoutOwnCalendar(device, () => mirror.calendarId);

      expect(
        (await reader.calendars()).map((c) => c.name),
        isNot(contains('Sennit')),
      );
      final from = start.subtract(const Duration(days: 1));
      final to = start.add(const Duration(days: 1));
      expect(await reader.events(from, to), isEmpty);
      expect(
        await reader.events(from, to, calendarIds: {mirror.calendarId!}),
        isEmpty,
      );
      expect(await device.events(from, to), hasLength(1));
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
