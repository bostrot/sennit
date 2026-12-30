/// Settings that are kept and written back whole, while device sync brings
/// another device's: the next change here must be made to those, not to what
/// was read at the start of the app.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/auto_reply_providers.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/quick_message_providers.dart';
import 'package:weft/app/reply_reminder_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/quick_messages_screen.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft/services/ai/quick_messages.dart';
import 'package:weft/services/status/status_feed.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_autoreply/weft_autoreply.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/golden_harness.dart';

const _here = '!here:example.org';
const _there = '!there:example.org';

/// One device: its stores, and the app's providers on them.
class _Device {
  _Device(this.name) {
    app = ProviderContainer(
      overrides: [storesProvider.overrideWithValue(stores)],
    );
  }

  final String name;
  final WeftStores stores = WeftStores.inMemory(secretStore: _Keychain());
  late final ProviderContainer app;

  late final StoreSyncLocal local = StoreSyncLocal(
    stores,
    onSettingsChanged: () => app.read(settingsRevisionProvider.notifier).bump(),
    onMergesChanged: () {},
  );

  Future<SyncOutcome> sync(Map<String, Map<String, Object?>> server) =>
      DeviceSync(channel: _Channel(server), local: local, deviceId: name).run();

  /// Keeps [provider] alive and counts how often it says something new.
  List<Object?> follow(ProviderListenable<Object?> provider) {
    final heard = <Object?>[];
    app.listen(provider, (_, next) => heard.add(next));
    return heard;
  }

  NotificationPolicy get policy => app.read(notificationPolicyProvider);
  NotificationPolicy get storedPolicy => NotificationPolicy.fromJson(
    stores.settings.getJson(WeftSettings.notifyPolicy),
  );

  void close() {
    app.dispose();
    stores.dispose();
  }
}

/// Account data, shared by both devices.
class _Channel implements SyncChannel {
  _Channel(this.data);
  final Map<String, Map<String, Object?>> data;

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => data[type];

  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
}

class _Keychain extends SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

AutoReplyRule _rule(String id) => AutoReplyRule(id: id, name: id, prompt: 'p');
QuickMessage _message(String id) =>
    QuickMessage(id: id, title: id, prompt: 'p');

/// One setting: what follows it, what another device has, a change made here,
/// and the two things that have to be stored afterwards.
class _Case {
  const _Case(this.key, this.provider, this.theirs, this.change, this.both);
  final String key;
  final ProviderListenable<Object?> provider;
  final Map<String, Object?> Function() theirs;
  final void Function(ProviderContainer app) change;
  final (String, String) both;
}

final _cases = <String, _Case>{
  'the notification settings': _Case(
    WeftSettings.notifyPolicy,
    notificationPolicyProvider,
    () => NotificationPolicy().muteChat(_there).toJson(),
    (app) => app.read(notificationPolicyProvider.notifier).muteChat(_here),
    (_here, _there),
  ),
  'the reply reminders': _Case(
    WeftSettings.notifyReplyReminders,
    replyReminderSettingsProvider,
    () => ReplyReminderSettings()
        .withChatExcluded(_there, excluded: true)
        .toJson(),
    (app) => app
        .read(replyReminderSettingsProvider.notifier)
        .setChatExcluded(_here, excluded: true),
    (_here, _there),
  ),
  'the auto-reply rules': _Case(
    WeftSettings.autoReplyRules,
    autoReplyRulesProvider,
    () => AutoReplyRule.listToJson([_rule('there')]),
    (app) => app.read(autoReplyRulesProvider.notifier).save(_rule('here')),
    ('"here"', '"there"'),
  ),
  'the quick messages': _Case(
    WeftSettings.quickMessages,
    quickMessagesProvider,
    () => QuickMessage.listToJson([_message('there')]),
    (app) => app.read(quickMessagesProvider.notifier).save(_message('here')),
    ('"here"', '"there"'),
  ),
  'the networks hidden from All': _Case(
    WeftSettings.inboxHiddenFromAll,
    hiddenFromAllProvider,
    () => {
      'networks': ['signal'],
    },
    (app) =>
        app.read(hiddenFromAllProvider.notifier).toggle(ChatNetwork.whatsapp),
    ('whatsapp', 'signal'),
  ),
  'the hidden statuses': _Case(
    WeftSettings.statusHiddenSenders,
    hiddenStatusSendersProvider,
    () => {
      'senders': ['@there:example.org'],
    },
    (app) => app
        .read(hiddenStatusSendersProvider.notifier)
        .hide('@here:example.org'),
    ('@here:example.org', '@there:example.org'),
  ),
  'the stories seen': _Case(
    WeftSettings.storySeen,
    seenStoriesProvider,
    () => {r'$there': DateTime.now().millisecondsSinceEpoch},
    (app) => app.read(seenStoriesProvider.notifier).markSeen(r'$here'),
    (r'$here', r'$there'),
  ),
};

