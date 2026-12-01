import 'package:device_calendar_plus/device_calendar_plus.dart' as dcp;
import 'package:flutter/foundation.dart';

import 'ics_calendar.dart' show BusyBlock, BusyCalendar, mergeBusy;

/// The phone's own calendar store: Android's CalendarContract, iOS's
/// EventKit.
///
/// Sennit reads and writes it rather than speaking CalDAV itself. Whatever
/// the phone syncs — Stalwart or Nextcloud through DAVx5, Google, iCloud,
/// Exchange — arrives here for free, offline included, and what Sennit writes
/// shows up in the system calendar, its widgets and the watch. No credentials
/// ever reach Sennit. See `docs/architecture/calendar.md`.
///
/// Phones only. Windows, Linux and the web have no such store, and macOS is
/// not covered by the plugin yet; there [NativeCalendar.supported] is false
/// and the app keeps to ICS subscriptions and `.ics` files.
abstract interface class NativeCalendar {
  /// Whether this platform has a calendar store Sennit can reach at all.
  bool get supported;

  /// How much access the app holds, without asking.
  Future<CalendarAccess> access();

  /// Shows the system prompt for full (read and write) access. Call it only
  /// after the app has said why, see `DeviceCalendarScreen`.
  Future<CalendarAccess> requestAccess();

  /// Opens the system settings for this app, the only way back after a
  /// refusal for good.
  Future<void> openSettings();

  /// Every calendar on the device, the read-only ones included.
  Future<List<DeviceCalendarInfo>> calendars();

  /// Event occurrences overlapping [from]…[to] — recurring events expanded by
  /// the OS — in [calendarIds], or in all calendars when null.
  Future<List<DeviceEvent>> events(
    DateTime from,
    DateTime to, {
    Set<String>? calendarIds,
  });

  /// One occurrence by its [DeviceEvent.id], or null when it is gone.
  Future<DeviceEvent?> event(String id);

  /// Writes [draft] into [calendarId] and returns the new event's id. A null
  /// [calendarId] is the system's default calendar — all there is to name
  /// with write-only access, which cannot list calendars.
  Future<String> create(String? calendarId, DeviceEventDraft draft);

  /// Changes the event [id] to [draft].
  Future<void> update(String id, DeviceEventDraft draft);

  /// Removes the event [id].
  Future<void> delete(String id);

  /// Shows the event [id] in the system's own calendar UI, where it can be
  /// edited — Sennit's views are read-only.
  Future<void> open(String id);
}

/// What the user allowed. [writeOnly] exists on iOS 17 and later: events can
/// be added but nothing can be read, not even what Sennit itself wrote.
enum CalendarAccess {
  /// No answer yet; the system prompt can still be shown.
  notAsked,
  full,
  writeOnly,

  /// Refused. On Android the first refusal can be asked again and reads as
  /// [notAsked]; this is the one only the system settings can undo.
  denied,

  /// Blocked by parental controls or device management (iOS).
  restricted,

  /// No calendar store on this platform.
  unsupported;

  bool get canRead => this == full;
  bool get canWrite => this == full || this == writeOnly;
}

/// One calendar on the device.
@immutable
class DeviceCalendarInfo {
  const DeviceCalendarInfo({
    required this.id,
    required this.name,
    this.account,
    this.colorHex,
    this.readOnly = false,
    this.primary = false,
  });

  final String id;
  final String name;

  /// The account it syncs with ("me@example.org", "iCloud", "DAVx5"), when
  /// the OS says.
  final String? account;

  /// `#RRGGBB`, when the calendar has a colour.
  final String? colorHex;

  /// Subscriptions, birthdays and shared calendars without write rights.
  final bool readOnly;

  /// The account's main calendar — where new events go unless the user picks
  /// another.
  final bool primary;
}

/// One occurrence of an event in the device calendar.
@immutable
class DeviceEvent {
  const DeviceEvent({
    required this.id,
    required this.calendarId,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.location,
    this.url,
    this.busy = true,
    this.cancelled = false,
  });

