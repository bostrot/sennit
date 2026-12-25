import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/billing_providers.dart' show kProOwnershipSetting;
import '../../app/localisation.dart' show weftPlatformL10n;
import '../../app/stores.dart';
import '../billing/entitlements.dart';
import 'calendar_mirror.dart';
import 'ics_calendar.dart';
import 'native_calendar.dart';

const _channel = MethodChannel('com.bostrot.weft/calendar_mirror');

/// The `--calendar-mirror` entrypoint: `CalendarMirrorWorker` starts it every
/// few hours while Sennit is closed. Opens the stores, syncs the "Sennit"
/// calendar once — shared calendars fetched again, invitations that ended
/// dropped — and tells the worker it is done. No Matrix client: invitations
/// arrive with the app, and what it saw is in the mirror's own state.
Future<void> runCalendarMirrorBackground() async {
  SharedCalendar? shared;
  try {
    DartPluginRegistrant.ensureInitialized();
    final stores = await WeftStores.open();
    final settings = stores.settings;
    if (settings.getBool(WeftSettings.calendarMirror)) {
      shared = _sharedCalendars(stores);
      await CalendarMirror(
        calendar: PluginNativeCalendar(),
        settings: settings,
        subscribed: () => shared,
        subscribedLost: () => stores.calendarLinksLost,
        untitled: weftPlatformL10n().calendarMirrorUntitled,
      ).sync();
    }
  } on Object catch (error) {
    debugPrint('weft: background calendar sync failed: $error');
  } finally {
    shared?.dispose();
    try {
      await _channel.invokeMethod<void>('done');
    } on Object {
      // The worker gives up waiting on its own.
    }
  }
}

/// The shared ICS calendars, when Pro unlocks them and there are any — as
/// `icsCalendarProvider` decides in the app.
SharedCalendar? _sharedCalendars(WeftStores stores) {
  final unlocked = ProStatus(
    edition: SennitEdition.current,
    storeBillingPlatform:
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS,
    ownership: ProOwnership.fromJson(
      stores.settings.getJson(kProOwnershipSetting),
    ),
  ).unlocks(ProFeature.integrations);
  if (!unlocked) return null;
  final uris = icsUrisFrom(stores.calendarIcsUrl);
  if (uris.isEmpty) return null;
  return IcsCalendarGroup([for (final uri in uris) IcsCalendar(url: uri)]);
}

/// Starts or stops [runCalendarMirrorBackground]'s periodic job. Android
/// only: iOS keeps the calendar in step when Sennit opens.
Future<void> scheduleCalendarMirrorJob({required bool enabled}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await const MethodChannel(
      'com.bostrot.weft/calendar',
    ).invokeMethod<void>('scheduleMirror', {'enabled': enabled});
  } on Object catch (error) {
    debugPrint('weft: calendar job not scheduled: $error');
  }
}
