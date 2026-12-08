import 'package:device_calendar_plus/device_calendar_plus.dart' as dcp;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/agenda/invite_calendar.dart';
import 'package:weft/services/agenda/native_calendar.dart';

/// "Add to calendar" against the phone's real calendar store.
///
///   adb shell pm grant com.bostrot.weft android.permission.READ_CALENDAR
///   adb shell pm grant com.bostrot.weft android.permission.WRITE_CALENDAR
///   cd apps/weft && flutter test integration_test/device_calendar_save_test.dart -d emulator-5554
///
/// Sets the phone up the way the bug needed it: a local "My calendar" made
/// first — as a phone maker's is — and a synced account's calendar after it,
/// both primary as Android reports them. The event must go to the synced
/// one and read back from the provider before it counts as saved.
///
/// On iOS (`xcrun simctl privacy booted grant calendar com.bostrot.weft`)
/// the event must go to the default calendar for new events and read back.
///
/// `--dart-define=KEEP_CALENDARS=true` leaves the calendars and the event in
/// place, to look at them in the system calendar app afterwards.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const keep = bool.fromEnvironment('KEEP_CALENDARS');

  testWidgets(
    'iOS: a saved event lands in the default calendar and reads back',
    (tester) async {
      final plugin = dcp.DeviceCalendar.instance;
      final device = PluginNativeCalendar();
      expect(await device.access(), CalendarAccess.full);
      final stores = WeftStores.inMemory();
      final invites = InviteCalendar(
        calendar: device,
        settings: stores.settings,
        targetFor: (all) =>
            NativeCalendarChoice.of(stores.settings).targetIn(all),
      );
      final start = DateTime(2026, 12, 9, 8, 30);
      final result = await invites.saveEvent(
        'msg-integration@weft.bostrot.com',
        DeviceEventDraft(
          title: 'Werkstatttermin',
          start: start,
          end: start.add(const Duration(hours: 1)),
          location: 'Automobil Zentrum',
          inviteUid: 'msg-integration@weft.bostrot.com',
        ),
      );
      expect(result.outcome, InviteSaveOutcome.created);
      expect(result.calendar!.primary, isTrue, reason: 'the default one');
      final stored = await plugin.getEvent(result.eventId!);
      expect(stored, isNotNull);
      expect(stored!.calendarId, result.calendar!.id);
      expect(stored.startDate.isAtSameMomentAs(start), isTrue);
      if (!keep) await device.delete(result.eventId!);
    },
    skip: defaultTargetPlatform != TargetPlatform.iOS,
  );

  testWidgets(
    'Android: a saved event lands in the synced calendar',
    (tester) async {
      final plugin = dcp.DeviceCalendar.instance;
      final device = PluginNativeCalendar();
      expect(await device.access(), CalendarAccess.full);

      final local = await plugin.createCalendar(
        name: 'My calendar',
        android: const dcp.CalendarOptionsAndroid(
          accountName: 'My calendar',
          accountType: 'LOCAL',
        ),
      );
      final synced = await plugin.createCalendar(
        name: 'Eric',
        android: const dcp.CalendarOptionsAndroid(
          accountName: 'eric@sync.example',
          accountType: 'com.example.sync',
        ),
      );
      if (!keep) {
        addTearDown(() async {
          await plugin.deleteCalendar(local);
          await plugin.deleteCalendar(synced);
        });
      }

      final calendars = await device.calendars();
      final mine = calendars.firstWhere((c) => c.id == local);
      expect(mine.localOnly, isTrue);
      expect(calendars.firstWhere((c) => c.id == synced).localOnly, isFalse);

      final stores = WeftStores.inMemory();
      final invites = InviteCalendar(
        calendar: device,
        settings: stores.settings,
        targetFor: (all) =>
            NativeCalendarChoice.of(stores.settings).targetIn(all),
      );
      final start = DateTime(2026, 12, 9, 8, 30);
      final result = await invites.saveEvent(
        'msg-integration@weft.bostrot.com',
        DeviceEventDraft(
          title: 'Werkstatttermin',
          start: start,
          end: start.add(const Duration(hours: 1)),
          location: 'Automobil Zentrum',
          inviteUid: 'msg-integration@weft.bostrot.com',
        ),
      );

      expect(result.outcome, InviteSaveOutcome.created);
      expect(result.calendar!.id, synced, reason: 'not the local calendar');
      final stored = await plugin.getEvent(result.eventId!);
      expect(stored, isNotNull);
      expect(stored!.calendarId, synced);
      expect(stored.startDate.isAtSameMomentAs(start), isTrue);
      expect(stored.location, 'Automobil Zentrum');

      // Picked by hand, the local calendar takes the event over: one copy.
      final moved = await invites.saveEvent(
        'msg-integration@weft.bostrot.com',
        DeviceEventDraft(
          title: 'Werkstatttermin',
          start: start,
          end: start.add(const Duration(hours: 1)),
          inviteUid: 'msg-integration@weft.bostrot.com',
        ),
        calendarId: keep ? synced : local,
      );
      expect(moved.saved, isTrue);
      final around = await plugin.listEvents(
        start.subtract(const Duration(days: 1)),
        start.add(const Duration(days: 1)),
        calendarIds: [local, synced],
      );
      expect(around, hasLength(1));
      expect(around.single.calendarId, keep ? synced : local);
    },
    skip: defaultTargetPlatform != TargetPlatform.android,
  );
}
