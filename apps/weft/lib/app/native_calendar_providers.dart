import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../services/agenda/calendar_mirror.dart';
import '../services/agenda/device_calendar.dart';
import '../services/agenda/ics_calendar.dart'
    show SharedCalendarRead, readSharedCalendars;
import '../services/agenda/invite_calendar.dart';
import '../services/agenda/native_calendar.dart';
import 'calendar_providers.dart' show icsCalendarProvider;
import 'localisation.dart' show weftPlatformL10n;
import 'providers.dart' show chatRepositoryProvider;
import 'stores.dart';

/// The phone's calendar store, or a stand-in that has none on desktop and
/// the web. Overridden with a fake in tests.
///
/// Read without Sennit's own calendar (see [CalendarMirror]): what Sennit
/// wrote there must not come back as the user's appointments.
final nativeCalendarProvider = Provider<NativeCalendar>((ref) {
  if (!nativeCalendarPlatform) return const UnsupportedNativeCalendar();
  return WithoutOwnCalendar(
    PluginNativeCalendar(),
    () => mirrorCalendarIdOf(storesOrNull(ref)?.settings),
  );
});

/// Hands an event to a calendar app the user picks. Overridden in tests.
final openInCalendarAppProvider = Provider<OpenInCalendarApp>(
  (_) => openInCalendarApp,
);

/// The "Sennit" calendar's id in [settings], once made.
String? mirrorCalendarIdOf(SettingsStore? settings) =>
    settings?.getJson(WeftSettings.calendarMirrorState)?['calendarId']
        as String?;

/// Sennit's own calendar on the phone, or null where there is no calendar
/// store. Off until the user turns it on in the device calendar settings.
final calendarMirrorProvider = Provider<CalendarMirror?>((ref) {
  final calendar = ref.watch(nativeCalendarProvider);
  final settings = storesOrNull(ref)?.settings;
  if (!calendar.supported || settings == null) return null;
  return CalendarMirror(
    // The mirror reads and writes its own calendar, which the readers skip.
    calendar: calendar is WithoutOwnCalendar ? calendar.inner : calendar,
    settings: settings,
    subscribed: () => ref.read(icsCalendarProvider),
    subscribedLost: () => storesOrNull(ref)?.calendarLinksLost ?? false,
    untitled: weftPlatformL10n().calendarMirrorUntitled,
  );
});

/// Invitations followed into Sennit's own calendar while the app runs, and
/// a sync of it at start. Started when the session is ready.
final calendarMirrorFollowerProvider = Provider<CalendarMirrorFollower?>((ref) {
  final mirror = ref.watch(calendarMirrorProvider);
  if (mirror == null) return null;
  final follower = CalendarMirrorFollower(
    ref.watch(chatRepositoryProvider).watchCalendarInvites(),
    mirror,
  );
  ref.onDispose(follower.dispose);
  return follower;
});

/// How much calendar access the app holds. Invalidate it after asking, and
/// when the app comes back from the system settings.
final nativeCalendarAccessProvider = FutureProvider<CalendarAccess>((
  ref,
) async {
  final calendar = ref.watch(nativeCalendarProvider);
  if (!calendar.supported) return CalendarAccess.unsupported;
  try {
    return await calendar.access();
  } on Object {
    // A plugin that cannot answer is no access, not a broken screen.
    return CalendarAccess.denied;
  }
});

/// Every calendar on the device, or none without read access.
final deviceCalendarsProvider = FutureProvider<List<DeviceCalendarInfo>>((
  ref,
) async {
  final access = await ref.watch(nativeCalendarAccessProvider.future);
  if (!access.canRead) return const [];
  return ref.watch(nativeCalendarProvider).calendars();
});

/// Which device calendars Sennit reads and where it writes.
class NativeCalendarChoice {
  const NativeCalendarChoice({this.readIds, this.targetId});

  /// Read from [WeftSettings.calendarNativeRead].
  factory NativeCalendarChoice.of(SettingsStore settings) {
    final ids = settings.getJson(WeftSettings.calendarNativeRead)?['ids'];
    return NativeCalendarChoice(
      readIds: ids is List ? {for (final id in ids) '$id'} : null,
      targetId: settings.getString(WeftSettings.calendarNativeTarget),
    );
  }

  /// The calendars shown and used for busy times; null for all of them.
  final Set<String>? readIds;

  /// Where new events go; null for the primary calendar.
  final String? targetId;

