/// Deleting a device event: gone only when it reads back gone, read-only
/// calendars left alone, and Undo writing the same event back.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/agenda/event_deletion.dart';
import 'package:weft/services/agenda/native_calendar.dart';

import 'support/fake_native_calendar.dart';

void main() {
  final start = DateTime(2026, 12, 10, 9);
  final dentist = DeviceEvent(
    id: 'a',
    calendarId: 'home',
    title: 'Zahnarzt',
    start: start,
    end: start.add(const Duration(hours: 1)),
    location: 'Praxis Dr. Weiß',
    notes: 'Bring the card',
    url: inviteLinkUrl('weft-1@weft.bostrot.com'),
    reminders: const [Duration(minutes: 30)],
  );
  const home = DeviceCalendarInfo(id: 'home', name: 'Familie');
  const holidays = DeviceCalendarInfo(
    id: 'holidays',
    name: 'Holidays',
    readOnly: true,
  );

  late FakeNativeCalendar device;
  setUp(() => device = FakeNativeCalendar(events: [dentist]));

  test('a deleted event is read back gone', () async {
    final outcome = await deleteDeviceEvent(device, dentist, calendar: home);
    expect(outcome, EventDeleteOutcome.deleted);
    expect(device.deleted, ['a']);
    expect(await device.event('a'), isNull);
  });

  test('a read-only calendar is not written to', () async {
    final outcome = await deleteDeviceEvent(
      device,
      dentist,
      calendar: holidays,
    );
    expect(outcome, EventDeleteOutcome.readOnly);
    expect(device.deleted, isEmpty);
    expect(device.stored, [dentist]);
  });

  test('a calendar that keeps the event is a failure', () async {
    device.ignoreDeletes = true;
    final outcome = await deleteDeviceEvent(device, dentist, calendar: home);
    expect(outcome, EventDeleteOutcome.failed);
    expect(device.stored, [dentist]);
  });

  test('a refusal that leaves the event is a failure', () async {
    device
      ..ignoreDeletes = true
      ..deleteError = StateError('read only');
    expect(await deleteDeviceEvent(device, dentist), EventDeleteOutcome.failed);
  });

  test('an error with the event gone still counts as deleted', () async {
    // The provider had removed it already and says "not found".
    device.deleteError = StateError('not found');
    expect(
      await deleteDeviceEvent(device, dentist),
      EventDeleteOutcome.deleted,
    );
  });

  test('a removed occurrence that reads back cancelled is gone', () async {
    final weekly = DeviceEvent(
      id: 'w@1765353600000',
      calendarId: 'home',
      title: 'Yoga',
      start: start,
      end: start.add(const Duration(hours: 1)),
      recurring: true,
    );
    device = _CancellingCalendar(weekly);
    expect(
      await deleteDeviceEvent(device, weekly, calendar: home),
      EventDeleteOutcome.deleted,
    );
  });

  test('undo writes the same event back into its calendar', () async {
    await deleteDeviceEvent(device, dentist, calendar: home);
    final id = await restoreDeviceEvent(device, dentist);
    final back = (await device.event(id))!;
    expect(back.calendarId, 'home');
    expect(back.title, 'Zahnarzt');
    expect(back.start, dentist.start);
    expect(back.end, dentist.end);
    expect(back.location, 'Praxis Dr. Weiß');
    expect(back.notes, 'Bring the card');
    expect(back.inviteUid, 'weft-1@weft.bostrot.com', reason: 'link kept');
    expect(device.reminders[id], const [Duration(minutes: 30)]);
  });
}

/// A store that, like Android for one occurrence of a series, keeps the
/// occurrence as a cancelled exception instead of removing it.
class _CancellingCalendar extends FakeNativeCalendar {
  _CancellingCalendar(DeviceEvent event) : super(events: [event]);

  @override
  Future<void> delete(String id) async {
    final index = stored.indexWhere((event) => event.id == id);
    final event = stored[index];
    stored[index] = DeviceEvent(
      id: event.id,
      calendarId: event.calendarId,
      title: event.title,
      start: event.start,
      end: event.end,
      recurring: true,
      cancelled: true,
    );
  }
}
