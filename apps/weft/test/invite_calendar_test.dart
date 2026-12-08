/// Invitations as device events: saved on accept under their uid, moved by a
/// reschedule, removed by a cancellation or a decline — and never touched when
/// the user did not save them.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/agenda/invite_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/fake_native_calendar.dart';

void main() {
  final start = DateTime(2026, 12, 12, 19);

  CalendarInvite invite({
    String uid = 'weft-1@weft.bostrot.com',
    String title = 'Grillen bei Tom',
    DateTime? at,
    Duration? length,
    bool cancelled = false,
  }) => CalendarInvite(
    uid: uid,
    title: title,
    start: at ?? start,
    end: length == null ? null : (at ?? start).add(length),
    cancelled: cancelled,
  );

  late FakeNativeCalendar device;
  late WeftStores stores;
  late InviteCalendar calendar;

  setUp(() {
    device = FakeNativeCalendar();
    stores = WeftStores.inMemory();
    calendar = InviteCalendar(
      calendar: device,
      settings: stores.settings,
      targetFor: (calendars) =>
          NativeCalendarChoice.of(stores.settings).targetIn(calendars),
    );
  });

  test(
    'accepting saves one event in the chosen calendar, under the uid',
    () async {
      NativeCalendarChoice.saveTarget(stores.settings, 'work');
      final result = await calendar.save(invite());
      expect(result.outcome, InviteSaveOutcome.created);
      expect(result.calendarName, 'Work');

      final saved = device.stored.single;
      expect(saved.calendarId, 'work');
      expect(saved.title, 'Grillen bei Tom');
      expect(saved.start, start);
      expect(saved.end, start.add(const Duration(hours: 1)));
      expect(saved.inviteUid, 'weft-1@weft.bostrot.com');
      expect(calendar.isSaved('weft-1@weft.bostrot.com'), isTrue);
    },
  );

  test('a write the calendar did not keep is not called saved', () async {
    device.dropWrites = true;
    final result = await calendar.save(invite());
    expect(result.outcome, InviteSaveOutcome.notSaved);
    expect(result.saved, isFalse);
    expect(result.eventId, isNull);
    expect(calendar.isSaved('weft-1@weft.bostrot.com'), isFalse);
  });

  test('a save says which event and calendar it went to', () async {
    final result = await calendar.save(invite());
    expect(result.saved, isTrue);
    expect(result.eventId, device.stored.single.id);
    expect(result.calendar!.id, 'home');
    final again = await calendar.save(invite(title: 'Grillen!'));
    expect(again.outcome, InviteSaveOutcome.updated);
    expect(again.calendarName, 'Familie', reason: 'an update names it too');
  });

  test('saving again into another calendar moves the event there', () async {
    await calendar.save(invite());
    expect(device.stored.single.calendarId, 'home');
    final moved = await calendar.save(invite(), calendarId: 'work');
    expect(moved.outcome, InviteSaveOutcome.created);
    expect(device.stored.single.calendarId, 'work');
    expect(moved.eventId, device.stored.single.id);
  });

  test('accepting twice updates instead of duplicating', () async {
    await calendar.save(invite());
    final again = await calendar.save(invite(title: 'Grillen bei Tom!'));
    expect(again.outcome, InviteSaveOutcome.updated);
    expect(device.stored.single.title, 'Grillen bei Tom!');
  });

  test('a reschedule moves the same event', () async {
    await calendar.save(invite());
    final later = start.add(const Duration(days: 1, hours: 1));
    final moved = await calendar.follow(
      invite(at: later, length: const Duration(hours: 3)),
    );
    expect(moved, isTrue);
    expect(device.stored.single.start, later);
    expect(device.stored.single.end, later.add(const Duration(hours: 3)));

    // The same news twice changes nothing the second time.
    expect(
      await calendar.follow(
        invite(at: later, length: const Duration(hours: 3)),
      ),
      isFalse,
    );
  });

  test('a cancellation removes it, and forgets the link', () async {
    await calendar.save(invite());
    expect(await calendar.follow(invite(cancelled: true)), isTrue);
    expect(device.stored, isEmpty);
    expect(calendar.isSaved('weft-1@weft.bostrot.com'), isFalse);
  });

  test('declining after accepting takes it out again', () async {
    await calendar.save(invite());
    await calendar.remove(invite());
    expect(device.stored, isEmpty);
  });

  test('an invitation never saved is never written', () async {
    expect(await calendar.follow(invite()), isFalse);
    expect(await calendar.follow(invite(cancelled: true)), isFalse);
    await calendar.remove(invite());
    expect(device.stored, isEmpty);
  });

  test('an event deleted by hand stays deleted', () async {
    await calendar.save(invite());
    device.stored.clear();
    expect(
      await calendar.follow(invite(at: start.add(const Duration(hours: 1)))),
      isFalse,
    );
    expect(device.stored, isEmpty);
    expect(calendar.isSaved('weft-1@weft.bostrot.com'), isFalse);
  });

  test('a lost link is found again by the uid in the event url', () async {
    await calendar.save(invite());
    // A reinstall: the settings are gone, the device calendar is not.
    stores = WeftStores.inMemory();
    calendar = InviteCalendar(
      calendar: device,
      settings: stores.settings,
      targetFor: (calendars) => calendars.first,
    );
    final found = await calendar.savedEvent(invite());
    expect(found, isNotNull);
    expect((await calendar.save(invite())).outcome, InviteSaveOutcome.updated);
    expect(device.stored, hasLength(1));
  });

  test('write-only access writes to the default calendar', () async {
    device.accessNow = CalendarAccess.writeOnly;
    final result = await calendar.save(invite());
    expect(result.outcome, InviteSaveOutcome.created);
    expect(result.calendarName, isNull);
    expect(device.stored.single.calendarId, device.defaultCalendarId);
  });

  test('no access asks the caller to fall back to the editor', () async {
    device.accessNow = CalendarAccess.notAsked;
    expect((await calendar.save(invite())).outcome, InviteSaveOutcome.noAccess);
    expect(device.stored, isEmpty);
  });

  test('no calendar that takes writes says so', () async {
    calendar = InviteCalendar(
      calendar: device,
      settings: stores.settings,
      targetFor: (_) => null,
    );
    expect(
      (await calendar.save(invite())).outcome,
      InviteSaveOutcome.noCalendar,
    );
  });

  test('the link list stays bounded', () async {
    for (var i = 0; i < InviteCalendar.maxLinks + 5; i++) {
      await calendar.save(invite(uid: 'u$i'));
    }
    expect(calendar.isSaved('u0'), isFalse);
    expect(calendar.isSaved('u${InviteCalendar.maxLinks + 4}'), isTrue);
  });

  test('the follower applies updates in the order they arrive', () async {
    await calendar.save(invite());
    final updates = StreamController<CalendarInvite>();
    final follower = InviteCalendarFollower(updates.stream, calendar)..start();
    updates
      ..add(invite(at: start.add(const Duration(hours: 1))))
      ..add(invite(at: start.add(const Duration(hours: 2))));
    await pumpEventQueue();
    await follower.settled;
    expect(device.stored.single.start, start.add(const Duration(hours: 2)));

    updates.add(invite(cancelled: true));
    await pumpEventQueue();
    await follower.settled;
    expect(device.stored, isEmpty);
    follower.dispose();
    await updates.close();
  });
}
