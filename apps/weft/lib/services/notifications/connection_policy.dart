import 'package:weft_store/weft_store.dart';

import 'push_registration.dart';

/// What to do about the built-in connection after a push registration.
enum ConnectionStep {
  /// Leave it as it is.
  none,

  /// A pusher is delivering and the connection is on: it is a second copy of
  /// the same work, a sync loop held all day behind a notification. Off.
  turnOff,

  /// Push stopped working where it had replaced the connection: offer it.
  offer,
}

/// Decides [ConnectionStep] for [status] and records what was decided.
///
/// The connection is turned off once, on the first registration that works,
/// and never again: a user who switches it back on beside a pusher has chosen
/// that. It is offered back once per time push takes its place and then
/// fails — not on every launch for as long as push stays broken.
///
/// [connectionOn] is null where there is no connection to ask about.
ConnectionStep settleConnection({
  required SettingsStore settings,
  required PushRegistrationStatus status,
  required bool? connectionOn,
}) {
  if (connectionOn == null) return ConnectionStep.none;
  switch (status) {
    case PushRegistrationStatus.registered || PushRegistrationStatus.unchanged:
      final migrated = settings.getBool(WeftSettings.notifyConnectionMigrated);
      settings.setBool(WeftSettings.notifyConnectionMigrated, value: true);
      if (migrated || !connectionOn) return ConnectionStep.none;
      settings.setBool(WeftSettings.notifyConnectionReliesOnPush, value: true);
      return ConnectionStep.turnOff;
    case PushRegistrationStatus.failed ||
        PushRegistrationStatus.noToken ||
        PushRegistrationStatus.off ||
        PushRegistrationStatus.notConfigured:
      if (connectionOn ||
          !settings.getBool(WeftSettings.notifyConnectionReliesOnPush)) {
        return ConnectionStep.none;
      }
      settings.setBool(WeftSettings.notifyConnectionReliesOnPush, value: false);
      return ConnectionStep.offer;
    case PushRegistrationStatus.undecided ||
        PushRegistrationStatus.unsupportedPlatform:
      return ConnectionStep.none;
  }
}