  /// The occurrence's id: for a recurring event it names one instance.
  final String id;
  final String calendarId;
  final String title;
  final DateTime start;

  /// Exclusive.
  final DateTime end;
  final bool allDay;
  final String? location;

  /// Where Sennit keeps the invitation uid of events it wrote, see
  /// [inviteLinkUrl].
  final String? url;

  /// False for events marked free, which do not block time.
  final bool busy;
  final bool cancelled;

  /// The invitation uid this event was written for, or null for an event
  /// Sennit did not write.
  String? get inviteUid => inviteUidFromUrl(url);

  /// As a busy block: no title, no place — see [BusyBlock].
  BusyBlock get busyBlock => BusyBlock(start: start, end: end, allDay: allDay);
}

/// What Sennit writes into the device calendar.
@immutable
class DeviceEventDraft {
  const DeviceEventDraft({
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.location,
    this.notes,
    this.inviteUid,
  });

  final String title;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String? location;
  final String? notes;

  /// The invitation this event belongs to. Stored in the event's URL as
  /// [inviteLinkUrl], which every sync provider carries, so the link outlives
  /// a reinstall and an RSVP or a reschedule finds the same event again.
  final String? inviteUid;
}

const _inviteLinkPrefix = 'sennit://invite/';

/// The URL that marks a device event as the one for invitation [uid].
String inviteLinkUrl(String uid) =>
    '$_inviteLinkPrefix${Uri.encodeComponent(uid)}';

/// The invitation uid in [url], when it is an [inviteLinkUrl].
String? inviteUidFromUrl(String? url) {
  if (url == null || !url.startsWith(_inviteLinkPrefix)) return null;
  try {
    return Uri.decodeComponent(url.substring(_inviteLinkPrefix.length));
  } on ArgumentError {
    return null;
  }
}

/// Busy blocks from [events]: cancelled and free events left out, the rest
/// merged where they touch. No titles — the AI is told *when*, never *what*.
List<BusyBlock> busyFromDeviceEvents(Iterable<DeviceEvent> events) =>
    mergeBusy([
      for (final event in events)
        if (event.busy && !event.cancelled) event.busyBlock,
    ]);

/// The [NativeCalendar] behind `device_calendar_plus` (MIT), on Android and
/// iOS.
class PluginNativeCalendar implements NativeCalendar {
  PluginNativeCalendar([dcp.DeviceCalendar? plugin])
    : _plugin = plugin ?? dcp.DeviceCalendar.instance;

  final dcp.DeviceCalendar _plugin;

  @override
  bool get supported => true;

  @override
  Future<CalendarAccess> access() async =>
      _accessFrom(await _plugin.hasPermissions());

  @override
  Future<CalendarAccess> requestAccess() async => _accessFrom(
    await _plugin.requestPermissions(level: dcp.CalendarAccessLevel.full),
  );

  static CalendarAccess _accessFrom(dcp.CalendarPermissionStatus status) =>
      switch (status) {
        dcp.CalendarPermissionStatus.granted => CalendarAccess.full,
        dcp.CalendarPermissionStatus.writeOnly => CalendarAccess.writeOnly,
        dcp.CalendarPermissionStatus.denied => CalendarAccess.denied,
        dcp.CalendarPermissionStatus.restricted => CalendarAccess.restricted,
        dcp.CalendarPermissionStatus.notDetermined => CalendarAccess.notAsked,
      };

  @override
  Future<void> openSettings() => _plugin.openAppSettings();

  @override
  Future<List<DeviceCalendarInfo>> calendars() async => [
    for (final calendar in await _plugin.listCalendars())
      if (!calendar.hidden)
        DeviceCalendarInfo(
          id: calendar.id,
          name: calendar.name,
          account: calendar.accountName,
          colorHex: calendar.colorHex,
          readOnly: calendar.readOnly,
          primary: calendar.isPrimary,
        ),
  ];