void main() {
  _Device device(String name) {
    final device = _Device(name);
    addTearDown(device.close);
    return device;
  }

  group('a change here keeps the other device’s', () {
    for (final MapEntry(key: name, value: it) in _cases.entries) {
      test('in $name', () async {
        final here = device('here')..follow(it.provider);
        await here.local.apply({
          SyncKeys.setting + it.key: jsonEncode(it.theirs()),
        });
        it.change(here.app);
        final stored = here.stores.settings.getString(it.key);
        expect(stored, contains(it.both.$1));
        expect(stored, contains(it.both.$2));
      });
    }

    test('in the notes about people', () async {
      final here = device('here')..follow(personMemoryProvider);
      here.stores.settings.setBool(WeftSettings.syncSecrets, value: true);
      await here.local.apply({
        SyncKeys.secret + SecretStore.personMemory: MemoryBook.empty.withNote([
          'a',
        ], 'from there').encode(),
      });
      here.app.read(personMemoryProvider.notifier).saveNote(['b'], 'from here');
      final stored = MemoryBook.decode(here.stores.personMemory);
      expect(stored.noteFor(['a']), 'from there');
      expect(stored.noteFor(['b']), 'from here');
    });
  });

  // The new device has read its own, empty settings long before the user
  // answers "Bring them here".
  test(
    'a chat muted on a new device leaves the shared settings whole',
    () async {
      final server = <String, Map<String, Object?>>{};
      final phone = device('phone')..follow(notificationPolicyProvider);
      final fresh = device('fresh')..follow(notificationPolicyProvider);
      phone.app
          .read(notificationPolicyProvider.notifier)
          .update(
            NotificationPolicy(
              sound: 'bell.mp3',
              quietHours: const QuietHours(
                startMinute: 22 * 60,
                endMinute: 7 * 60,
              ),
            ).muteChat(_there),
          );
      phone.app
          .read(notificationPolicyProvider.notifier)
          .setChatSound(_there, 'horn.mp3');
      final before = phone.policy;
      await phone.sync(server);

      // What the button does.
      fresh.stores.settings.setBool(WeftSettings.syncEnabled, value: true);
      fresh.app.read(settingsRevisionProvider.notifier).bump();
      await fresh.sync(server);
      expect(fresh.policy, before);

      fresh.app.read(notificationPolicyProvider.notifier).muteChat(_here);
      await fresh.sync(server);
      await phone.sync(server);
      final expected = before.muteChat(_here);
      for (final each in [fresh, phone]) {
        expect(each.policy, expected, reason: each.name);
        expect(each.storedPolicy, expected, reason: each.name);
        expect(each.policy.quietHours, isNotNull);
        expect(each.policy.sound, 'bell.mp3');
        expect(each.policy.overrideFor(_there).muted, isTrue);
        expect(each.policy.overrideFor(_there).sound, 'horn.mp3');
      }

      // Nothing left to say: the devices do not keep correcting each other.
      final settled = jsonEncode(server);
      await fresh.sync(server);
      await phone.sync(server);
      expect(jsonEncode(server), settled);
    },
  );

  group('reading again', () {
    for (final MapEntry(key: name, value: it) in _cases.entries) {
      test('$name does not go round in circles', () async {
        final here = device('here');
        final heard = here.follow(it.provider);
        final bumps = here.follow(settingsRevisionProvider);
        it.change(here.app);
        await pumpEventQueue();
        // The change itself, and at most once more for having been stored.
        expect(heard.length, inInclusiveRange(1, 2));
        expect(bumps.length, lessThanOrEqualTo(1));

        // Somebody else's setting is none of its business.
        here.app.read(settingsRevisionProvider.notifier).bump();
        await pumpEventQueue();
        heard.clear();
        for (var i = 0; i < 3; i++) {
          here.stores.settings.setString(WeftSettings.themeMode, '$i');
          here.app.read(settingsRevisionProvider.notifier).bump();
          await pumpEventQueue();
        }
        expect(heard, isEmpty);
      });
    }
  });

  testWidgets('an open editor keeps what is typed while settings arrive', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings.setJson(
      WeftSettings.quickMessages,
      QuickMessage.listToJson([_message('mine')]),
    );
    await pumpWeft(
      tester,
      const QuickMessagesScreen(),
      size: const Size(500, 1200),
      stores: stores,
    );
    await tester.tap(find.text('mine'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'half a thou');
    stores.settings.setJson(
      WeftSettings.quickMessages,
      QuickMessage.listToJson([_message('mine'), _message('there')]),
    );
    final app = ProviderScope.containerOf(
      tester.element(find.byType(TextField).last),
    );
    app.read(settingsRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(find.text('half a thou'), findsOneWidget);
    expect(app.read(quickMessagesProvider), hasLength(2));
  });
}
