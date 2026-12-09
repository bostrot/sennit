import 'package:weft/services/agenda/native_calendar.dart';

/// A device calendar held in memory: what the plugin would say, and a record
/// of what was written, for tests of everything above the plugin.
class FakeNativeCalendar implements NativeCalendar {
  FakeNativeCalendar({
    this.accessNow = CalendarAccess.full,
    this.grantOnRequest = CalendarAccess.full,
    List<DeviceCalendarInfo>? calendars,
    List<DeviceEvent>? events,
  }) : _calendars = [...calendars ?? defaultCalendars],
       stored = [...?events];

  static const defaultCalendars = [
    DeviceCalendarInfo(
      id: 'home',
      name: 'Familie',
      account: 'davx5@stalwart.example',
      colorHex: '#2E7D32',
      primary: true,
    ),
    DeviceCalendarInfo(
      id: 'work',
      name: 'Work',
      account: 'me@work.example',
      colorHex: '#1565C0',
    ),
    DeviceCalendarInfo(
      id: 'holidays',
      name: 'Holidays',
      account: 'ICSx5',
      readOnly: true,
    ),
  ];

  CalendarAccess accessNow;

  /// Where an event goes when no calendar is named.
  String defaultCalendarId = 'home';

  /// What a request turns [accessNow] into.
  CalendarAccess grantOnRequest;
  int requests = 0;
  int settingsOpened = 0;

  /// Answers writes with an id but keeps nothing, as a calendar provider
  /// that silently drops an insert would.
  bool dropWrites = false;
  final List<DeviceCalendarInfo> _calendars;

  /// Every event, as the store holds it.
  final List<DeviceEvent> stored;
  var _nextId = 1;

  @override
  bool get supported => accessNow != CalendarAccess.unsupported;

  @override
  Future<CalendarAccess> access() async => accessNow;

  @override
  Future<CalendarAccess> requestAccess() async {
    requests++;
    return accessNow = grantOnRequest;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  @override
  Future<List<DeviceCalendarInfo>> calendars() async =>
      accessNow.canRead ? [..._calendars] : throw StateError('no read access');

  @override
  Future<List<DeviceEvent>> events(
    DateTime from,
    DateTime to, {
    Set<String>? calendarIds,
  }) async {
    if (!accessNow.canRead) throw StateError('no read access');
    return [
      for (final event in stored)
        if ((calendarIds == null || calendarIds.contains(event.calendarId)) &&
            event.start.isBefore(to) &&
            event.end.isAfter(from))
          event,
    ];
  }

  @override
  Future<DeviceEvent?> event(String id) async {
    for (final event in stored) {
      if (event.id == id) return event;
    }
    return null;
  }

  @override
  Future<String> create(String? calendarId, DeviceEventDraft draft) async {
    if (!accessNow.canWrite) throw StateError('no write access');
    final id = 'e${_nextId++}';
    if (dropWrites) return id;
    stored.add(_from(id, calendarId ?? defaultCalendarId, draft));
    reminders[id] = draft.reminders;
    return id;
  }

  @override
  Future<void> update(String id, DeviceEventDraft draft) async {
    final index = stored.indexWhere((event) => event.id == id);
    if (index < 0) throw StateError('no event $id');
    stored[index] = _from(id, stored[index].calendarId, draft);
    reminders[id] = draft.reminders;
  }

  /// Answers deletes without an error but keeps the event, as a calendar
  /// provider that ignores the write would.
  bool ignoreDeletes = false;

  /// Thrown by [delete], after it did (or did not) remove the event.
  Object? deleteError;

  /// Ids passed to [delete].
  final List<String> deleted = [];

  @override
  Future<void> delete(String id) async {
    deleted.add(id);
    if (!ignoreDeletes) stored.removeWhere((event) => event.id == id);
    if (deleteError case final error?) throw error;
  }

  /// Events shown in the system calendar, by id.
  final List<String> opened = [];

  @override
  Future<void> open(String id) async => opened.add(id);

  static DeviceEvent _from(String id, String calendarId, DeviceEventDraft d) =>
      DeviceEvent(
        id: id,
        calendarId: calendarId,
        title: d.title,
        start: d.start,
        end: d.end,
        allDay: d.allDay,
        location: d.location,
        notes: d.notes,
        url: d.url,
        tentative: d.tentative,
        reminders: d.reminders,
      );

  /// Reminders written per event id, as the provider's Reminders rows.
  final Map<String, List<Duration>> reminders = {};

  /// Calendars removed through [deleteCalendar].
  final List<String> deletedCalendars = [];

  @override
  Future<String> createCalendar(String name, {String? colorHex}) async {
    if (!accessNow.canRead) throw StateError('no full access');
    final id = 'cal${_nextId++}';
    _calendars.add(
      DeviceCalendarInfo(id: id, name: name, account: name, colorHex: colorHex),
    );
    return id;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    _calendars.removeWhere((calendar) => calendar.id == id);
    stored.removeWhere((event) => event.calendarId == id);
    deletedCalendars.add(id);
  }
}
