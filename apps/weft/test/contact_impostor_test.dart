import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/direct_peer.dart' show signalPhoneOf;
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft/services/occasions/occasion_notices.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';

/// Somebody on another server who poses as a contact gets none of the
/// greetings meant for that contact, even when the user says yes to whatever
/// is asked. Every name and number here is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const number = '+4915100012345';
  const lure = '!lure:elsewhere.example';
  const poser = '@whatsapp_4915100012345:elsewhere.example';
  const mallory = '@mallory:elsewhere.example';
  const topic = 'Signal private chat with $number';

  late BridgedGroup account;
  late WeftStores stores;

  setUp(() async {
    account = await BridgedGroup.open();
    stores = WeftStores.inMemory();
  });
  tearDown(() => stores.dispose());

  /// How many greetings go out on Mia's birthday, and in how many chats
  /// somebody is taken for Mia.
  Future<({int sent, int found})> birthday({IdentityStore? store}) async {
    for (final room in account.client.rooms) {
      // Written to before, so it is no message request.
      await account.say(room, '\$hello${room.id}', me, 'Hello');
    }
    final repository = await account.repository(store: store);
    repository
      ..setDeviceContacts(
        ContactBook.fromEntries(const [
          ContactEntry(
            id: 'mia',
            name: 'Mia Sample',
            numbers: [number],
            birthday: '1990-03-14',
          ),
        ]),
      )
      ..debugRebuild();
    stores.settings.setJson(
      kOccasionSettingsKey,
      const OccasionSettings(autoSend: true).toJson(),
    );
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        chatRepositoryProvider.overrideWithValue(repository),
        sennitEditionProvider.overrideWithValue(SennitEdition.community),
        occasionNoticesProvider.overrideWithValue(_NoNotices()),
        deviceContactsReaderProvider.overrideWithValue(
          (_) async => (null, ContactsAccess.denied),
        ),
        deviceContactChangesProvider.overrideWithValue(null),
      ],
    );
    container
      ..listen(chatsProvider, (_, _) {})
      ..listen(contactGreetingsToAskProvider, (_, _) {});
    final chats = await container.read(chatsProvider.future);
    await BridgedGroup.settle();
    // A busy machine may need several seconds for the numbers.
    final asked = Stopwatch()..start();
    while (repository.numbersAwaited) {
      expect(asked.elapsed, lessThan(const Duration(seconds: 20)));
      await BridgedGroup.settle();
    }
    // Numbers that were found are collected before anybody is told.
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    await withClock(Clock.fixed(DateTime(2027, 3, 14, 9, 5)), () async {
      container
          .read(contactGreetingsProvider.notifier)
          .answer(yes: container.read(contactGreetingsToAskProvider));
      final service = container.read(occasionServiceProvider);
      await service.onChats(chats);
      await service.replan();
      await service.settle();
    });
    final found = {
      for (final room in account.client.rooms)
        if (repository.chatForRoom(room.id) case final chat?)
          if (repository.contactBirthdayFor(chat) != null ||
              repository.whoIs(chat).contacts.isNotEmpty)
            chat.id,
    };
    container.dispose();
    await repository.dispose();
    return (sent: account.sent.length, found: found.length);
  }

  const nobody = (sent: 0, found: 0);

  test('the contact is greeted', () async {
    account.bridged(maraWhatsAppRoom, maraWhatsApp, 'M (WA)');
    expect(await birthday(), (sent: 1, found: 1));
  });

  test('and in a chat known by its topic', () async {
    final room = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
    account.topic(room, topic);
    expect(await birthday(), (sent: 1, found: 1));
  });

  test('an account of the same name on another server is not', () async {
    final room = account.direct(lure, poser, 'M (WA)');
    account.portal(
      room,
      'whatsapp',
      '4915100012345@s.whatsapp.net',
      sender: '@whatsappbot:elsewhere.example',
    );
    expect(await birthday(), nobody);
  });

  test('the contact is, in the chat that is theirs', () async {
    account.bridged(maraWhatsAppRoom, maraWhatsApp, 'M (WA)');
    final room = account.direct(lure, poser, 'M (WA)');
    account.portal(room, 'whatsapp', '4915100012345', sender: poser);
    expect(await birthday(), (sent: 1, found: 1));
    expect(account.sentTo, [maraWhatsAppRoom]);
  });

  test('nobody is in a chat merged of the two', () async {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    final store = IdentityStore(db);
    final signal = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
    account.topic(signal, topic);
    final room = account.direct(lure, poser, 'M (WA)');
    account.portal(room, 'whatsapp', '4915100012345', sender: poser);
    for (final (id, network, room) in const [
      (maraSignal, ChatNetwork.signal, maraSignalRoom),
      (poser, ChatNetwork.whatsapp, lure),
    ]) {
      store.upsertHandle(
        NetworkHandle(
          id: id,
          network: network,
          remoteId: id,
          matrixUserId: id,
          roomId: room,
          displayName: 'M',
          unifiedContactId: 'contact_mia',
        ),
      );
    }
    store.saveDecision((
      pair: pairKey(maraSignal, poser),
      verdict: MergeVerdict.merged.name,
      source: MergeDecisionSource.user.name,
      decidedAt: DateTime.utc(2026, 12),
    ));
    expect(await birthday(store: store), nobody);
  });

  test('a room posing as Signal with a number in its topic is not', () async {
    for (final peer in [mallory, '@signal_0a1b2c3e:elsewhere.example']) {
      account = await BridgedGroup.open();
      final room = account.direct(lure, peer, 'M (Signal)');
      account
        ..portal(room, 'signal', '0a1b2c3e', sender: peer)
        ..topic(room, topic, by: peer);
      expect(signalPhoneOf(room), isNull);
      expect(await birthday(), nobody, reason: peer);
    }
  });

  test('nor is a number somebody else put into the topic', () async {
    final room = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
    account.topic(room, topic, by: mallory);
    expect(await birthday(), nobody);
  });

  test('nor a number in the profile of an account elsewhere', () async {
    const other = '@signal_0a1b2c3e:elsewhere.example';
    final room = account.direct(lure, other, 'M (Signal)');
    account
      ..portal(room, 'signal', '0a1b2c3e', sender: other)
      ..identifiers[other] = ['tel:$number'];
    expect(await birthday(), nobody);
  });

  for (final (network, peer) in [
    ('whatsapp', maraWhatsApp),
    ('signal', maraSignal),
  ]) {
    test('nor who sent an invitation in the name of the contact’s '
        '$network account', () async {
      final bot = '@${network}bot:example.org';
      Map<String, Object?> state(
        String type,
        String key,
        String sender,
        Map<String, Object?> content,
      ) => {
        'type': type,
        'state_key': key,
        'sender': sender,
        'content': content,
      };
      Future<void> sync(String kind, Map<String, Object?> room) =>
          account.client.handleSync(
            sdk.SyncUpdate.fromJson({
              'next_batch': kind,
              'rooms': {
                kind: {lure: room},
              },
            }),
          );
      await sync('invite', {
        'invite_state': {
          'events': [
            state('m.room.member', me, peer, {
              'membership': 'invite',
              'is_direct': true,
            }),
            state('m.room.member', peer, peer, {'membership': 'join'}),
            state('m.bridge', network, bot, {
              'bridgebot': bot,
              'protocol': {'id': network},
              'channel': {'id': '4915100012345@s.whatsapp.net'},
            }),
            state('m.room.topic', '', bot, {'topic': topic}),
          ],
        },
      });
      // Accepted: the chat is then one with whoever the invitation named.
      account.client.accountData['m.direct'] = sdk.BasicEvent(
        type: 'm.direct',
        content: {
          peer: [lure],
        },
      );
      await sync('join', {
        'state': {
          'events': [
            for (final id in [me, mallory])
              {
                ...state('m.room.member', id, id, {'membership': 'join'}),
                'event_id': '\$member-$id',
                'origin_server_ts': 1764000000000,
              },
          ],
        },
      });
      expect(await birthday(), nobody);
    });
  }
}

class _NoNotices implements OccasionNotices {
  @override
  Future<void> show(OccasionNotice notice) async {}

  @override
  Future<void> schedule(OccasionNotice notice) async {}

  @override
  Future<void> cancel(int id) async {}
}
