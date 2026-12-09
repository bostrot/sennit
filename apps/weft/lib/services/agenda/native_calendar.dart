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

  /// Removes the event [id]: for an occurrence of a repeating series, that
  /// occurrence alone. On a synced calendar the provider marks it deleted
  /// for the sync adapter to send on. See `deleteDeviceEvent`, which checks
  /// that it is gone.
  Future<void> delete(String id);

  /// Shows the event [id] in the system's own calendar UI, where it can be
  /// edited.
  Future<void> open(String id);

  /// Adds a calendar of Sennit's own named [name] and returns its id. On
  /// Android it is a local account calendar written as its sync adapter
  /// (`ACCOUNT_TYPE_LOCAL` with `CALLER_IS_SYNCADAPTER`) under the account
  /// [name]; on iOS it goes into the local source when there is one.
  Future<String> createCalendar(String name, {String? colorHex});

  /// Removes the calendar [id] and every event in it.
  Future<void> deleteCalendar(String id);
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
    this.accountType,
    this.localOnly = false,
  });

  final String id;
  final String name;

  /// The account it syncs with ("me@example.org", "iCloud", "DAVx5"), when
  /// the OS says.
  final String? account;

  /// The kind of account, as the OS names it: on Android the sync adapter's
  /// type (`com.google`, `at.bitfire.davdroid`, `LOCAL`), on iOS the source
  /// type (`caldav`, `exchange`, `local`).
  final String? accountType;

  /// Kept on this phone only, with nothing syncing it (Android's local
  /// accounts, such as a phone maker's "My calendar"). Calendar apps that
  /// show synced accounts — Google Calendar, for one — leave these out, so
  /// an event saved there seems to vanish. Never true on iOS, whose
  /// Calendar app shows "On My iPhone" like any other.
  final bool localOnly;

  /// `#RRGGBB`, when the calendar has a colour.
  final String? colorHex;

  /// Subscriptions, birthdays and shared calendars without write rights.
  final bool readOnly;

  /// The account's main calendar — where new events go unless the user picks
  /// another. Android calls every account's own calendar primary, a local
  /// one included; iOS only the default calendar for new events.
  final bool primary;
}

/// Whether [accountType] is an Android account that no sync adapter owns:
/// `CalendarContract.ACCOUNT_TYPE_LOCAL`, spelled in either case as phone
/// makers do.
bool isLocalAccountType(String? accountType) =>
    accountType != null && accountType.toLowerCase() == 'local';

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
    this.tentative = false,
    this.notes,
    this.recurring = false,
    this.reminders = const [],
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

  /// Marked tentative: not answered yet.
  final bool tentative;

  /// The event's description, kept so a deleted event can be put back.
  final String? notes;

  /// One occurrence of a repeating series: deleting it removes this
  /// occurrence only.
  final bool recurring;

  /// Alerts before the start, kept so a deleted event can be put back.
  final List<Duration> reminders;

  /// What would write this event again: the way back after deleting it.
  /// Attendees are not carried; the calendar provider owns them.
  DeviceEventDraft get draft => DeviceEventDraft(
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    location: location,
    notes: notes,
    inviteUid: inviteUid,
    mirrorKey: mirrorKey,
    tentative: tentative,
    reminders: reminders,
  );

  /// The invitation uid this event was written for, or null for an event
  /// Sennit did not write.
  String? get inviteUid => inviteUidFromUrl(url);

  /// The entry of the "Sennit" calendar this event was written for, see
  /// [mirrorLinkUrl].
  String? get mirrorKey => mirrorKeyFromUrl(url);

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
    this.mirrorKey,
    this.tentative = false,
    this.reminders = const [],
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

  /// The entry of the "Sennit" calendar this event mirrors, stored in the URL
  /// as [mirrorLinkUrl] when there is no [inviteUid].
  final String? mirrorKey;

  /// Shown as tentative rather than busy: an invitation not answered yet.
  final bool tentative;

  /// Alerts before the start.
  final List<Duration> reminders;

  /// What goes into the event's URL field.
  String? get url => inviteUid != null
      ? inviteLinkUrl(inviteUid!)
      : mirrorKey != null
      ? mirrorLinkUrl(mirrorKey!)
      : null;
}

const _inviteLinkPrefix = 'sennit://invite/';
const _mirrorLinkPrefix = 'sennit://mirror/';

/// The URL that marks an event of the "Sennit" calendar as the copy of
/// mirror entry [key]. Its own prefix, so an invitation's copy there is never
/// mistaken for the event the user saved on accepting it.
String mirrorLinkUrl(String key) =>
    '$_mirrorLinkPrefix${Uri.encodeComponent(key)}';

