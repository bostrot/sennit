import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/connection_policy.dart';
import 'package:weft/services/notifications/push_registration.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  late SettingsStore settings;

  setUp(() {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    settings = SettingsStore(db);
  });

  ConnectionStep settle(PushRegistrationStatus status, {bool? on}) =>
      settleConnection(settings: settings, status: status, connectionOn: on);

  test('a working pusher turns the connection off once', () {
    expect(
      settle(PushRegistrationStatus.registered, on: true),
      ConnectionStep.turnOff,
    );
    // Switched back on by the user beside the pusher: theirs to keep.
    expect(
      settle(PushRegistrationStatus.unchanged, on: true),
      ConnectionStep.none,
    );
  });

  test('a pusher already working beside a connection that is off', () {
    expect(
      settle(PushRegistrationStatus.registered, on: false),
      ConnectionStep.none,
    );
    expect(
      settle(PushRegistrationStatus.registered, on: true),
      ConnectionStep.none,
      reason: 'the one look has been had',
    );
  });

  test('push failing after it replaced the connection offers it once', () {
    settle(PushRegistrationStatus.registered, on: true);
    expect(
      settle(PushRegistrationStatus.failed, on: false),
      ConnectionStep.offer,
    );
    expect(
      settle(PushRegistrationStatus.noToken, on: false),
      ConnectionStep.none,
    );
  });

  test('a setup that skipped the connection gets it offered on failure', () {
    settings.setBool(WeftSettings.notifyConnectionReliesOnPush, value: true);
    expect(
      settle(PushRegistrationStatus.noToken, on: false),
      ConnectionStep.offer,
    );
  });

  test('push never relied on is not followed by an offer', () {
    expect(
      settle(PushRegistrationStatus.failed, on: false),
      ConnectionStep.none,
    );
    expect(settle(PushRegistrationStatus.off, on: false), ConnectionStep.none);
  });

  test(
    'nothing to decide while undecided, on desktop or without a channel',
    () {
      expect(
        settle(PushRegistrationStatus.undecided, on: true),
        ConnectionStep.none,
      );
      expect(
        settle(PushRegistrationStatus.unsupportedPlatform, on: true),
        ConnectionStep.none,
      );
      expect(settle(PushRegistrationStatus.registered), ConnectionStep.none);
      expect(settings.getBool(WeftSettings.notifyConnectionMigrated), isFalse);
    },
  );
}
