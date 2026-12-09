import 'package:flutter/foundation.dart';

import 'native_calendar.dart';

/// How deleting a device event went.
enum EventDeleteOutcome {
  /// Gone: read back by its id and not found (or found cancelled, which is
  /// how a removed occurrence of a series reads on Android).
  deleted,

  /// Its calendar takes no changes (a subscription, birthdays, a shared
  /// calendar without write rights). Nothing was tried.
  readOnly,

  /// The calendar refused or ignored the delete: the event is still there.
  failed,
}

/// Deletes [event] from the device calendar and reads it back, so "deleted"
/// means gone and not merely asked for — the same rule saving follows (see
/// `docs/architecture/calendar.md`).
///
/// [calendar] is the event's calendar, when known; a read-only one is
/// refused before anything is written. A delete that throws but leaves the
/// event gone (the provider had already removed it) counts as deleted.
Future<EventDeleteOutcome> deleteDeviceEvent(
  NativeCalendar store,
  DeviceEvent event, {
  DeviceCalendarInfo? calendar,
}) async {
  if (calendar?.readOnly ?? false) return EventDeleteOutcome.readOnly;
  Object? error;
  try {
    await store.delete(event.id);
  } on Object catch (e) {
    error = e;
  }
  try {
    final left = await store.event(event.id);
    if (left == null || left.cancelled) return EventDeleteOutcome.deleted;
  } on Object catch (e) {
    debugPrint('weft: deleted event could not be read back: $e');
  }
  if (error != null) debugPrint('weft: event was not deleted: $error');
  return EventDeleteOutcome.failed;
}

/// Writes [event] again into its calendar after [deleteDeviceEvent]: the
/// undo. Returns the new event's id. Only for a one-off event; a removed
/// occurrence of a series cannot be put back as part of the series.
Future<String> restoreDeviceEvent(NativeCalendar store, DeviceEvent event) {
  assert(!event.recurring, 'an occurrence cannot rejoin its series');
  return store.create(event.calendarId, event.draft);
}