  bool reads(String calendarId) => readIds?.contains(calendarId) ?? true;

  /// The calendar new events go into, out of [calendars]: the chosen one
  /// while it exists and takes writes, else [defaultTargetIn].
  DeviceCalendarInfo? targetIn(List<DeviceCalendarInfo> calendars) {
    for (final calendar in calendars) {
      if (calendar.id == targetId && !calendar.readOnly) return calendar;
    }
    return defaultTargetIn(calendars);
  }

  /// Where new events go when the user chose nothing: a synced account's
  /// primary calendar, else any synced writable one, else a primary one
  /// kept on the phone only, else the first writable one, else none.
  ///
  /// Synced first because Android calls a local account's calendar primary
  /// too — a phone maker's "My calendar" usually comes first in the list —
  /// and the calendar app the user looks at may never show it.
  static DeviceCalendarInfo? defaultTargetIn(
    List<DeviceCalendarInfo> calendars,
  ) {
    final writable = [
      for (final calendar in calendars)
        if (!calendar.readOnly) calendar,
    ];
    return writable.where((c) => c.primary && !c.localOnly).firstOrNull ??
        writable.where((c) => !c.localOnly).firstOrNull ??
        writable.where((c) => c.primary).firstOrNull ??
        writable.firstOrNull;
  }

  static void saveReadIds(SettingsStore settings, Set<String>? ids) {
    if (ids == null) {
      settings.remove(WeftSettings.calendarNativeRead);
    } else {
      settings.setJson(WeftSettings.calendarNativeRead, {
        'ids': ids.toList()..sort(),
      });
    }
  }

  static void saveTarget(SettingsStore settings, String id) =>
      settings.setString(WeftSettings.calendarNativeTarget, id);
}

/// The user's [NativeCalendarChoice], rebuilt when settings are saved.
final nativeCalendarChoiceProvider = Provider<NativeCalendarChoice>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings == null
      ? const NativeCalendarChoice()
      : NativeCalendarChoice.of(settings);
});

/// The device calendar's busy times for the AI and the invitation picker,
/// limited to the calendars the user chose — or null when there is no device
/// calendar to ask.
final nativeBusyCalendarProvider = Provider<NativeBusyCalendar?>((ref) {
  final calendar = ref.watch(nativeCalendarProvider);
  if (!calendar.supported) return null;
  return NativeBusyCalendar(
    calendar,
    calendarIds: ref.watch(nativeCalendarChoiceProvider).readIds,
  );
});

/// Invitations into the device calendar, or null where there is none.
final inviteCalendarProvider = Provider<InviteCalendar?>((ref) {
  final calendar = ref.watch(nativeCalendarProvider);
  final settings = storesOrNull(ref)?.settings;
  if (!calendar.supported || settings == null) return null;
  return InviteCalendar(
    calendar: calendar,
    settings: settings,
    // Read at the moment of saving, not captured: the user may have picked
    // another calendar since.
    targetFor: (calendars) =>
        NativeCalendarChoice.of(settings).targetIn(calendars),
  );
});

/// Moves and cancellations followed into the device calendar while the app
/// runs. Started when the session is ready.
final inviteCalendarFollowerProvider = Provider<InviteCalendarFollower?>((ref) {
  final calendar = ref.watch(inviteCalendarProvider);
  if (calendar == null) return null;
  final follower = InviteCalendarFollower(
    ref.watch(chatRepositoryProvider).watchCalendarInvites(),
    calendar,
  );
  ref.onDispose(follower.dispose);
  return follower;
});

/// A span of days the calendar screen shows: from midnight to midnight.
typedef DayRange = ({DateTime from, DateTime to});

/// The device events in [DayRange], from the calendars the user chose, in
/// order — cancelled ones left out. Empty without read access.
final deviceEventsProvider = FutureProvider.autoDispose
    .family<List<DeviceEvent>, DayRange>((ref, range) async {
      final access = await ref.watch(nativeCalendarAccessProvider.future);
      if (!access.canRead) return const [];
      final calendar = ref.watch(nativeCalendarProvider);
      final ids = ref.watch(nativeCalendarChoiceProvider).readIds;
      final events = await calendar.events(
        range.from,
        range.to,
        calendarIds: ids,
      );
      return [
        for (final event in events)
          if (!event.cancelled) event,
      ]..sort(compareCalendarEvents);
    });