  @override
  Future<List<DeviceEvent>> events(
    DateTime from,
    DateTime to, {
    Set<String>? calendarIds,
  }) async {
    if (calendarIds != null && calendarIds.isEmpty) return const [];
    final events = await _plugin.listEvents(
      from,
      to,
      calendarIds: calendarIds?.toList(),
    );
    return [for (final event in events) _eventFrom(event)];
  }

  @override
  Future<DeviceEvent?> event(String id) async {
    final event = await _plugin.getEvent(id);
    return event == null ? null : _eventFrom(event);
  }

  static DeviceEvent _eventFrom(dcp.Event event) => DeviceEvent(
    id: event.instanceId,
    calendarId: event.calendarId,
    title: event.title,
    start: event.startDate,
    end: event.endDate,
    allDay: event.isAllDay,
    location: event.location,
    url: event.url,
    busy: event.availability != dcp.EventAvailability.free,
    cancelled: event.status == dcp.EventStatus.canceled,
  );

  @override
  Future<String> create(String? calendarId, DeviceEventDraft draft) =>
      _plugin.createEvent(
        calendarId: calendarId,
        title: draft.title,
        startDate: draft.start,
        endDate: draft.end,
        isAllDay: draft.allDay,
        location: draft.location,
        description: draft.notes,
        url: draft.inviteUid == null ? null : inviteLinkUrl(draft.inviteUid!),
      );

  @override
  Future<void> update(String id, DeviceEventDraft draft) => _plugin.updateEvent(
    instanceId: id,
    title: draft.title,
    startDate: draft.start,
    endDate: draft.end,
    isAllDay: draft.allDay,
    location: draft.location == null
        ? const dcp.Patch.clear()
        : dcp.Patch.set(draft.location!),
    url: draft.inviteUid == null
        ? null
        : dcp.Patch.set(inviteLinkUrl(draft.inviteUid!)),
  );

  @override
  Future<void> delete(String id) => _plugin.deleteEvent(instanceId: id);

  @override
  Future<void> open(String id) => _plugin.showEventModal(id);
}

/// The [NativeCalendar] of a platform without one: desktop and the web.
class UnsupportedNativeCalendar implements NativeCalendar {
  const UnsupportedNativeCalendar();

  @override
  bool get supported => false;

  @override
  Future<CalendarAccess> access() async => CalendarAccess.unsupported;

  @override
  Future<CalendarAccess> requestAccess() async => CalendarAccess.unsupported;

  @override
  Future<void> openSettings() async {}

  @override
  Future<List<DeviceCalendarInfo>> calendars() async => const [];

  @override
  Future<List<DeviceEvent>> events(
    DateTime from,
    DateTime to, {
    Set<String>? calendarIds,
  }) async => const [];

  @override
  Future<DeviceEvent?> event(String id) async => null;

  @override
  Future<String> create(String? calendarId, DeviceEventDraft draft) =>
      throw UnsupportedError('No device calendar on this platform');

  @override
  Future<void> update(String id, DeviceEventDraft draft) =>
      throw UnsupportedError('No device calendar on this platform');

  @override
  Future<void> delete(String id) =>
      throw UnsupportedError('No device calendar on this platform');

  @override
  Future<void> open(String id) =>
      throw UnsupportedError('No device calendar on this platform');
}

/// Whether this build runs where [PluginNativeCalendar] works.
bool get nativeCalendarPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// The device calendar's busy times, for the AI and the invitation picker.
///
/// Asks for access on every call rather than holding it: a permission taken
/// away in the system settings must stop the answers at once. Without read
/// access it is simply never busy, which is what the AI was told before it
/// existed.
class NativeBusyCalendar implements BusyCalendar {
  NativeBusyCalendar(this._calendar, {this.calendarIds});

  final NativeCalendar _calendar;

  /// The calendars to read; null for all.
  final Set<String>? calendarIds;

  @override
  Future<List<BusyBlock>> busyBetween(DateTime from, DateTime to) async {
    if (!(await _calendar.access()).canRead) return const [];
    return busyFromDeviceEvents(
      await _calendar.events(from, to, calendarIds: calendarIds),
    );
  }
}
