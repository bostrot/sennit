import 'dart:convert';

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/broadcast/broadcast_sender.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/share_fixtures.dart';

/// Broadcast lists: the rows they are kept in, finding their people again,
/// `{name}`, and the run that sends to them one by one.
void main() {
  BroadcastList family({
    String id = 'fam',
    List<BroadcastMember> members = const [],
  }) => BroadcastList(
    id: id,
    name: 'Family',
    emoji: '🏡',
    color: 0xFF81C784,
    members: members,
    updatedAt: DateTime.utc(2026, 11, 30),
  );

  group('the rows', () {
    test('a list round-trips, network pick and all', () {
      final list = family(
        members: const [
          BroadcastMember(
            name: 'Ada',
            rooms: ['a/whatsapp', 'a/signal'],
            network: ChatNetwork.signal,
          ),
          BroadcastMember(name: 'Grace', rooms: ['g/matrix']),
        ],
      );
      final back = BroadcastList.decode('fam', list.encode())!;
      expect(back.name, 'Family');
      expect(back.emoji, '🏡');
      expect(back.color, 0xFF81C784);
      expect(back.members, list.members);
      expect(back.updatedAt.isAtSameMomentAs(list.updatedAt), isTrue);
    });

    test('a row this version cannot read is skipped', () {
      expect(BroadcastList.decode('x', 'not json'), isNull);
      expect(BroadcastList.decode('x', '{"name": 3}'), isNull);
      // A member without rooms is nobody to send to.
      final list = BroadcastList.decode(
        'x',
        '{"name":"N","members":[{"name":"Nobody","rooms":[]}]}',
      )!;
      expect(list.members, isEmpty);
    });

    test('create, edit and delete through the store', () {
      final stores = WeftStores.inMemory();
      final container = ProviderContainer(
        overrides: [storesProvider.overrideWithValue(stores)],
      );
      addTearDown(container.dispose);
      final store = container.read(broadcastListStoreProvider);

      store
        ..save(family())
        ..save(
          BroadcastList(
            id: 'n',
            name: 'neighbours',
            updatedAt: DateTime.utc(2026),
          ),
        );
      expect(container.read(broadcastListsProvider).map((l) => l.name), [
        'Family',
        'neighbours',
      ]);

      store.save(family().copyWith(name: 'Kin', emoji: () => null));
      final lists = container.read(broadcastListsProvider);
      expect(lists.map((l) => l.name), ['Kin', 'neighbours']);
      expect(lists.first.emoji, isNull);

      store.delete('fam');
      expect(container.read(broadcastListsProvider).map((l) => l.id), ['n']);
    });

    test('only the newest records are kept', () {
      final stores = WeftStores.inMemory();
      final container = ProviderContainer(
        overrides: [storesProvider.overrideWithValue(stores)],
      );
      addTearDown(container.dispose);
      final store = container.read(broadcastListStoreProvider);
      for (var i = 0; i < BroadcastRecord.kept + 3; i++) {
        store.record(
          BroadcastRecord(
            id: 'r$i',
            listName: 'Family',
            text: 'Hi {name}',
            sentAt: DateTime.utc(2026, 1, 1, 0, i),
            deliveries: const [
              BroadcastDelivery(name: 'Ada', room: 'a/matrix', sent: true),
              BroadcastDelivery(name: 'Bo', room: 'b/matrix', sent: false),
            ],
          ),
        );
      }
      final records = container.read(broadcastRecordsProvider);
      expect(records, hasLength(BroadcastRecord.kept));
      expect(records.first.id, 'r${BroadcastRecord.kept + 2}');
      expect(records.first.delivered, 1);
      expect(records.first.deliveries.last.room, 'b/matrix');
    });

    test('lists and records travel with device sync', () {
      expect(
        SyncPolicy.syncsSetting('${WeftSettings.broadcastListPrefix}fam'),
        isTrue,
      );
      expect(
        SyncPolicy.syncsSetting('${WeftSettings.broadcastSentPrefix}r1'),
        isTrue,
      );
    });

    test(
      'a browser may write broadcast rows on the phone and nothing else',
      () {
        final settings = WeftStores.inMemory().settings;
        saveBroadcastRow(settings, {
          'key': '${WeftSettings.broadcastListPrefix}fam',
          'value': family().encode(),
        });
        expect(readBroadcastLists(settings).single.name, 'Family');

        saveBroadcastRow(settings, {
          'key': '${WeftSettings.broadcastListPrefix}fam',
        });
        expect(readBroadcastLists(settings), isEmpty);

        expect(
          () => saveBroadcastRow(settings, {
            'key': 'privacy.screen_shield',
            'value': 'false',
          }),
          throwsArgumentError,
        );
        expect(settings.getString('privacy.screen_shield'), isNull);
      },
    );
  });

  group('finding the people again', () {
    final ada = shareChat(
      id: 'a',
      title: 'Ada Lovelace',
      networks: const [ChatNetwork.whatsapp],
    );
    final adaSignal = shareChat(
      id: 'as',
      title: 'Ada (Signal)',
      networks: const [ChatNetwork.signal],
    );

    test('a person added before a merge is found in the merged chat', () {
      final member = BroadcastMember.ofChat(ada);
      final merged = Chat(
        id: 'merged-1',
        title: 'Ada Lovelace',
        sources: [...ada.sources, ...adaSignal.sources],
      );
      expect(resolveMember(member, [adaSignal, merged])?.id, 'merged-1');
    });

    test('after an unmerge, the half holding most of their rooms wins', () {
      const member = BroadcastMember(
        name: 'Ada',
        rooms: ['a/whatsapp', 'a/telegram', 'as/signal'],
      );
      final telegram = Chat(
        id: 'a2',
        title: 'Ada',
        sources: const [
          ChatSource(roomId: 'a/whatsapp', network: ChatNetwork.whatsapp),
          ChatSource(roomId: 'a/telegram', network: ChatNetwork.telegram),
        ],
      );
      expect(resolveMember(member, [adaSignal, telegram])?.id, 'a2');
    });

    test('someone with no chat left is not found', () {
      final member = BroadcastMember.ofChat(ada);
      expect(resolveMember(member, [adaSignal]), isNull);
    });

    test('is nobody until the user has picked one of two chats', () {
      final member = BroadcastMember(
        name: 'Ada',
        rooms: [...ada.roomIds, ...adaSignal.roomIds],
        undecided: true,
      );
      final read = BroadcastMember.fromJson(
        jsonDecode(jsonEncode(member.toJson())),
      )!;
      expect(read, member);
      expect(resolveMember(read, [ada, adaSignal]), isNull);
      expect(openChoices(read, [ada, adaSignal]), [ada, adaSignal]);
      // The other is not on this device.
      expect(resolveMember(read, [adaSignal]), isNull);
      expect(openChoices(read, [adaSignal]), [adaSignal]);
      expect(openChoices(read, const []), isEmpty);
      // They are one again.
      final merged = Chat(
        id: 'm',
        title: 'Ada',
        sources: [...ada.sources, ...adaSignal.sources],
      );
      expect(resolveMember(read, [merged]), merged);
      expect(
        resolveMember(read.copyWith(undecided: false), [ada, adaSignal]),
        isNotNull,
      );
    });

    test('the network picked for a person wins while the chat has it', () {
      final merged = Chat(
        id: 'm',
        title: 'Ada',
        sources: [...ada.sources, ...adaSignal.sources],
      );
      final onSignal = BroadcastMember.ofChat(
        merged,
        network: ChatNetwork.signal,
      );
      expect(memberNetwork(onSignal, merged), ChatNetwork.signal);
      // Once the Signal half is gone, the chat's own choice.
      expect(memberNetwork(onSignal, ada), ChatNetwork.whatsapp);
      // Unpicked: the chat's preferred or last-used network.
      final preferring = shareChat(
        id: 'p',
        networks: const [ChatNetwork.whatsapp, ChatNetwork.signal],
        preferredSendNetwork: ChatNetwork.signal,
      );
      expect(
        memberNetwork(BroadcastMember.ofChat(preferring), preferring),
        ChatNetwork.signal,
      );
    });
  });

  group('{name}', () {
    test('is the first name', () {
      expect(
        personalise('Hi {name}, dinner?', 'Ada Lovelace'),
        'Hi Ada, dinner?',
      );
      expect(personalise('{name}! {name}!', 'Grace'), 'Grace! Grace!');
      expect(personalise('No placeholder', 'Ada'), 'No placeholder');
    });

    test('drops what a display name puts after the first word', () {
      expect(firstName('Ada, the Countess'), 'Ada');
      expect(firstName('  Grace   Hopper '), 'Grace');
      expect(firstName('Ada (work)'), 'Ada');
    });

    test('greets a number or an address as a whole', () {
      expect(firstName('+49 170 1234567'), '+49 170 1234567');
      expect(firstName('ada@example.org'), 'ada@example.org');
      expect(firstName(''), '');
    });
  });

  group('the run', () {
    BroadcastRecipient to(String id, ChatNetwork network) => BroadcastRecipient(
      shareChat(id: id, title: '$id person', networks: [network]),
      via: network,
    );

    test('each recipient gets their own words, in order', () async {
      final sent = <String>[];
      final run = BroadcastRun(
        recipients: [
          to('ada', ChatNetwork.matrix),
          to('bo', ChatNetwork.matrix),
        ],
        parts: const [BroadcastText('Hi {name}')],
        send: (r, part) async {
          sent.add('${r.chat.id}: ${(part as BroadcastText).textFor(r)}');
          return null;
        },
        pause: (_) async => fail('Matrix needs no pause'),
      );
      await run.start();
      expect(sent, ['ada: Hi ada', 'bo: Hi bo']);
      expect(run.states, everyElement(BroadcastState.sent));
      expect(run.finished, isTrue);
    });

    test('pauses a little between people on a bridged network', () async {
      final pauses = <Duration>[];
      final run = BroadcastRun(
        recipients: [
          for (final id in ['a', 'b', 'c']) to(id, ChatNetwork.whatsapp),
        ],
        parts: const [BroadcastText('hello')],
        send: (_, _) async => null,
        pause: (gap) async => pauses.add(gap),
        random: Random(1),
      );
      await run.start();
      // Between people, not before the first.
      expect(pauses, hasLength(2));
      for (final gap in pauses) {
        expect(gap.inMilliseconds, inInclusiveRange(1200, 3500));
      }
      // Not the same gap twice: a fixed rhythm is a pattern too.
      expect(pauses.first, isNot(pauses.last));
    });

    test('a failure is reported per person and retried alone', () async {
      final sent = <String>[];
      final failing = {'bo'};
      final photo = AttachmentSource(
        filename: '/tmp/p.jpg',
        sizeBytes: 10,
        header: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xE0]),
      );
      final run = BroadcastRun(
        recipients: [
          to('ada', ChatNetwork.matrix),
          to('bo', ChatNetwork.matrix),
        ],
        parts: [const BroadcastText('hi'), BroadcastFile(photo)],
        send: (r, part) async {
          final what = part is BroadcastFile ? 'photo' : 'text';
          // Bo's text goes; his photo does not.
          if (failing.contains(r.chat.id) && part is BroadcastFile) {
            return 'too big';
          }
          sent.add('${r.chat.id} $what');
          return null;
        },
        pause: (_) async {},
      );
      await run.start();
      expect(run.states, [BroadcastState.sent, BroadcastState.failed]);
      expect(run.problems[1], ['too big']);
      expect(run.failedCount, 1);

      failing.clear();
      sent.clear();
      await run.retry();
      // Only what did not arrive: no second "hi" for Bo, nothing for Ada.
      expect(sent, ['bo photo']);
      expect(run.states, everyElement(BroadcastState.sent));
      expect(run.problems[1], isEmpty);
    });

    test('a throwing send is a failure, not a crash', () async {
      final run = BroadcastRun(
        recipients: [to('ada', ChatNetwork.matrix)],
        parts: const [BroadcastText('hi')],
        send: (_, _) async => throw StateError('gone'),
        pause: (_) async {},
      );
      await run.start();
      expect(run.states.single, BroadcastState.failed);
      expect(run.problems.single.single, contains('gone'));
    });
  });
}