/// The calendar id the shared (ICS) calendars' events carry on the calendar
/// screen. Not a device calendar: nothing on the phone has this id.
const kSharedCalendarId = 'sennit:shared';

/// Whether [event] comes from a shared (ICS) calendar rather than the phone:
/// read-only, and not in the calendar app.
bool isSharedCalendarEvent(DeviceEvent event) =>
    event.calendarId == kSharedCalendarId;

/// The shared calendars as last read, or null when there are none.
/// Invalidate it to try the ones that failed again.
final sharedCalendarReadProvider =
    FutureProvider.autoDispose<SharedCalendarRead?>((ref) async {
      final shared = ref.watch(icsCalendarProvider);
      return shared == null ? null : readSharedCalendars(shared);
    });

/// The shared calendars' occurrences in [range] as calendar screen events,
/// from those that could be read; [sharedCalendarReadProvider] says how many
/// could not.
final sharedCalendarEventsProvider = FutureProvider.autoDispose
    .family<List<DeviceEvent>, DayRange>((ref, range) async {
      final read = await ref.watch(sharedCalendarReadProvider.future);
      if (read == null) return const [];
      final events = read.events;
      final untitled = weftPlatformL10n().calendarMirrorUntitled;
      return [
        for (final occurrence in events.eventsBetween(range.from, range.to))
          DeviceEvent(
            id:
                'ics:${occurrence.uid}@'
                '${occurrence.start.toUtc().toIso8601String()}',
            calendarId: kSharedCalendarId,
            title: occurrence.title.isEmpty ? untitled : occurrence.title,
            start: occurrence.start,
            end: occurrence.end,
            allDay: occurrence.allDay,
            location: occurrence.location,
            busy: occurrence.busy,
          ),
      ];
    });

/// Everything the calendar screen shows in [range]: the device events from
/// the chosen calendars and the shared (ICS) calendars' events, in order —
/// all-day first on a day, then by start.
final calendarEventsProvider = FutureProvider.autoDispose
    .family<List<DeviceEvent>, DayRange>((ref, range) async {
      final shared = ref.watch(sharedCalendarEventsProvider(range).future);
      final device = await ref.watch(deviceEventsProvider(range).future);
      return [...device, ...await shared]..sort(compareCalendarEvents);
    });

/// All-day first on a day, then by start.
int compareCalendarEvents(DeviceEvent a, DeviceEvent b) {
  if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
  return a.start.compareTo(b.start);
}

/// The device calendar each group chat is linked to, by chat id.
final calendarPinsProvider = Provider<Map<String, String>>((ref) {
  ref.watch(settingsRevisionProvider);
  final raw = storesOrNull(
    ref,
  )?.settings.getJson(WeftSettings.calendarChatPins);
  return {
    for (final MapEntry(:key, :value) in (raw ?? const {}).entries)
      if (value is String) key: value,
  };
});

/// Links [chatId] to [calendarId], or unlinks it when null.
void saveCalendarPin(
  SettingsStore settings,
  String chatId,
  String? calendarId,
) {
  final raw = settings.getJson(WeftSettings.calendarChatPins) ?? const {};
  settings.setJson(WeftSettings.calendarChatPins, {
    for (final MapEntry(:key, :value) in raw.entries)
      if (key != chatId) key: value,
    chatId: ?calendarId,
  });
}

/// How far ahead a group's next event is looked for: further out is not
/// "next" in any sense a chat header should show.
const Duration kGroupNextEventHorizon = Duration(days: 14);

/// The next event in the calendar linked to [chatId] — still running or yet
/// to start, within [kGroupNextEventHorizon] — or null.
final groupNextEventProvider = FutureProvider.autoDispose
    .family<DeviceEvent?, String>((ref, chatId) async {
      final calendarId = ref.watch(calendarPinsProvider)[chatId];
      if (calendarId == null) return null;
      final access = await ref.watch(nativeCalendarAccessProvider.future);
      if (!access.canRead) return null;
      final now = DateTime.now();
      final events = await ref
          .watch(nativeCalendarProvider)
          .events(
            now,
            now.add(kGroupNextEventHorizon),
            calendarIds: {calendarId},
          );
      final upcoming = [
        for (final event in events)
          if (!event.cancelled && event.end.isAfter(now)) event,
      ]..sort((a, b) => a.start.compareTo(b.start));
      return upcoming.firstOrNull;
    });
