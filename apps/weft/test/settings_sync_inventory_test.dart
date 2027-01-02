import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

/// Every setting either goes to the account's other devices or is named here
/// with the reason why it stays. A new one that is in neither fails, so that
/// none is left out by oversight.
void main() {
  const staysHere = {
    'media.': 'downloads fit the network and the storage of one device',
    'calendar.': 'calendars of this device; their ids mean nothing elsewhere',
    'contacts.': 'needs the permission for this device’s address book',
    'rooms.': 'what this device has seen',
    'bridges.': 'what was announced on this device',
    'send.': 'messages that failed on this device',
    'onboarding.': 'the first start of this install',
    'auth.': 'the last sign-in on this device',
    'whats_new.': 'the version of this install',
    'attention.': 'whose turn it is in the chat list of this device',
    'tip_signs.': 'what this device has noticed; only the answers travel',
    'usage.': 'whether this device may be counted, and the day it last was',
    'review.': 'the store’s rating prompt on this device',
    'update.': 'updates of this install',
    'call.': 'a call rings where it rings',
    'mcp.': 'a server that runs on this device',
    'sync.': 'whether this device takes part, and its id',
    'privacy.snapshot_': 'widgets and watch of this device',
    'ai.source': 'which AI this device can use',
    'ai.on_device_': 'a downloaded model is a file on this device',
    'ai.sennit_ai': 'paid for by this device’s store account',
    'transcribe.local_model': 'a downloaded model',
    'search.local_model': 'a downloaded model',
    'inbox.last_': 'where the inbox was left on this device',
    'notify.permission_asked': 'each system asks for itself',
    'notify.task_asked': 'each system asks for itself',
    'notify.push_': 'each device registers for push itself',
    'notify.connection_': 'the connection of this device',
    'notify.reply_reminder_': 'reminders this device queued, and AI answers',
    'notify.reply_reminders_queued': 'reminders this device queued',
    'notify.own_reactions': 'what this device has seen',
  };

  final source = File(
    '../../packages/weft_store/lib/src/settings_store.dart',
  ).readAsStringSync();
  final keys = {
    for (final match in RegExp(
      r"static const String \w+ =\s*'([a-z_]+\.[a-z_.]*)'",
    ).allMatches(source.substring(source.indexOf('class WeftSettings'))))
      match[1]!,
  };

  test('every setting syncs or says why not', () {
    expect(keys.length, greaterThan(100));
    final unexplained = {
      for (final key in keys)
        if (!SyncPolicy.syncsSetting(key) &&
            !staysHere.keys.any(key.startsWith))
          key,
    };
    expect(unexplained, isEmpty);
  });

  test('no reason is left over', () {
    for (final prefix in staysHere.keys) {
      expect(
        keys.where((k) => k.startsWith(prefix) && !SyncPolicy.syncsSetting(k)),
        isNotEmpty,
        reason: prefix,
      );
    }
  });

  test('how a device is woken stays its own', () {
    for (final key in [
      'notify.push_mode',
      'notify.push_gateway',
      'notify.connection_migrated',
      'notify.connection_relies_on_push',
    ]) {
      expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
    }
    expect(SyncPolicy.syncsSetting('notify.policy'), isTrue);
  });
}
