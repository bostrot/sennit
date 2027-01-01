import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/data/chat_nicknames.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/direct_peer.dart' show isBridgedChatWith;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/name_merges.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft/services/sms/sms_platform.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show kAutoReplyKey;
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';
import 'support/sms_fixtures.dart';

/// Which chats are merged without asking, and which get a name and a number
/// out of the address book: those the bridge on the user's own server filed.
/// Every name, number and address is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const number = '+4915100012345';
  const name = 'Mia Sample';
  const otherRoom = '!other:elsewhere.example';
  const telegram = '@telegram_424242:example.org';
  const telegramRoom = '!dm-telegram:example.org';
  const texts = '@imessage_4915100012345:example.org';
  const textsRoom = '!dm-imessage:example.org';
  const matrixAccount = '@miasample:elsewhere.example';
  const numberedAccount = '@whatsapp_4915100012345:elsewhere.example';

  late BridgedGroup account;
  late WeftDatabase db;
  late IdentityStore store;
  late SettingsStore settings;
  final open = <MatrixChatRepository>[];

  setUp(() async {
    account = await BridgedGroup.open();
    db = WeftDatabase.openAt(':memory:');
    store = IdentityStore(db);
    settings = SettingsStore(db);
  });
  tearDown(() async {
    for (final repository in open) {
      await repository.dispose();
    }
    open.clear();
    db.dispose();
  });

  Future<void> settle(MatrixChatRepository repository) async {
    repository.debugRebuild();
    await BridgedGroup.settle();
    repository.debugRebuild();
  }

  Future<MatrixChatRepository> start({
    bool contacts = false,
    SmsChatRepository? sms,
  }) async {
    final repository = await account.repository(
      store: store,
      settings: settings,
      sms: sms,
    );
    open.add(repository);
    if (contacts) {
      repository.setDeviceContacts(
        ContactBook.fromEntries([
          const ContactEntry(name: name, numbers: [number]),
        ]),
      );
    }
    await settle(repository);
    return repository;
  }

  /// A chat the user has written in, so it is no message request.
  Future<sdk.Room> known(sdk.Room room) async {
    await account.say(room, '\$own${room.id}', me, 'Hello');
    return room;
  }

  Future<sdk.Room> signal() async =>
      known(account.bridged(maraSignalRoom, maraSignal, '$name (Signal)'));
  Future<sdk.Room> whatsApp() async =>
      known(account.bridged(maraWhatsAppRoom, maraWhatsApp, '$name (WA)'));

  Map<String, Object?> member(
    String who,
    String by,
    String membership, [
    int? n,
  ]) => {
    'type': 'm.room.member',
    'state_key': who,
    'sender': by,
    'content': {
      'membership': membership,
      'displayname': who == me ? 'Robin' : name,
      'is_direct': true,
    },
    if (n != null) ...{
      'event_id': '\$member$n',
      'origin_server_ts': DateTime(2026, 12, 28).millisecondsSinceEpoch + n,
    },
  };

  /// An open invitation that says it comes from [from], with [also] beside it.
  Future<void> invite(
    String from, {
    List<Map<String, Object?>> also = const [],
  }) => account.client.handleSync(
    sdk.SyncUpdate.fromJson({
      'next_batch': 'invited',
      'rooms': {
        'invite': {
          otherRoom: {
            'invite_state': {
              'events': [
                member(from, from, 'join'),
                member(me, from, 'invite'),
                ...also,
              ],
            },
          },
        },
      },
    }),
  );

  /// The invitation accepted: [who] is really in the room, and writes.
  Future<void> joined(String who) => account.client.handleSync(
    sdk.SyncUpdate.fromJson({
      'next_batch': 'joined',
      'rooms': {
        'join': {
          otherRoom: {
            'summary': {
              'm.joined_member_count': 2,
              'm.invited_member_count': 0,
              'm.heroes': [who],
            },
            'state': {
              'events': [
                member(who, who, 'join', 1),
                member(me, me, 'join', 2),
              ],
            },
            'timeline': {
              'events': [
                {
                  'type': 'm.room.message',
                  'event_id': r'$new',
                  'sender': who,
                  'origin_server_ts': DateTime(
                    2026,
                    12,
                    28,
                    12,
                  ).millisecondsSinceEpoch,
                  'content': {'msgtype': 'm.text', 'body': 'Hello again'},
                },
              ],
              'prev_batch': 'p',
            },
          },
        },
      },
    }),
  );

  Map<String, Object?> filedAs(String network, String id) => {
    'type': 'm.bridge',
    'state_key': network,
    'sender': '@${network}bot:example.org',
    'content': {
      'bridgebot': '@${network}bot:example.org',
      'protocol': {'id': network},
      'channel': {'id': id},
    },
  };

  void decided(String a, String b, MergeDecisionSource source) =>
      store.saveDecision((
        pair: pairKey(a, b),
        verdict: MergeVerdict.merged.name,
        source: source.name,
        decidedAt: DateTime.utc(2026, 12),
      ));

  Set<String> roomsOf(MatrixChatRepository repository, String room) =>
      repository.chatForRoom(room)!.roomIds.toSet();

  Future<List<String>> answerIn(
    MatrixChatRepository repository,
    String chatId,
  ) async {
    account.sentTo.clear();
    await repository
        .send(chatId, 'My answer')
        .timeout(const Duration(seconds: 4), onTimeout: () {});
    return account.sentTo;
  }

  group('merged by itself:', () {
    test('two chats the bridges filed, also after a restart', () async {
      await whatsApp();
      await known(account.bridged(textsRoom, texts, name));
      const all = {maraWhatsAppRoom, textsRoom};
      for (var run = 0; run < 2; run++) {
        final repository = await start();
        expect(roomsOf(repository, textsRoom), all, reason: 'run $run');
        expect(repository.identityGraph.decisions, hasLength(1));
        expect(
          repository.identityGraph.decisions.map((d) => d.source).toSet(),
          {MergeDecisionSource.auto},
        );
      }
    });

    test('a request only once it was answered', () async {
      await known(account.bridged(textsRoom, texts, name));
      final asks = account.bridged(maraWhatsAppRoom, maraWhatsApp, name);
      await account.say(asks, r'$ask', maraWhatsApp, 'Hello?');
      final repository = await start();
      expect(roomsOf(repository, maraWhatsAppRoom), {maraWhatsAppRoom});
      expect(repository.chatForRoom(maraWhatsAppRoom)!.isPendingRequest, true);

      await account.say(asks, r'$answer', me, 'Hello!');
      await settle(repository);
      expect(roomsOf(repository, maraWhatsAppRoom), {
        textsRoom,
        maraWhatsAppRoom,
      });
    });

    test('once the bridge has filed it', () async {
      await known(account.bridged(textsRoom, texts, name));
      final room = await known(
        account.direct(maraWhatsAppRoom, maraWhatsApp, '$name (WA)'),
      );
      final repository = await start();
      expect(roomsOf(repository, maraWhatsAppRoom), {maraWhatsAppRoom});
      account.portal(room, 'whatsapp', '4915100012345@s.whatsapp.net');
      await settle(repository);
      expect(roomsOf(repository, maraWhatsAppRoom), hasLength(2));
    });

    test('two numbers of one entry in the address book', () async {
      const second = '+4915100054321';
      const other = '@imessage_4915100054321:example.org';
      ContactBook book(List<List<String>> entries) => ContactBook.fromEntries([
        for (final numbers in entries)
          ContactEntry(name: name, numbers: numbers),
      ]);
      await whatsApp();
      await known(account.bridged(textsRoom, other, name));
      final repository = await start();
      expect(roomsOf(repository, textsRoom), {textsRoom});

      // Two people of one name.
      repository.setDeviceContacts(
        book([
          [number],
          [second],
        ]),
      );
      await settle(repository);
      await settle(repository);
      expect(roomsOf(repository, textsRoom), {textsRoom});

      final entry = book([
        [number, second],
      ]);
      // As stored, it does not say that both numbers are one entry's.
      final stored = entry.toCache();
      repository.setDeviceContacts(
        ContactBook.fromCache(stored.names, stored.photos),
      );
      await settle(repository);
      await settle(repository);
      expect(roomsOf(repository, textsRoom), {textsRoom});
      repository.setDeviceContacts(entry);
      await settle(repository);
      await settle(repository);
      expect(roomsOf(repository, textsRoom), {maraWhatsAppRoom, textsRoom});
    });
  });

  test('two chats that have only the name in common are suggested', () async {
    await signal();
    await whatsApp();
    await known(account.bridged(telegramRoom, telegram, name));
    final repository = await start(contacts: true);
    await settle(repository);
    for (final room in [maraSignalRoom, maraWhatsAppRoom, telegramRoom]) {
      expect(roomsOf(repository, room), {room});
    }
    expect(repository.identityGraph.suggestions(), hasLength(3));
  });

  group('under the name the user said yes to:', () {
    Future<void> readUpTo(String room, String event) =>
        account.client.handleSync(
          sdk.SyncUpdate.fromJson({
            'next_batch': 'read$event',
            'rooms': {
              'join': {
                room: {
                  'ephemeral': {
                    'events': [
                      {
                        'type': 'm.receipt',
                        'content': {
                          event: {
                            'm.read': {
                              me: {'ts': 1764000000000},
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              },
            },
          }),
        );

    Future<sdk.Room> asks(String called) async {
      await whatsApp();
      final room = account.bridged(textsRoom, texts, called);
      await account.say(room, r'$ask', texts, 'Hello?');
      return room;
    }

    const both = {maraWhatsAppRoom, textsRoom};

    test('a chat that was only read is not merged', () async {
      final room = await asks(name);
      await readUpTo(textsRoom, r'$ask');
      final repository = await start();
      expect(repository.chatForRoom(textsRoom)!.isPendingRequest, isFalse);
      expect(roomsOf(repository, textsRoom), {textsRoom});

      await account.say(room, r'$answer', me, 'Hello!');
      await settle(repository);
      await settle(repository);
      expect(roomsOf(repository, textsRoom), both);
    });

    test('nor one read while the app runs', () async {
      await asks(name);
      final repository = await start();
      await readUpTo(textsRoom, r'$ask');
      await settle(repository);
      expect(roomsOf(repository, textsRoom), {textsRoom});
    });

    test('a request accepted with a tap is', () async {
      await asks(name);
      final repository = await start();
      await repository.answerChatRequest(textsRoom, ChatRequestAction.accept);
      await settle(repository);
      expect(roomsOf(repository, textsRoom), both);
    });

    test('one that was renamed after the answer is not', () async {
      final room = await asks('Somebody Else');
      await account.say(room, r'$answer', me, 'Who are you?');
      final repository = await start();
      account.member(room, texts, name);
      await account.say(room, r'$ask2', texts, 'It is me');
      await account.say(room, r'$answer2', me, 'Really?');
      await settle(repository);
      expect(repository.chatForRoom(textsRoom)!.title, name);
      expect(roomsOf(repository, textsRoom), {textsRoom});
      // The user can.
      expect(repository.identityGraph.suggestions(), hasLength(1));

      // Nor on a device that only knows the name they have now.
      store = IdentityStore(db = WeftDatabase.openAt(':memory:'));
      settings = SettingsStore(db);
      final elsewhere = await start();
      expect(roomsOf(elsewhere, textsRoom), {textsRoom});
    });

    test('nor one renamed between the tap and the first message', () async {
      final room = await asks('Somebody Else');
      final repository = await start();
      await repository.answerChatRequest(textsRoom, ChatRequestAction.accept);
      account.member(room, texts, name);
      await settle(repository);
      await account.say(room, r'$answer', me, 'Hello!');
      await settle(repository);
      expect(roomsOf(repository, textsRoom), {textsRoom});
    });

    test('nor one accepted when nobody noted the name', () async {
      final room = await asks('Somebody Else');
      room.roomAccountData[kRequestAcceptedType] = sdk.BasicEvent(
        type: kRequestAcceptedType,
        content: const {'accepted': true},
      );
      account.member(room, texts, name);
      final repository = await start();
      expect(roomsOf(repository, textsRoom), {textsRoom});
    });

    test('one the user first answered under that name is', () async {
      final room = await asks('+49 151 00012345');
      account.member(room, texts, name);
      await account.say(room, r'$answer', me, 'Hello!');
      final repository = await start();
      expect(roomsOf(repository, textsRoom), both);
    });

    group('an automatic reply', () {
      const automatic = {
        'msgtype': 'm.text',
        'body': 'I am away',
        kAutoReplyKey: true,
      };

      test('is no answer', () async {
        final room = await asks(name);
        await readUpTo(textsRoom, r'$ask');
        final repository = await start();
        await account.arrive(room, r'$auto', me, automatic);
        await settle(repository);
        await settle(repository);
        expect(roomsOf(repository, textsRoom), {textsRoom});
        // Nor for a device that reads it out of the history.
        expect(roomsOf(await start(), textsRoom), {textsRoom});

        await account.say(room, r'$answer', me, 'Hello!');
        await settle(repository);
        await settle(repository);
        expect(roomsOf(repository, textsRoom), both);
      });

      test('does not accept a request', () async {
        final room = await asks(name);
        final repository = await start();
        await account.arrive(room, r'$auto', me, automatic);
        await settle(repository);
        expect(repository.chatForRoom(textsRoom)!.isPendingRequest, isTrue);
        expect(settings.getString(WeftSettings.acceptedRequests), isNull);
      });

      test('says nothing about the name of the first answer', () async {
        final room = await asks('Somebody Else');
        await account.arrive(room, r'$auto', me, automatic);
        account.member(room, texts, name);
        await account.say(room, r'$answer', me, 'Hello!');
        expect(roomsOf(await start(), textsRoom), both);
      });

      test('could be a message this device cannot read', () async {
        final room = await asks(name);
        await account.arrive(room, r'$sealed', me, {
          'algorithm': 'm.megolm.v1.aes-sha2',
          'ciphertext': 'x',
          'session_id': 'x',
        }, type: sdk.EventTypes.Encrypted);
        await readUpTo(textsRoom, r'$ask');
        expect(roomsOf(await start(), textsRoom), {textsRoom});
      });
    });

    test('not before the server can be asked', () async {
      final room = await asks(name);
      await account.say(room, r'$answer', me, 'Hello!');
      account.offline = true;
      expect(roomsOf(await start(), textsRoom), {textsRoom});
      account.offline = false;
      expect(roomsOf(await start(), textsRoom), both);
    });
  });

  group('the server is asked for the first answer', () {
    /// Two chats of one number, the second without an answer in its history.
    Future<sdk.Room> chats() async {
      await whatsApp();
      final room = account.bridged(textsRoom, texts, name);
      await account.say(room, r'$ask', texts, 'Hello?');
      return room;
    }

    int asked() => account.historyAsked.where((r) => r == textsRoom).length;

    Future<void> passes(MatrixChatRepository repository) async {
      for (var i = 0; i < 6; i++) {
        await settle(repository);
      }
    }

    http.Response none() => http.Response(
      '{"chunk":[],"start":"here"}',
      200,
      headers: {'content-type': 'application/json'},
    );

    test('once for each newest message', () async {
      final room = await chats();
      await account.say(room, r'$one', me, 'Hello!');
      account.historyOf = (id) => id == textsRoom ? none() : null;
      final repository = await start();
      await passes(repository);
      // For the user's messages, for theirs, and for anybody else's.
      expect(asked(), 3);
      expect(roomsOf(repository, textsRoom), {textsRoom});

      account.historyOf = null;
      await account.say(room, r'$two', me, 'Are you there?');
      await passes(repository);
      expect(roomsOf(repository, textsRoom), hasLength(2));
      // The answers, and the names.
      expect(asked(), 5);
    });

    test('not for a message that was not sent', () async {
      final room = await chats();
      room.lastEvent = account.unsent(room, 'Hello!');
      account.historyOf = (id) => id == textsRoom ? none() : null;
      final repository = await start();
      await passes(repository);
      expect(asked(), 3);
      // Another try, and still not sent.
      room.lastEvent = account.unsent(room, 'Hello again!');
      await passes(repository);
      expect(asked(), 3);
      expect(roomsOf(repository, textsRoom), {textsRoom});
    });

    /// Too many questions; the next one after [wait].
    void limit(Duration wait) => account.historyOf = (_) => http.Response(
      '{"errcode":"M_LIMIT_EXCEEDED","error":"",'
      '"retry_after_ms":${wait.inMilliseconds}}',
      429,
    );

    test('not again before it says so', () async {
      final room = await chats();
      await account.say(room, r'$one', me, 'Hello!');
      // Longer than any test takes, however busy the machine.
      limit(const Duration(hours: 1));
      final repository = await start();
      final first = account.historyAsked.length;
      expect(first, isPositive);
      await passes(repository);
      expect(account.historyAsked, hasLength(first));
      expect(roomsOf(repository, textsRoom), {textsRoom});
    });

    test('again once it may be', () async {
      final room = await chats();
      await account.say(room, r'$one', me, 'Hello!');
      limit(const Duration(seconds: 1));
      final repository = await start();
      expect(account.historyAsked, isNotEmpty);
      expect(roomsOf(repository, textsRoom), {textsRoom});

      account.historyOf = null;
      final waited = Stopwatch()..start();
      while (roomsOf(repository, textsRoom).length < 2 &&
          waited.elapsed < const Duration(seconds: 20)) {
        await passes(repository);
      }
      expect(roomsOf(repository, textsRoom), hasLength(2));
    });
  });

  group('stays a chat of its own:', () {
    for (final (what, peer) in [
      ('an ordinary account', matrixAccount),
      ('one with a number in its name', numberedAccount),
      ('one called like a messenger', '@whatsapp_mia:elsewhere.example'),
    ]) {
      test('$what of the same name', () async {
        await signal();
        final room = await known(account.direct(otherRoom, peer, name));
        account.portal(room, 'whatsapp', '1', sender: peer);
        final repository = await start(contacts: true);
        expect(roomsOf(repository, otherRoom), {otherRoom});
        expect(roomsOf(repository, maraSignalRoom), {maraSignalRoom});
        expect(repository.identityGraph.handleFor(peer)!.phoneE164, isNull);
      });

      test('$what that invites and then writes', () async {
        await signal();
        final repository = await start(contacts: true);
        final chat = repository.chatForRoom(maraSignalRoom)!.id;

        await invite(peer);
        await settle(repository);
        expect(roomsOf(repository, otherRoom), {otherRoom});
        expect(repository.chatForRoom(otherRoom)!.isPendingRequest, isTrue);

        await joined(peer);
        await settle(repository);
        expect(roomsOf(repository, otherRoom), {otherRoom});
        expect(repository.chatForRoom(otherRoom)!.isPendingRequest, isTrue);
        expect(await answerIn(repository, chat), [maraSignalRoom]);
      });
    }

    test('a room that says it is a Google Voice number', () async {
      await signal();
      const peer = '@gvoice_4915100012345:elsewhere.example';
      final room = await known(account.direct(otherRoom, peer, name));
      account.portal(room, 'gvoice', number, sender: peer);
      final repository = await start(contacts: true);
      expect(repository.identityGraph.handleFor(peer)!.network.id, 'sms');
      expect(roomsOf(repository, otherRoom), {otherRoom});
      expect(repository.identityGraph.handleFor(peer)!.phoneE164, isNull);
    });
  });

  group('the address book', () {
    test('names the chat the bridge filed', () async {
      account.bridged(maraWhatsAppRoom, maraWhatsApp, 'M (WA)');
      final repository = await start(contacts: true);
      final chat = repository.chatForRoom(maraWhatsAppRoom)!;
      expect(chat.title, name);
      expect(chat.isPendingRequest, isFalse);
      expect(repository.whoIs(chat).contacts.single, contains(name));
      expect(
        repository.identityGraph.handleFor(maraWhatsApp)!.phoneE164,
        number,
      );
    });

    test('is not given up for its stored copy, but when turned off', () async {
      await whatsApp();
      final repository = await start();
      final book = ContactBook.fromEntries(const [
        ContactEntry(
          name: name,
          id: '7',
          numbers: [number],
          birthday: '1990-03-14',
        ),
      ]);
      ContactBirthday? found() => repository.contactBirthdayFor(
        repository.chatForRoom(maraWhatsAppRoom)!,
      );
      repository.setDeviceContacts(book);
      await settle(repository);
      expect(found()?.certain, isTrue);

      final stored = book.toCache();
      repository.setDeviceContacts(
        ContactBook.fromCache(stored.names, stored.photos),
      );
      await settle(repository);
      expect(found()?.certain, isTrue);

      repository.setDeviceContacts(ContactBook.empty);
      await settle(repository);
      expect(found(), isNull);
    });

    test('does not name an account elsewhere by the number in it', () async {
      final room = account.direct(otherRoom, numberedAccount, 'M');
      await account.say(room, r'$hello', numberedAccount, 'Hello');
      for (var run = 0; run < 2; run++) {
        final repository = await start(contacts: true);
        final chat = repository.chatForRoom(otherRoom)!;
        expect(chat.title, 'M');
        expect(chat.isPendingRequest, isTrue);
        expect(repository.whoIs(chat).contacts, isEmpty);
      }
    });

    test('nor by a number an older version kept', () async {
      store.upsertHandle(
        const NetworkHandle(
          id: numberedAccount,
          network: ChatNetwork.whatsapp,
          remoteId: '4915100012345',
          matrixUserId: numberedAccount,
          roomId: otherRoom,
          phoneE164: number,
        ),
      );
      // The chat itself is gone.
      final repository = await start(contacts: true);
      expect(
        repository.identityGraph.handleFor(numberedAccount)!.phoneE164,
        isNull,
      );
    });

    test('names somebody the user merged by hand', () async {
      await whatsApp();
      await known(account.direct(otherRoom, matrixAccount, 'M'));
      final repository = await start(contacts: true);
      await repository.mergeHandles(maraWhatsApp, matrixAccount);
      await settle(repository);
      expect(roomsOf(repository, otherRoom), hasLength(2));

      account.client.rooms.removeWhere((room) => room.id == maraWhatsAppRoom);
      await settle(repository);
      final alone = repository.chatForRoom(otherRoom)!;
      expect(alone.roomIds, [otherRoom]);
      expect(alone.title, name);
    });
  });

  group('an invitation in the name of the contact’s own account', () {
    for (final also in [
      <Map<String, Object?>>[],
      [filedAs('whatsapp', '4915100012345@s.whatsapp.net')],
    ]) {
      final what = also.isEmpty ? '' : ' that says who filed it';
      test('stays a request$what', () async {
        await signal();
        await whatsApp();
        decided(maraSignal, maraWhatsApp, MergeDecisionSource.auto);
        final repository = await start(contacts: true);
        final chat = repository.chatForRoom(maraWhatsAppRoom)!.id;
        await invite(maraWhatsApp, also: also);
        await settle(repository);

        const theirs = {maraSignalRoom, maraWhatsAppRoom};
        expect(roomsOf(repository, maraWhatsAppRoom), theirs);
        expect(roomsOf(repository, otherRoom), {otherRoom});
        final asks = repository.chatForRoom(otherRoom)!;
        expect(asks.isPendingRequest, isTrue);
        expect(repository.whoIs(asks).contacts, isEmpty);

        // Accepted, it counts as a chat with whoever it named.
        account.client.accountData['m.direct'] = sdk.BasicEvent(
          type: 'm.direct',
          content: {
            maraSignal: [maraSignalRoom],
            maraWhatsApp: [maraWhatsAppRoom, otherRoom],
          },
        );
        await joined(matrixAccount);
        await settle(repository);
        expect(roomsOf(repository, maraWhatsAppRoom), theirs);
        expect(repository.chatForRoom(otherRoom)!.isPendingRequest, isTrue);
        expect(await answerIn(repository, chat), hasLength(1));
        expect(account.sentTo, isNot(contains(otherRoom)));
      });
    }

    test('does not get the name when it is the only one', () async {
      await invite(maraWhatsApp);
      final repository = await start(contacts: true);
      expect(repository.identityGraph.handleFor(maraWhatsApp)!.phoneE164, null);
      expect(repository.chatForRoom(otherRoom)!.isPendingRequest, isTrue);
    });
  });

  group('already merged', () {
    Future<void> before(MergeDecisionSource source) async {
      final real = await signal();
      final room = account.direct(otherRoom, matrixAccount, name);
      await account.say(room, r'$theirs', matrixAccount, 'New here');
      for (final (id, network, room) in const [
        (maraSignal, ChatNetwork.signal, maraSignalRoom),
        (matrixAccount, ChatNetwork.matrix, otherRoom),
      ]) {
        store.upsertHandle(
          NetworkHandle(
            id: id,
            network: network,
            remoteId: id,
            matrixUserId: id,
            roomId: room,
            displayName: name,
            unifiedContactId: 'contact_mia',
          ),
        );
      }
      decided(maraSignal, matrixAccount, source);
      expect(real.lastEvent, isNotNull);
    }

    test('by itself is taken apart once, and said', () async {
      await before(MergeDecisionSource.auto);
      final repository = await start();
      expect(roomsOf(repository, maraSignalRoom), {maraSignalRoom});
      expect(roomsOf(repository, otherRoom), {otherRoom});
      expect(repository.chatForRoom(otherRoom)!.isPendingRequest, isTrue);
      expect(repository.chatForRoom(otherRoom)!.lastMessage!.body, 'New here');
      // What was open under the contact's id goes on with the contact.
      expect(repository.identityGraph.contactIdOf(maraSignal), 'contact_mia');
      expect(repository.chatForRoom('merged:contact_mia')?.id, maraSignalRoom);
      expect(settings.getString('rooms.separated'), contains(matrixAccount));
      expect(
        settings.getString('rooms.separated'),
        isNot(contains('"id":"$maraSignal"')),
      );

      settings.remove('rooms.separated');
      final again = await start();
      expect(roomsOf(again, otherRoom), {otherRoom});
      expect(settings.getString('rooms.separated'), isNull);
      // Still offered, for the user to decide.
      expect(again.identityGraph.suggestions(), hasLength(1));
      await again.mergeHandles(maraSignal, matrixAccount);
      final kept = await start();
      expect(roomsOf(kept, otherRoom), hasLength(2));
      expect(settings.getString('rooms.separated'), isNull);
    });

    test('while the chat is open, the answer goes to the contact', () async {
      await before(MergeDecisionSource.user);
      final repository = await start();
      expect(roomsOf(repository, otherRoom), hasLength(2));
      final chat = repository.chatForRoom(otherRoom)!.id;
      // Another device took it apart.
      store.saveDecision((
        pair: pairKey(maraSignal, matrixAccount),
        verdict: MergeVerdict.rejected.name,
        source: MergeDecisionSource.auto.name,
        decidedAt: DateTime.utc(2026, 12, 29),
      ));
      repository.reloadSyncedPreferences();
      expect(repository.chatForRoom(chat)?.id, maraSignalRoom);
    });

    test('by hand stays', () async {
      await before(MergeDecisionSource.user);
      final repository = await start();
      expect(roomsOf(repository, otherRoom), {maraSignalRoom, otherRoom});
      expect(settings.getString('rooms.separated'), isNull);
    });

    test('by itself, two chats the bridges filed stay', () async {
      await signal();
      await whatsApp();
      decided(maraSignal, maraWhatsApp, MergeDecisionSource.auto);
      final repository = await start();
      expect(roomsOf(repository, maraSignalRoom), hasLength(2));
      expect(settings.getString('rooms.separated'), isNull);
    });
  });

  group('merged before by name alone:', () {
    /// Signal and WhatsApp in one contact, the second with [say] in it.
    Future<sdk.Room> before({
      Future<void> Function(sdk.Room room)? say,
      MergeDecisionSource source = MergeDecisionSource.auto,
      String called = name,
      bool signalToo = true,
      bool asks = true,
    }) async {
      if (signalToo) await signal();
      final room = account.bridged(maraWhatsAppRoom, maraWhatsApp, called);
      if (asks) await account.say(room, r'$ask', maraWhatsApp, 'Hello?');
      await say?.call(room);
      for (final (id, network, roomId) in const [
        (maraSignal, ChatNetwork.signal, maraSignalRoom),
        (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
      ]) {
        store.upsertHandle(
          NetworkHandle(
            id: id,
            network: network,
            remoteId: id,
            matrixUserId: id,
            roomId: roomId,
            displayName: name,
            unifiedContactId: 'contact_mia',
          ),
        );
      }
      decided(maraSignal, maraWhatsApp, source);
      return room;
    }

    Future<void> answered(sdk.Room room) =>
        account.say(room, r'$answer', me, 'Hello!');

    Future<MatrixChatRepository> settled({bool contacts = false}) async {
      final repository = await start(contacts: contacts);
      await settle(repository);
      return repository;
    }

    void expectNone(MatrixChatRepository repository, {required bool complete}) {
      expect(repository.nameMerges.merges, isEmpty);
      expect(repository.nameMerges.complete, complete);
    }

    const both = {maraSignalRoom, maraWhatsAppRoom};

    void untouched(MatrixChatRepository repository, {Set<String>? unanswered}) {
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      expect(repository.nameMerges.complete, isTrue);
      final merge = repository.nameMerges.merges.single;
      expect(merge.unanswered, unanswered ?? isEmpty);
      expect(SeparatedChats(settings).all, isEmpty);
    }

    // An answer typed in the merged chat went to only one of the two, and that
    // may have been the wrong one.
    for (final (what, silent) in [
      ('one', maraWhatsApp),
      ('the other', maraSignal),
    ]) {
      test('$what of two never answered stays, and is marked', () async {
        const nickname = '${ChatNicknames.namePrefix}$maraWhatsAppRoom';
        settings.setString(nickname, 'Mum');
        if (silent == maraSignal) {
          final own = account.bridged(maraSignalRoom, maraSignal, name);
          await account.say(own, r'$first', maraSignal, 'Hello?');
          await before(signalToo: false, say: answered);
        } else {
          await before();
        }
        final repository = await settled();
        untouched(repository, unanswered: {silent});
        expect(settings.getString(nickname), 'Mum');
      });
    }

    test('nothing is said where the server refuses to tell', () async {
      account.historyOf = (room) => room == maraWhatsAppRoom
          ? http.Response('{"errcode":"M_FORBIDDEN","error":"no"}', 403)
          : null;
      await before();
      untouched(await settled());
    });

    test('two chats never answered stay, and are listed', () async {
      final own = account.bridged(maraSignalRoom, maraSignal, name);
      await account.say(own, r'$first', maraSignal, 'Hello?');
      await before(signalToo: false);
      final repository = await settled();
      untouched(repository, unanswered: {maraSignal, maraWhatsApp});
    });

    test('nor does an empty chat say who it is', () async {
      await before(asks: false);
      final repository = await settled();
      untouched(repository);
    });

    test('nor beside one whose chat is empty', () async {
      account.bridged(maraSignalRoom, maraSignal, name);
      await before(signalToo: false);
      final repository = await settled();
      untouched(repository, unanswered: {maraWhatsApp});
    });

    test('nor is an automatic reply an answer', () async {
      await before(
        say: (room) => account.arrive(room, r'$auto', me, {
          'msgtype': 'm.text',
          'body': 'I am away',
          kAutoReplyKey: true,
        }),
      );
      final repository = await settled();
      untouched(repository, unanswered: {maraWhatsApp});
    });

    test('one accepted with a tap stays', () async {
      final room = await before();
      room.roomAccountData[kRequestAcceptedType] = sdk.BasicEvent(
        type: kRequestAcceptedType,
        content: const {'accepted': true, 'name': name},
      );
      final repository = await settled();
      expect(roomsOf(repository, maraWhatsAppRoom), both);
    });

    for (final (what, sender, type) in [
      // Without double puppeting that is the user, on their other app.
      ('somebody else wrote', '@whatsapp_4915100099999:example.org', null),
      ('the user wrote something unreadable', me, sdk.EventTypes.Encrypted),
    ]) {
      test('one where $what is left to the user', () async {
        await before(
          say: (room) => account.arrive(room, r'$maybe', sender, {
            'msgtype': 'm.text',
            'body': 'Hello!',
          }, type: type ?? sdk.EventTypes.Message),
        );
        final repository = await settled();
        untouched(repository);
      });
    }

    test('one the server cannot be asked about stays', () async {
      await before();
      account.offline = true;
      final repository = await settled();
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      expectNone(repository, complete: false);
    });

    test('the rest is listed, once each is known', () async {
      await before(say: answered);
      final repository = await settled();
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      final (:merges, :complete) = repository.nameMerges;
      expect(complete, isTrue);
      expect(merges.single.name, name);
      expect({for (final c in merges.single.chats) c.roomId}, both);
      expect(merges.single.renamed, isEmpty);

      // The next start need not ask again.
      account.historyAsked.clear();
      expect((await settled()).nameMerges.merges, hasLength(1));
      expect(account.historyAsked, isEmpty);
    });

    test('its accounts have the user names their bridge gives', () async {
      account.identifiers[maraWhatsApp] = ['tel:$number', 'whatsapp:mia.s'];
      await before(say: answered);
      final repository = await settled();
      final chats = repository.nameMerges.merges.single.chats;
      final own = chats.firstWhere((c) => c.matrixUserId == maraWhatsApp);
      expect(await repository.usernameOf(own), 'mia.s');
      expect(repository.lastMessageIn(own)?.body, 'Hello!');
      final other = chats.firstWhere((c) => c != own);
      expect(repository.lastMessageIn(other)?.body, 'Hello');

      // One that could not be asked about is asked about again.
      const late = '@whatsapp_4915100054321:example.org';
      account.identifiers[late] = ['whatsapp:late'];
      const another = NetworkHandle(
        id: late,
        network: ChatNetwork.whatsapp,
        remoteId: '4915100054321',
        matrixUserId: late,
      );
      account.offline = true;
      expect(await repository.usernameOf(another), isNull);
      account.offline = false;
      expect(await repository.usernameOf(another), 'late');

      // Anybody's own server can say anything about its accounts.
      const stranger = '@whatsapp_4915100012345:elsewhere.example';
      account.identifiers[stranger] = ['whatsapp:mia.s'];
      expect(
        await repository.usernameOf(
          const NetworkHandle(
            id: stranger,
            network: ChatNetwork.whatsapp,
            remoteId: '4915100012345',
            matrixUserId: stranger,
          ),
        ),
        isNull,
      );
    });

    test('a renamed account is marked and stays', () async {
      final room = await before(called: 'Somebody Else', say: answered);
      account.member(room, maraWhatsApp, name);
      final repository = await settled();
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      expect(repository.nameMerges.merges.single.renamed, {
        maraWhatsApp: 'Somebody Else',
      });
    });

    test('one merged by hand is neither listed nor taken apart', () async {
      await before(source: MergeDecisionSource.user);
      final repository = await settled();
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      expectNone(repository, complete: true);
    });

    test('nor is one also held together by hand', () async {
      const telegram = '@telegram_424242:example.org';
      const telegramRoom = '!dm-telegram:example.org';
      await before(say: answered);
      await known(account.bridged(telegramRoom, telegram, name));
      final repository = await settled();
      expect(repository.nameMerges.merges, hasLength(1));
      await repository.mergeHandles(maraSignal, telegram);
      expect(repository.nameMerges.merges.single.parts, hasLength(2));
      await repository.mergeHandles(maraWhatsApp, telegram);
      expect(roomsOf(repository, maraWhatsAppRoom), {...both, telegramRoom});
      expectNone(repository, complete: true);
    });

    test('nor is one of the same number', () async {
      await whatsApp();
      final room = account.bridged(textsRoom, texts, name);
      await account.say(room, r'$ask', texts, 'Hello?');
      decided(maraWhatsApp, texts, MergeDecisionSource.auto);
      final repository = await settled();
      expect(roomsOf(repository, textsRoom), {maraWhatsAppRoom, textsRoom});
      expectNone(repository, complete: true);
    });

    test('nor one of an address book entry, on any device', () async {
      const other = '@imessage_4915100054321:example.org';
      await whatsApp();
      await known(account.bridged(textsRoom, other, name));
      decided(maraWhatsApp, other, MergeDecisionSource.auto);
      settings.setBool(WeftSettings.useDeviceContactNames, value: true);
      final repository = await settled();
      // The address book has yet to be read.
      expectNone(repository, complete: false);
      final entry = ContactBook.fromEntries([
        const ContactEntry(name: name, numbers: [number, '+4915100054321']),
      ]);
      repository.setDeviceContacts(entry);
      await settle(repository);
      expectNone(repository, complete: true);
      // The stored copy, which comes with every change of the settings.
      final stored = entry.toCache();
      repository.setDeviceContacts(
        ContactBook.fromCache(stored.names, stored.photos),
      );
      await settle(repository);
      expect(repository.nameMerges.complete, isTrue);

      settings.setBool(WeftSettings.useDeviceContactNames, value: false);
      final desktop = await settled();
      expectNone(desktop, complete: true);
    });

    test('Keep makes it the user’s own', () async {
      await before(say: answered);
      final repository = await settled();
      final undo = repository.keepNameMerge(
        repository.nameMerges.merges.single,
      );
      expect(repository.nameMerges.merges, isEmpty);
      expect(roomsOf(repository, maraWhatsAppRoom), both);
      expect(store.loadDecisions().single.source, 'user');

      repository.restoreNameMerge(undo);
      expect(repository.nameMerges.merges, hasLength(1));
      expect(store.loadDecisions().single.source, 'auto');
    });

    group('Separate', () {
      const telegram = '@telegram_424242:example.org';
      const telegramRoom = '!dm-telegram:example.org';
      const nickname = ChatNicknames.namePrefix;
      const listKey = '${WeftSettings.broadcastListPrefix}friends';
      const everywhere = [maraSignalRoom, maraWhatsAppRoom, telegramRoom];

      /// [before], with a third chat, and with all that a contact can have.
      Future<MatrixChatRepository> three({bool settingsCurrent = true}) async {
        await before(say: answered);
        await known(account.bridged(telegramRoom, telegram, name));
        store.upsertHandle(
          const NetworkHandle(
            id: telegram,
            network: ChatNetwork.telegram,
            remoteId: '424242',
            matrixUserId: telegram,
            roomId: telegramRoom,
            displayName: name,
            unifiedContactId: 'contact_mia',
          ),
        );
        decided(maraSignal, telegram, MergeDecisionSource.auto);
        for (final id in ['merged:contact_mia', ...everywhere]) {
          settings.setString('$nickname$id', 'Mimi');
        }
        settings
          ..setString('draft.merged:contact_mia', 'see you at')
          ..setString(
            listKey,
            BroadcastList(
              id: 'friends',
              name: 'Friends',
              members: const [BroadcastMember(name: 'Mimi', rooms: everywhere)],
              updatedAt: DateTime.utc(2026, 12),
            ).encode(),
          )
          ..setJson(
            kOccasionSettingsKey,
            const OccasionSettings(autoSend: true).toJson(),
          );
        final repository = await account.repository(
          store: store,
          settings: settings,
          settingsCurrent: settingsCurrent,
        );
        open.add(repository);
        await settle(repository);
        await settle(repository);
        expect(roomsOf(repository, telegramRoom), everywhere.toSet());
        return repository;
      }

      Set<NetworkHandle> who(NameMerge merge, Set<String> ids) => {
        for (final chat in merge.chats)
          if (ids.contains(chat.id)) chat,
      };

      NameMergeUndo separate(
        MatrixChatRepository repository, [
        Set<String> ids = const {},
      ]) {
        final merge = repository.nameMerges.merges.single;
        return repository.separateNameMerge(merge, leaving: who(merge, ids));
      }

      BroadcastMember member() =>
          readBroadcastLists(settings).single.members.single;
      Set<String> named() => {
        for (final room in everywhere)
          if (settings.getString('$nickname$room') != null) room,
      };
      bool greets(String room) => OccasionSettings.fromJson(
        settings.getJson(kOccasionSettingsKey),
      ).sendsAutomatically(room);

      test(
        'the picked chat leaves, and what was the contact’s stays',
        () async {
          final repository = await three();
          separate(repository, {maraWhatsApp});
          const rest = {maraSignalRoom, telegramRoom};
          expect(roomsOf(repository, maraWhatsAppRoom), {maraWhatsAppRoom});
          expect(roomsOf(repository, telegramRoom), rest);
          expect(
            repository.chatForRoom(telegramRoom)!.id,
            'merged:contact_mia',
          );
          expect(settings.getString('draft.merged:contact_mia'), 'see you at');
          expect(named(), rest);
          expect(member().rooms, [maraSignalRoom, telegramRoom]);
          expect(member().undecided, isFalse);
          expect(greets(maraWhatsAppRoom), isFalse);
          expect(greets(telegramRoom), isTrue);
          expect(SeparatedChats(settings).held, {maraWhatsAppRoom});
          // The user knows: they did it.
          expect(SeparatedChats(settings).all, isEmpty);
          expect(repository.identityGraph.suggestions(), isEmpty);
          // Of the other two nobody has said anything yet.
          expect(repository.nameMerges.merges.single.chats, hasLength(2));

          separate(repository, {telegram});
          expect(repository.nameMerges.merges, isEmpty);
          expect(settings.getString('draft.$maraSignalRoom'), 'see you at');
          expect(named(), {maraSignalRoom});
          final again = await settled();
          for (final room in everywhere) {
            expect(roomsOf(again, room), {room});
          }
          expect(again.identityGraph.suggestions(), isEmpty);
        },
      );

      test('the rest stays together without who held it together', () async {
        final repository = await three();
        separate(repository, {maraSignal});
        const rest = {maraWhatsAppRoom, telegramRoom};
        expect(roomsOf(repository, maraSignalRoom), {maraSignalRoom});
        expect(roomsOf(repository, telegramRoom), rest);
        expect(named(), rest);
        expect(repository.nameMerges.merges.single.chats, hasLength(2));
      });

      test('several can leave', () async {
        final repository = await three();
        separate(repository, {maraWhatsApp, telegram});
        for (final room in everywhere) {
          expect(roomsOf(repository, room), {room});
        }
        expect(named(), {maraSignalRoom});
        expect(member().rooms, [maraSignalRoom]);
        expect(repository.nameMerges.merges, isEmpty);
        expect(repository.identityGraph.suggestions(), isEmpty);
      });

      test('not sure: all come apart, and nothing is removed', () async {
        final repository = await three();
        separate(repository);
        for (final room in everywhere) {
          expect(roomsOf(repository, room), {room});
          expect(greets(room), isFalse);
        }
        expect(named(), everywhere.toSet());
        expect(SeparatedChats(settings).held, everywhere.toSet());
        expect(
          settings.all().values.where((value) => value == 'see you at'),
          hasLength(1),
        );
        // Nobody on the list gets anything until the user says which it is.
        final chats = [
          for (final room in everywhere) repository.chatForRoom(room)!,
        ];
        expect(member().rooms, everywhere);
        expect(resolveMember(member(), chats), isNull);
        expect(openChoices(member(), chats), hasLength(3));
        final picked = BroadcastMember.ofChat(chats.first);
        expect(resolveMember(picked, chats), chats.first);
        expect(repository.nameMerges.merges, isEmpty);
        expect(repository.identityGraph.suggestions(), isEmpty);
      });

      for (final (what, ids) in [
        ('a picked chat', {maraWhatsApp}),
        ('not being sure', <String>{}),
      ]) {
        test('Undo puts back everything after $what', () async {
          final repository = await three();
          final was = settings.all();
          final undo = separate(repository, ids);
          expect(settings.all(), isNot(was));
          // Newer than the answer, and the user's own.
          settings.setString('$nickname!somebody:example.org', 'Ben');
          repository.restoreNameMerge(undo);
          expect(roomsOf(repository, telegramRoom), everywhere.toSet());
          expect(repository.nameMerges.merges, hasLength(1));
          settings
            ..remove('$nickname!somebody:example.org')
            // Only says which rooms the contact had.
            ..remove(WeftSettings.separatedFormer);
          expect(settings.all(), was);

          // And the next answer counts as the first did.
          separate(repository, {maraWhatsApp});
          expect(named(), {maraSignalRoom, telegramRoom});
          final again = await settled();
          expect(roomsOf(again, telegramRoom), {maraSignalRoom, telegramRoom});
        });
      }

      test('Undo also before the other devices were heard', () async {
        final repository = await three(settingsCurrent: false);
        final undo = separate(repository, {maraWhatsApp});
        expect(named(), everywhere.toSet());
        expect(SeparatedChats(settings).held, {maraWhatsAppRoom});
        repository
          ..restoreNameMerge(undo)
          ..settingsAreCurrent()
          ..debugRebuild();
        expect(named(), everywhere.toSet());
        expect(SeparatedChats(settings).held, isEmpty);

        separate(repository, {maraWhatsApp});
        expect(named(), {maraSignalRoom, telegramRoom});
      });

      test('another device holds back what it would send', () async {
        final repository = await three();
        separate(repository, {maraWhatsApp});
        // The other one has its own list of what it has done.
        settings
          ..remove(WeftSettings.separatedDone)
          ..remove(WeftSettings.separatedHeld)
          ..setString('$nickname$maraWhatsAppRoom', 'Mimi');
        await settled();
        expect(SeparatedChats(settings).held, {maraWhatsAppRoom});
        // Given again since: that is not taken away a second time.
        expect(named(), contains(maraWhatsAppRoom));
      });

      test('merged by hand since, it comes apart as it is', () async {
        final repository = await three();
        separate(repository, {maraWhatsApp});
        await repository.mergeHandles(maraSignal, maraWhatsApp);
        settings
          ..setString('$nickname$maraWhatsAppRoom', 'Mimi')
          ..remove(WeftSettings.separatedHeld);
        repository.reloadSyncedPreferences();
        await repository.unmergeHandle(maraWhatsApp);
        repository.reloadSyncedPreferences();
        expect(roomsOf(repository, maraWhatsAppRoom), {maraWhatsAppRoom});
        expect(named(), everywhere.toSet());
        expect(SeparatedChats(settings).held, isEmpty);
      });
    });
  });

  test('who filed a chat is still known after the app was closed', () async {
    Map<String, Object?> state(Map<String, Object?> event, int n) => {
      ...event,
      'event_id': '\$state$n',
      'origin_server_ts': 1764000000000 + n,
    };
    await account.client.handleSync(
      sdk.SyncUpdate.fromJson({
        'next_batch': 'filed',
        'rooms': {
          'join': {
            maraWhatsAppRoom: {
              'state': {
                'events': [
                  member(maraWhatsApp, maraWhatsApp, 'join', 1),
                  member(me, me, 'join', 2),
                  state(filedAs('whatsapp', '4915100012345@s.whatsapp.net'), 3),
                ],
              },
            },
          },
        },
      }),
    );
    await invite(
      numberedAccount,
      also: [filedAs('whatsapp', '4915100012345@s.whatsapp.net')],
    );
    await joined(numberedAccount);
    final rooms = {
      for (final room in await account.client.database.getRoomList(
        account.client,
      ))
        room.id: room,
    };
    bool filed(String room, String peer) =>
        isBridgedChatWith(rooms[room]!, peer, ChatNetwork.whatsapp);
    expect(filed(maraWhatsAppRoom, maraWhatsApp), isTrue);
    expect(rooms[otherRoom]!.states['m.bridge'], isNotEmpty);
    expect(filed(otherRoom, maraWhatsApp), isFalse);
  });

  test('a chat on this phone’s SMS is merged as before', () async {
    final platform = FakeSmsChannel()
      ..threads = [
        smsThreadRow(addresses: const [number], title: name),
      ];
    final gateway = SmsPlatform(channel: platform.channel);
    final sms = SmsChatRepository(gateway: gateway);
    addTearDown(() async {
      await sms.dispose();
      await gateway.dispose();
      platform.dispose();
    });
    await whatsApp();
    await sms.start();
    final repository = await start(sms: sms, contacts: true);
    expect(
      repository.chatForRoom(maraWhatsAppRoom)!.networks,
      containsAll([ChatNetwork.whatsapp, ChatNetwork.sms]),
    );
  });

  test('many chats are merged in one pass', () async {
    for (var i = 0; i < 1500; i++) {
      for (final (network, id) in [
        ('whatsapp', '49151${10000000 + i}'),
        ('imessage', '49151${10000000 + i}'),
      ]) {
        final room = account.bridged(
          '!$network$i:example.org',
          '@${network}_$id:example.org',
          'Mia ${_word(i)}',
        );
        room.lastEvent = sdk.Event(
          type: sdk.EventTypes.Message,
          content: const {'msgtype': 'm.text', 'body': 'Hello'},
          eventId: '\$own$network$i',
          senderId: me,
          originServerTs: DateTime(2026, 12),
          room: room,
        );
      }
    }
    final repository = await account.repository(store: store);
    open.add(repository);
    int merged() =>
        repository.identityGraph.contacts().where((c) => c.isMerged).length;
    for (var i = 0; i < 100 && merged() == 0; i++) {
      await settle(repository);
    }
    expect(merged(), 1500);
  });
}

/// A surname for [i]: letters only, since a name with a digit is none.
String _word(int i) =>
    'S${[for (var rest = i + 26 * 26; rest > 0; rest ~/= 26) String.fromCharCode(97 + rest % 26)].join()}';