/// The mirror entry key in [url], when it is a [mirrorLinkUrl].
String? mirrorKeyFromUrl(String? url) {
  if (url == null || !url.startsWith(_mirrorLinkPrefix)) return null;
  try {
    return Uri.decodeComponent(url.substring(_mirrorLinkPrefix.length));
  } on ArgumentError {
    return null;
  }
}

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
          accountType: calendar.accountType,
          localOnly:
              defaultTargetPlatform == TargetPlatform.android &&
              isLocalAccountType(calendar.accountType),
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
    tentative: event.availability == dcp.EventAvailability.tentative,
    notes: event.description,
    recurring: event.isRecurring,
    reminders: event.reminders ?? const [],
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
        url: draft.url,
        availability: draft.tentative
            ? dcp.EventAvailability.tentative
            : dcp.EventAvailability.busy,
        reminders: draft.reminders.isEmpty ? null : draft.reminders,
        android: draft.tentative
            ? const dcp.EventOptionsAndroid(
                status: dcp.EventStatusAndroid.tentative,
              )
            : null,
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
    url: draft.url == null ? null : dcp.Patch.set(draft.url!),
    // Only the mirror's own events say how they are held; an invitation the
    // user saved keeps what they set in their calendar.
    availability: draft.mirrorKey == null
        ? null
        : draft.tentative
        ? dcp.EventAvailability.tentative
        : dcp.EventAvailability.busy,
    reminders: draft.mirrorKey == null
        ? null
        : draft.reminders.isEmpty
        ? const dcp.Patch.clear()
        : dcp.Patch.set(draft.reminders),
    android: draft.mirrorKey == null
        ? null
        : dcp.EventUpdateOptionsAndroid(
            status: draft.tentative
                ? dcp.EventStatusAndroid.tentative
                : dcp.EventStatusAndroid.confirmed,
          ),
  );

  @override
  Future<void> delete(String id) => _plugin.deleteEvent(instanceId: id);

  @override
  Future<void> open(String id) => _plugin.showEventModal(id);

  @override
  Future<String> createCalendar(String name, {String? colorHex}) async {
    // The local source on iOS ("On My iPhone"), when iCloud has not hidden
    // it: a calendar every device fills for itself must not sync to the
    // others and come back twice.
    String? sourceId;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      for (final source in await _plugin.listSources()) {
        if (source.type == dcp.CalendarSourceType.local &&
            source.supportsCalendarCreation) {
          sourceId = source.id;
          break;
        }
      }
    }
    return _plugin.createCalendar(
      name: name,
      colorHex: colorHex,
      android: dcp.CalendarOptionsAndroid(
        accountName: name,
        accountType: _androidLocalAccount,
      ),
      ios: sourceId == null ? null : dcp.CalendarOptionsIos(sourceId: sourceId),
    );
  }

  /// `CalendarContract.ACCOUNT_TYPE_LOCAL`.
  static const _androidLocalAccount = 'LOCAL';

  @override
  Future<void> deleteCalendar(String id) => _plugin.deleteCalendar(id);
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

  @override
  Future<String> createCalendar(String name, {String? colorHex}) =>
      throw UnsupportedError('No device calendar on this platform');

  @override
  Future<void> deleteCalendar(String id) =>
      throw UnsupportedError('No device calendar on this platform');
}

/// The device calendar as the rest of Sennit reads it: without the "Sennit"
/// calendar, whose events all came from Sennit. Reading it back would show
/// every invitation twice in the agenda and count shared calendars twice in
/// busy times. Writes and the mirror itself go to [inner] unchanged.
class WithoutOwnCalendar implements NativeCalendar {
  WithoutOwnCalendar(this.inner, this.ownCalendarId);

  final NativeCalendar inner;

  /// The "Sennit" calendar's id, read at each call: it is made and removed
  /// while the app runs.
  final String? Function() ownCalendarId;

  @override
  bool get supported => inner.supported;

  @override
  Future<CalendarAccess> access() => inner.access();

  @override
  Future<CalendarAccess> requestAccess() => inner.requestAccess();

  @override
  Future<void> openSettings() => inner.openSettings();

  @override
  Future<List<DeviceCalendarInfo>> calendars() async {
    final own = ownCalendarId();
    final all = await inner.calendars();
    if (own == null) return all;
    return [
      for (final calendar in all)
        if (calendar.id != own) calendar,
    ];
  }

  @override
  Future<List<DeviceEvent>> events(
    DateTime from,
    DateTime to, {
    Set<String>? calendarIds,
  }) async {
    final own = ownCalendarId();
    if (own == null) return inner.events(from, to, calendarIds: calendarIds);
    final ids =
        calendarIds ?? {for (final calendar in await calendars()) calendar.id};
    return inner.events(from, to, calendarIds: {...ids}..remove(own));
  }

  @override
  Future<DeviceEvent?> event(String id) => inner.event(id);

  @override
  Future<String> create(String? calendarId, DeviceEventDraft draft) =>
      inner.create(calendarId, draft);

  @override
  Future<void> update(String id, DeviceEventDraft draft) =>
      inner.update(id, draft);

  @override
  Future<void> delete(String id) => inner.delete(id);

  @override
  Future<void> open(String id) => inner.open(id);

  @override
  Future<String> createCalendar(String name, {String? colorHex}) =>
      inner.createCalendar(name, colorHex: colorHex);

  @override
  Future<void> deleteCalendar(String id) => inner.deleteCalendar(id);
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
