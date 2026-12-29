import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as device;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/direct_peer.dart' show signalPhoneOf;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/contact/birthday_tiles.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/address_book_repository.dart';
import 'support/bridged_group.dart';
import 'support/golden_harness.dart';

/// Birthdays out of the phone's address book. Every name and number here is
/// invented.

const number = annaNumber;

ContactEntry entry(
  String name, {
  String? birthday,
  List<String> numbers = const [number],
  List<String> accounts = const [],
}) => ContactEntry(
  name: name,
  numbers: numbers,
  birthday: birthday,
  accounts: accounts,
);

void main() {
  group('a birthday as address books write it:', () {
    for (final (raw, read) in const [
      ('1990-03-14', '1990-03-14'),
      ('--03-14', '--03-14'),
      ('--01-02', '--01-02'),
      ('--0314', '--03-14'),
      ('19900314', '1990-03-14'),
      ('1990-3-4', '1990-03-04'),
      ('--3-4', '--03-04'),
      ('1990/03/14', '1990-03-14'),
      ('1990-03-14T00:00:00.000Z', '1990-03-14'),
      ('1990-03-14T23:00:00Z', '1990-03-14'),
      ('1990-03-14 00:00:00', '1990-03-14'),
      ('--03-14T00:00:00.000Z', '--03-14'),
      // "No year", as Apple's and others' exports say it.
      ('1604-03-14', '--03-14'),
      ('0000-03-14', '--03-14'),
      ('--02-29', '--02-29'),
      ('1990-02-30', null),
      ('14 March', null),
      ('', null),
      (null, null),
    ]) {
      test('$raw', () => expect(contactBirthday(raw)?.encode(), read));
    }
  });

  group('a contact as the plugin and Android hand it over', () {
    device.Contact contact(List<device.Event> events) => device.Contact(
      displayName: 'Mia Sample',
      phones: const [device.Phone(number: '0151 00012345')],
      events: events,
    );
    device.Event event(int? year, device.EventLabel label) =>
        device.Event(year: year, month: 3, day: 14, label: device.Label(label));

    List<String?> birthdays(List<ContactEntry> entries) => [
      for (final entry in entries) entry.birthday,
    ];

    test('has the birthday the plugin read', () {
      final birthday = device.EventLabel.birthday;
      expect(birthdays(contactEntries(contact([event(1990, birthday)]))), [
        '1990-03-14',
      ]);
      expect(birthdays(contactEntries(contact([event(null, birthday)]))), [
        '--03-14',
      ]);
    });

    test('has no birthday from another day', () {
      final other = event(1990, device.EventLabel.anniversary);
      expect(birthdays(contactEntries(contact([other]))), [null]);
    });

    test('has the one the plugin dropped for its time', () {
      expect(
        birthdays(
          contactEntries(
            contact(const []),
            rawBirthdays: ['1990-03-14T00:00:00Z'],
          ),
        ),
        ['1990-03-14'],
      );
    });

    test('has Android’s form of a number, but of none with an extension', () {
      List<String> numbers(String written, String normalized) => contactEntries(
        device.Contact(
          id: '1',
          displayName: 'Mia Sample',
          phones: [device.Phone(number: written, normalizedNumber: normalized)],
        ),
      ).single.numbers;

      const line = '+49301000123';
      for (final written in [
        '030 1000123,45',
        '030 1000123;45',
        '+49 30 1000123,,45#',
        '030 1000123 ext. 45',
        '030 1000123x45',
        '030 1000123 #45',
        '030 1000123 доб. 45',
      ]) {
        expect(numbers(written, line), [written]);
        expect(
          ContactBook.fromEntries([
            ContactEntry(
              id: '1',
              name: 'Mia Sample',
              numbers: numbers(written, line),
              birthday: '1990-03-14',
            ),
          ]).birthdayOf(phones: [line]),
          isNull,
          reason: written,
        );
      }
      for (final written in [
        '030 1000123',
        '+49 (0)30 1000-123',
        'Tel. 030 1000123',
        '030 1000 MIA',
      ]) {
        expect(numbers(written, line), [line, written]);
      }
    });

    test('is asked about when its accounts disagree', () {
      final book = ContactBook.fromEntries(
        contactEntries(
          contact(const []),
          rawBirthdays: ['1990-03-14', '1990-04-14'],
        ),
      );
      final found = book.birthdayOf(phones: [number])!;
      expect(found.certain, isFalse);
      expect(found.options, hasLength(2));
    });
  });

  group('whose birthday it is:', () {
    ContactBirthday? found(
      List<ContactEntry> entries, {
      List<String> phones = const [number],
      List<String> accounts = const [],
      String? name,
      String? country,
    }) => ContactBook.fromEntries(
      entries,
      defaultCountryCode: country,
    ).birthdayOf(phones: phones, accounts: accounts, name: name);

    String? certain(ContactBirthday? found) => found?.date?.encode();

    for (final saved in [
      '0151 00012345',
      '+49 151 00012345',
      '0049 151 00012345',
      '+49 (0)151 000-12345',
    ]) {
      for (final country in [null, '49']) {
        test('saved as $saved, country $country', () {
          final entries = [
            entry('Mia Sample', birthday: '1990-03-14', numbers: [saved]),
          ];
          final asked = found(entries, country: country)!;
          // Without any country it may be a number in the next one.
          final sure = country != null || !saved.startsWith('0151');
          expect(certain(asked), sure ? '1990-03-14' : null);
          expect(asked.options.single.name, 'Mia Sample');
        });
      }
    }

    test('nobody has it without a number or an account', () {
      final entries = [entry('Mia Sample', birthday: '1990-03-14')];
      expect(found(entries, phones: const []), isNull);
      expect(found(entries, phones: const ['+4915199999999']), isNull);
    });

    test('a contact entered twice is one person', () {
      for (final entries in [
        [entry('Mia Sample'), entry('Mia Sample', birthday: '1990-03-14')],
        [entry('Sample, Mia', birthday: '1990-03-14'), entry('Mia Sample')],
        [
          entry('Mia Sample', birthday: '--03-14'),
          entry('Mia Sample', birthday: '1990-03-14'),
        ],
        // One of them without the country, which nobody named.
        [
          entry('Mia Sample'),
          entry(
            'Mia Sample',
            birthday: '1990-03-14',
            numbers: ['0151 00012345'],
          ),
        ],
      ]) {
        expect(certain(found(entries)), '1990-03-14', reason: '$entries');
      }
    });

    test('two contacts that disagree are a choice', () {
      final asked = found([
        entry('Mia Sample', birthday: '1990-03-14'),
        entry('Mia S.', birthday: '1990-03-15'),
      ])!;
      expect(asked.date, isNull);
      expect(
        [for (final option in asked.options) (option.name, option.date)],
        const [
          ('Mia Sample', YearlyDate(3, 14, year: 1990)),
          ('Mia S.', YearlyDate(3, 15, year: 1990)),
        ],
      );
    });

    test('a family’s line and one of the family are a choice', () {
      for (final entries in [
        [entry('Sample', birthday: '1990-03-14'), entry('Mia Sample')],
        [entry('Sample'), entry('Mia Sample', birthday: '1990-03-14')],
        [entry('Sample', birthday: '1990-03-14'), entry('Sample Mia')],
      ]) {
        final asked = found(entries)!;
        expect(asked.certain, isFalse, reason: '$entries');
        expect(asked.options, hasLength(1));
      }
    });

    test('the same digits in another country are not certain', () {
      final entries = [
        entry('Mia Sample', birthday: '1990-03-14', numbers: ['0664 00012345']),
      ];
      for (final phone in ['+4366400012345', '+4966400012345']) {
        expect(found(entries, phones: [phone])!.certain, isFalse);
      }
      expect(
        certain(found(entries, phones: ['+4366400012345'], country: '43')),
        '1990-03-14',
      );
      expect(found(entries, phones: ['+4966400012345'], country: '43'), isNull);
      // The other way around: the contact says its country, the chat not.
      expect(
        found(
          [entry('Mia Sample', birthday: '1990-03-14')],
          phones: ['0151 00012345'],
        )!.certain,
        isFalse,
      );
    });

    test('which contact it is, is known only without a doubt', () {
      Set<String> who(
        List<ContactEntry> entries, {
        List<String> phones = const [number],
        String? name,
        String? birthday,
      }) => ContactBook.fromEntries(entries)
          .whoIs(
            phones: phones,
            name: name,
            birthday: YearlyDate.parse(birthday),
          )
          .contacts;
      ContactEntry card(String id, String name, {String? birthday}) =>
          ContactEntry(
            id: id,
            name: name,
            numbers: const [number],
            birthday: birthday,
          );

      expect(who([card('1', 'Mia Sample')]), hasLength(1));
      expect(
        who([card('1', 'Mia Sample'), card('2', 'Mia Sample')]),
        hasLength(2),
      );
      // Twins on their parents' line.
      expect(
        who([
          card('1', 'Mia Sample', birthday: '1990-03-14'),
          card('2', 'Ben Sample', birthday: '1990-03-14'),
        ]),
        isEmpty,
      );
      // By the name only along with the birthday.
      final mia = [card('1', 'Mia Sample', birthday: '1990-03-14')];
      Set<String> named(String? birthday) =>
          who(mia, phones: const [], name: 'Mia Sample', birthday: birthday);
      expect(named('--03-14'), hasLength(1));
      expect(named('--03-15'), isEmpty);
      expect(named(null), isEmpty);
    });

    test('a number two people share says nothing for certain', () {
      final asked = found([
        entry('Ben Sample'),
        entry('Mia Sample', birthday: '1990-03-14'),
      ])!;
      expect(asked.certain, isFalse);
      expect(asked.options.single.name, 'Mia Sample');
    });

    for (final country in [null, '49']) {
      // The second one's number is written without its country.
      ContactBirthday? both(String name, String? birthday, {String? first}) =>
          found([
            entry('Mia Sample', birthday: first ?? '1990-03-14'),
            entry(name, birthday: birthday, numbers: ['0151 00012345']),
          ], country: country);

      group('a number two contacts may share, country $country:', () {
        test('two birthdays are a choice', () {
          final asked = both('Ben Sample', '1985-06-07')!;
          expect(asked.certain, isFalse);
          expect(
            [for (final option in asked.options) option.name],
            ['Mia Sample', 'Ben Sample'],
          );
        });

        test('one birthday may be the other’s', () {
          final asked = both('Ben Sample', null)!;
          expect(asked.certain, isFalse);
          expect(asked.options.single.name, 'Mia Sample');
        });

        test('the same name twice is one person', () {
          expect(certain(both('Sample, Mia', null)), '1990-03-14');
          expect(certain(both('Mia Sample', '1990-03-14')), '1990-03-14');
        });

        test('the same birthday on both is certain', () {
          expect(certain(both('Ben Sample', '1990-03-14')), '1990-03-14');
          expect(certain(both('Ben Sample', '--03-14')), '1990-03-14');
        });

        test('neither is known to be who it is', () {
          final book = ContactBook.fromEntries([
            entry('Mia Sample'),
            entry('Ben Sample', numbers: ['0151 00012345']),
          ], defaultCountryCode: country);
          expect(book.whoIs(phones: [number]).contacts, isEmpty);
        });
      });
    }

    test('who it only may be is a candidate', () {
      final book = ContactBook.fromEntries(const [
        ContactEntry(id: '1', name: 'Mum', numbers: [number]),
        ContactEntry(
          id: '2',
          name: 'Mum and Dad',
          numbers: ['0151 00012345', '+4915100012346'],
          birthday: '1990-03-14',
        ),
      ]);
      final mum = book.whoIs(phones: [number]);
      expect(mum.contacts, isEmpty);
      expect(mum.candidates, hasLength(2));
      final dad = book.whoIs(phones: ['+4915100012346']);
      expect(mum.candidates, containsAll(dad.candidates));
    });

    test('an umlaut stored in two ways is the same name', () {
      final entries = [
        entry('Jo M\u00fcller'),
        entry('Jo Mu\u0308ller', birthday: '1990-03-14'),
      ];
      expect(certain(found(entries)), '1990-03-14');
      expect(
        ContactBook.nameKey('Jo M\u00fcller'),
        ContactBook.nameKey('Mu\u0308ller, Jo'),
      );
    });

    for (final country in [null, '49']) {
      test('an extension is not the company’s line, country $country', () {
        const line = '+49301000123';
        for (final saved in [
          '+49 30 1000123,45',
          '+49 30 1000123;45',
          '0049 30 1000123,,45#',
          '030 1000123,45',
          '030 1000123;45',
          '030 1000123 ext. 45',
        ]) {
          final entries = [
            entry('Mia Sample', birthday: '1990-03-14', numbers: [saved]),
          ];
          for (final phone in [line, '+4930100012345']) {
            expect(
              found(entries, phones: [phone], country: country),
              isNull,
              reason: '$saved for $phone',
            );
          }
          final book = ContactBook.fromEntries([
            entry(
              'Mia Sample',
              birthday: '1990-03-14',
              numbers: [saved, number],
            ),
          ], defaultCountryCode: country);
          expect(book.lookup(line), isNull, reason: saved);
          expect(book.whoIs(phones: [line]).candidates, isEmpty);
          // Her own number is hers as before.
          expect(certain(book.birthdayOf(phones: [number])), '1990-03-14');
        }
      });
    }

    test('a name alone is only offered', () {
      final entries = [
        entry('Mia Sample', birthday: '1990-03-14', numbers: const []),
      ];
      final asked = found(entries, phones: const [], name: 'mia  sample')!;
      expect(asked.certain, isFalse);
      expect(asked.options.single.date.encode(), '1990-03-14');
      expect(found(entries, phones: const [], name: 'Mia'), isNull);
    });

    test('an account the contact lists is as good as a number', () {
      final entries = [
        entry(
          'Mia Sample',
          birthday: '1990-03-14',
          numbers: const [],
          accounts: [contactAccount('telegram', '71234567890')],
        ),
      ];
      expect(
        certain(
          found(entries, phones: const [], accounts: ['telegram:71234567890']),
        ),
        '1990-03-14',
      );
      expect(
        found(entries, phones: const [], accounts: ['signal:71234567890']),
        isNull,
      );
    });

    test('the cache keeps no birthday', () {
      final cache = ContactBook.fromEntries([
        entry('Mia Sample', birthday: '1990-03-14'),
      ]).toCache();
      expect('$cache', isNot(contains('03-14')));
      final cached = ContactBook.fromCache(cache.names, cache.photos);
      expect(cached.lookup(number)?.name, 'Mia Sample');
      expect(cached.birthdayOf(phones: [number], name: 'Mia Sample'), isNull);
    });
  });

  group('in the chats:', () {
    late BridgedGroup account;
    late MatrixChatRepository repository;
    var open = false;

    setUp(() async {
      account = await BridgedGroup.open();
      open = false;
    });
    tearDown(() async {
      if (open) await repository.dispose();
    });

    Future<void> start(
      List<ContactEntry> contacts, {
      IdentityStore? store,
    }) async {
      repository = await account.repository(store: store);
      open = true;
      repository
        ..setDeviceContacts(ContactBook.fromEntries(contacts))
        ..debugRebuild();
      await BridgedGroup.settle();
    }

    Chat chat(String room) => repository.chatForRoom(room)!;

    /// Until the bridge has answered: a busy machine may need several seconds.
    Future<void> answered() async {
      final asked = Stopwatch()..start();
      do {
        await BridgedGroup.settle();
      } while (repository.numbersAwaited && asked.elapsed.inSeconds < 20);
    }

    /// The answer now, and again once the bridge has been asked.
    Future<String?> birthday(String room) async {
      repository.contactBirthdayFor(chat(room));
      await answered();
      return repository.contactBirthdayFor(chat(room))?.date?.encode();
    }

    final mia = [entry('Mia Sample', birthday: '1990-03-14')];

    /// Numbers that were found are collected before anybody is told.
    Future<void> collected() async {
      await answered();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }

    test('WhatsApp, by the number that is the account', () async {
      account.bridged(
        maraWhatsAppRoom,
        '@whatsapp_4915100012345:example.org',
        'M (WA)',
      );
      await start(mia);
      expect(await birthday(maraWhatsAppRoom), '1990-03-14');
    });

    test('Signal, by the number in the topic', () async {
      final room = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
      account.topic(room, 'Signal private chat with $number');
      await start(mia);
      expect(await birthday(maraSignalRoom), '1990-03-14');
      // The number stays out of the identity graph, where it would merge
      // chats and rename them.
      expect(repository.identityGraph.handleFor(maraSignal)!.phoneE164, isNull);
      expect(chat(maraSignalRoom).title, 'M');
    });

    test('Signal, by the number in the profile', () async {
      account
        ..bridged(maraSignalRoom, maraSignal, 'M (Signal)')
        ..identifiers[maraSignal] = ['tel:$number', 'signal:mia.01'];
      await start(mia);
      var told = 0;
      repository.contactChanges.addListener(() => told++);
      expect(repository.contactBirthdayFor(chat(maraSignalRoom)), isNull);
      expect(await birthday(maraSignalRoom), '1990-03-14');
      await collected();
      expect(told, 1);
    });

    test('Signal, by the profile’s number before the topic’s', () async {
      final room = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
      account
        ..topic(room, 'Signal private chat with $number')
        ..identifiers[maraSignal] = ['tel:+4915100099999'];
      await start([
        ...mia,
        entry('Ben', birthday: '--04-01', numbers: ['+4915100099999']),
      ]);
      // Loaded already, as after the chat was opened.
      expect(signalPhoneOf(room), number);
      expect(await birthday(maraSignalRoom), '--04-01');
    });

    test('many numbers found are told once', () async {
      final people = [
        for (var i = 0; i < 40; i++)
          (
            room: '!many$i:example.org',
            id:
                '@signal_00000000-0000-4000-8000-0000000000${10 + i}'
                ':example.org',
            number: '+49151000200${10 + i}',
          ),
      ];
      for (final person in people) {
        account
          ..bridged(person.room, person.id, 'M (Signal)')
          ..identifiers[person.id] = ['tel:${person.number}'];
      }
      await start([
        for (final person in people)
          entry(
            'Contact ${person.number}',
            birthday: '--03-14',
            numbers: [person.number],
          ),
      ]);
      var told = 0;
      repository.contactChanges.addListener(() => told++);
      String? birthdayIn(String room) =>
          repository.contactBirthdayFor(chat(room))?.date?.encode();
      for (final person in people) {
        birthdayIn(person.room);
      }
      for (var i = 0; i < 200 && told == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect({for (final p in people) birthdayIn(p.room)}, {'--03-14'});
      expect(told, 1);
    });

    test('separate chats with one contact stay apart but are known', () async {
      account
        ..bridged(maraSignalRoom, maraSignal, 'M (Signal)')
        ..bridged(
          maraWhatsAppRoom,
          '@whatsapp_4915100012345:example.org',
          'M (WA)',
        )
        ..identifiers[maraSignal] = ['tel:$number'];
      await start(mia);
      await birthday(maraSignalRoom);
      final signal = chat(maraSignalRoom);
      final whatsApp = chat(maraWhatsAppRoom);
      expect(signal.id, isNot(whatsApp.id));
      expect(repository.numbersAwaited, isFalse);
      final who = repository.whoIs(signal);
      expect(who.contacts, hasLength(1));
      expect(who.contacts, repository.whoIs(whatsApp).contacts);
      expect(who.numbers, {number});
      expect(who.numbers, repository.whoIs(whatsApp).numbers);
    });

    test('says when no number is to come any more, also without any', () async {
      account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
      await start(mia);
      var told = 0;
      repository.contactChanges.addListener(() => told++);
      repository.whoIs(chat(maraSignalRoom));
      expect(repository.numbersAwaited, isTrue);
      await answered();
      expect(repository.numbersAwaited, isFalse);
      expect(repository.whoIs(chat(maraSignalRoom)).numbers, isEmpty);
      await collected();
      expect(told, 1);
    });

    test('Signal without any number has none', () async {
      account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
    });

    test('Signal without a number offers a contact of the same name', () async {
      account.bridged(maraSignalRoom, maraSignal, 'Mia Sample (Signal)');
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
      final offer = repository.contactBirthdayFor(chat(maraSignalRoom))!;
      expect(offer.options.single.name, 'Mia Sample');
    });

    test('a topic the user wrote is no number', () async {
      final room = account.bridged(maraSignalRoom, maraSignal, 'M (Signal)');
      account.topic(room, 'Signal private chat with $number', by: me);
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
    });

    test('Telegram, by the account the contact lists', () async {
      const telegram = '@telegram_71234567890:example.org';
      account.bridged(maraMatrixRoom, telegram, 'M (Telegram)');
      await start([
        entry(
          'Mia Sample',
          birthday: '1990-03-14',
          numbers: const [],
          accounts: [contactAccount('telegram', '71234567890')],
        ),
      ]);
      expect(await birthday(maraMatrixRoom), '1990-03-14');
    });

    group('merged by hand,', () {
      late WeftDatabase db;
      setUp(() => db = WeftDatabase.openAt(':memory:'));
      tearDown(() async {
        if (open) await repository.dispose();
        open = false;
        db.dispose();
      });

      Future<void> merged(List<ContactEntry> contacts) async {
        const whatsApp = '@whatsapp_4915100012345:example.org';
        final store = IdentityStore(db);
        for (final (id, network, room) in const [
          (maraSignal, ChatNetwork.signal, maraSignalRoom),
          (whatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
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
          pair: pairKey(maraSignal, whatsApp),
          verdict: MergeVerdict.merged.name,
          source: MergeDecisionSource.user.name,
          decidedAt: DateTime.utc(2026, 12),
        ));
        account
          ..bridged(maraSignalRoom, maraSignal, 'M (Signal)')
          ..bridged(maraWhatsAppRoom, whatsApp, 'M (WA)');
        await start(contacts, store: store);
        expect(chat(maraSignalRoom).roomIds.toSet(), {
          maraSignalRoom,
          maraWhatsAppRoom,
        });
      }

      test('one network that knows the number is enough', () async {
        await merged(mia);
        expect(await birthday(maraSignalRoom), '1990-03-14');
      });

      test('numbers of two contacts that disagree are a choice', () async {
        account.identifiers[maraSignal] = ['tel:+4915100099999'];
        await merged([
          entry('Mia Sample'),
          entry('Sample Mia', birthday: '--04-01', numbers: ['+4915100099999']),
          entry('Mia Sample', birthday: '1990-03-14', numbers: const []),
        ]);
        // The number without a birthday leaves the one of the other network.
        expect(await birthday(maraSignalRoom), '--04-01');

        repository.setDeviceContacts(
          ContactBook.fromEntries([
            ...mia,
            entry(
              'Sample Mia',
              birthday: '--04-01',
              numbers: ['+4915100099999'],
            ),
          ]),
        );
        // Certain on its own, so nobody was asked for the other number; here
        // it is known already.
        final asked = repository.contactBirthdayFor(chat(maraSignalRoom))!;
        expect(asked.certain, isFalse);
        expect(asked.options, hasLength(2));
      });
    });
  });

  group('reading the address book', () {
    late _Phone phone;
    late WeftStores stores;
    late ProviderContainer container;

    setUp(() async {
      phone = await _Phone.open();
      stores = WeftStores.inMemory();
      container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(phone.repository),
          deviceContactsReaderProvider.overrideWithValue(phone.read),
          deviceContactChangesProvider.overrideWithValue(phone.changes.stream),
        ],
      );
    });
    tearDown(() async {
      await phone.dispose();
      stores.dispose();
    });

    void use({required bool on}) {
      stores.settings.setBool(WeftSettings.useDeviceContactNames, value: on);
      container.read(settingsRevisionProvider.notifier).bump();
      container.read(contactNamesSyncProvider);
    }

    /// Ends with everything the providers still wait for let go.
    void onPhone(String what, Future<void> Function(WidgetTester) body) =>
        testWidgets(what, (tester) async {
          await body(tester);
          container.dispose();
          await tester.pump(const Duration(seconds: 3));
        });

    String? birthday() =>
        container.read(chatBirthdayProvider(phone.anna))?.date.encode();

    onPhone('waits until the user turned it on', (tester) async {
      phone.contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      container.listen(contactNamesSyncProvider, (_, _) {});
      await tester.pump();
      expect(phone.reads, 0);
      expect(birthday(), isNull);
    });

    onPhone('a change arrives without a restart, whatever else changes', (
      tester,
    ) async {
      container
        ..listen(contactNamesSyncProvider, (_, _) {})
        ..listen(chatBirthdayProvider(phone.anna), (_, _) {});
      use(on: true);
      await tester.pump();
      expect(phone.reads, 1);
      expect(birthday(), isNull);

      phone.contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      phone.changes.add(null);
      await tester.pump(const Duration(seconds: 1));
      // A setting changed while the read was waiting used to cancel it.
      container.read(settingsRevisionProvider.notifier).bump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(phone.reads, 2);
      expect(birthday(), '1994-12-21');

      phone.contacts = [entry('Anna Maven', birthday: '1994-12-22')];
      phone.changes.add(null);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(birthday(), '1994-12-22');

      phone.contacts = [entry('Anna Maven')];
      phone.changes.add(null);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(birthday(), isNull);
    });

    onPhone('a permission given later is noticed', (tester) async {
      phone.access = ContactsAccess.denied;
      container
        ..listen(contactNamesSyncProvider, (_, _) {})
        ..listen(chatBirthdayProvider(phone.anna), (_, _) {});
      use(on: true);
      await tester.pump();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        container.read(contactBirthdaysOfferedProvider(phone.anna)),
        isTrue,
      );

      phone
        ..access = ContactsAccess.granted
        ..contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(birthday(), '1994-12-21');
      expect(
        container.read(contactBirthdaysOfferedProvider(phone.anna)),
        isFalse,
      );
      debugDefaultTargetPlatformOverride = null;
    });

    onPhone('a permission taken back ends it, also at the next start', (
      tester,
    ) async {
      stores.settings.setJson(kContactBirthdaysCacheKey, {
        number: '1994-12-21',
      });
      phone.contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      container.listen(contactNamesSyncProvider, (_, _) {});
      use(on: true);
      await tester.pump();
      expect(birthday(), '1994-12-21');
      expect(stores.settings.getJson(kContactBirthdaysCacheKey), isNull);
      expect('${stores.settings.all()}', isNot(contains('12-21')));

      phone.access = ContactsAccess.denied;
      phone.changes.add(null);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(birthday(), isNull);
      // The names stay as they were read.
      expect(stores.settings.getJson(kContactNamesCacheKey), isNotEmpty);
    });

    onPhone('what an older version saved is not used before it is read', (
      tester,
    ) async {
      stores.settings
        ..setJson(kContactNamesCacheKey, {number: 'Anna Maven'})
        ..setJson(kContactBirthdaysCacheKey, {number: '1994-12-21'});
      phone.access = ContactsAccess.denied;
      container.listen(contactNamesSyncProvider, (_, _) {});
      use(on: true);
      expect(birthday(), isNull);
      await tester.pump();
      expect(birthday(), isNull);
    });

    onPhone('turned off while it is read, nothing comes back', (tester) async {
      phone
        ..contacts = [entry('Anna Maven', birthday: '1994-12-21')]
        ..gate = Completer<void>();
      container.listen(contactNamesSyncProvider, (_, _) {});
      use(on: true);
      await tester.pump();
      use(on: false);
      phone.gate!.complete();
      await tester.pump();
      expect(birthday(), isNull);
    });

    onPhone('what was found stays on this device and sends nothing', (
      tester,
    ) async {
      phone.contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      container.listen(contactNamesSyncProvider, (_, _) {});
      use(on: true);
      await tester.pump();
      await tester.pump();
      expect(birthday(), '1994-12-21');
      for (final MapEntry(:key, :value) in stores.settings.all().entries) {
        if (value.contains('12-21') || value.contains('Anna')) {
          expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
        }
      }
      final settings = container.read(occasionSettingsProvider);
      expect(settings.sendsAutomatically(phone.anna.id), isFalse);
      expect(stores.settings.getJson(kOccasionSettingsKey), isNull);
    });

    onPhone('an AI is not told about it', (tester) async {
      phone.contacts = [entry('Anna Maven', birthday: '1994-12-21')];
      container.listen(contactNamesSyncProvider, (_, _) {});
      use(on: true);
      await tester.pump();
      stores.settings
        ..setString(WeftSettings.aiSource, 'server')
        ..setString(WeftSettings.llmBaseUrl, 'http://llm.invalid/v1')
        ..setString(WeftSettings.llmModel, 'any');
      container.read(settingsRevisionProvider.notifier).bump();
      final due = DueOccasion(
        chatId: phone.anna.id,
        kind: OccasionKind.birthday,
        day: const CalendarDay(2026, 12, 21),
        send: false,
        age: 32,
      );
      final written = container.read(
        Provider((ref) => writeGreeting(ref, due, phone.anna)),
      );
      expect(await written, isNull);
      expect(phone.repository.timelinesRead, 0);
    });
  });

  group('the birthday row', () {
    late _Phone phone;
    late WeftStores stores;

    setUp(() async {
      phone = await _Phone.open();
      stores = WeftStores.inMemory();
    });
    tearDown(() async {
      await phone.dispose();
      stores.dispose();
    });

    Future<void> pump(WidgetTester tester, List<ContactEntry> contacts) {
      phone.repository.setDeviceContacts(ContactBook.fromEntries(contacts));
      return pumpWeft(
        tester,
        Material(child: BirthdayTile(chat: phone.anna)),
        size: const Size(412, 800),
        repository: phone.repository,
        stores: stores,
      );
    }

    final row = find.byKey(const ValueKey('contact-birthday'));
    Set<String> stored() => {
      for (final MapEntry(:key, :value) in stores.settings.all().entries)
        if (key.startsWith(ChatBirthdays.prefix)) value,
    };

    testWidgets('shows the contact’s, and says where it is from', (
      tester,
    ) async {
      await pump(tester, [entry('Anna Maven', birthday: '1994-12-21')]);
      expect(
        find.text('December 21, 1994 · from your contacts'),
        findsOneWidget,
      );
      expect(stored(), isEmpty);
    });

    testWidgets('a typed one wins, also when the contact changes', (
      tester,
    ) async {
      for (final room in {phone.anna.id, ...phone.anna.roomIds}) {
        stores.settings.setString('${ChatBirthdays.prefix}$room', '--05-01');
      }
      await pump(tester, [entry('Anna Maven', birthday: '1994-12-21')]);
      expect(find.text('May 1'), findsOneWidget);
      phone.repository.setDeviceContacts(
        ContactBook.fromEntries([entry('Anna Maven', birthday: '1994-12-22')]),
      );
      await tester.pumpAndSettle();
      expect(find.text('May 1'), findsOneWidget);
      expect(stored(), {'--05-01'});
    });

    testWidgets('saved without a change it stays the contact’s', (
      tester,
    ) async {
      await pump(tester, [entry('Anna Maven', birthday: '1994-12-21')]);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('birthday-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('December 21, 1994 · from your contacts'),
        findsOneWidget,
      );
      expect(stored(), isEmpty);

      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('birthday-year')),
        '1995',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('birthday-save')));
      await tester.pumpAndSettle();
      expect(stored(), {'1995-12-21'});
    });

    testWidgets('a removed one does not come back', (tester) async {
      await pump(tester, [entry('Anna Maven', birthday: '1994-12-21')]);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Add a birthday'), findsOneWidget);
      expect(stored(), {ChatBirthdays.removed});

      phone.repository.setDeviceContacts(
        ContactBook.fromEntries([entry('Anna Maven', birthday: '1994-12-22')]),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add a birthday'), findsOneWidget);
    });

    testWidgets('contacts that disagree are chosen from', (tester) async {
      await pump(tester, [
        entry('Anna Maven', birthday: '1994-12-21'),
        entry('Anna M.', birthday: '1994-12-20'),
      ]);
      expect(
        find.text('Your contacts give different birthdays. Tap to choose.'),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text('Another date'), findsOneWidget);
      await tester.tap(find.text('December 20, 1994'));
      await tester.pumpAndSettle();
      expect(
        find.text('December 20, 1994 · from your contacts'),
        findsOneWidget,
      );
      expect(stored(), {'1994-12-20 contacts'});
    });

    testWidgets('a name alone is taken over with one tap', (tester) async {
      await pump(tester, [
        entry('Anna Maven', birthday: '1994-12-21', numbers: const []),
      ]);
      expect(
        find.text('Anna Maven in your contacts: December 21, 1994'),
        findsOneWidget,
      );
      expect(stored(), isEmpty);
      await tester.tap(find.text('Use'));
      await tester.pumpAndSettle();
      expect(
        find.text('December 21, 1994 · from your contacts'),
        findsOneWidget,
      );
      expect(stored(), {'1994-12-21 contacts'});
    });

    testWidgets('offers the contacts on a phone only, and not twice', (
      tester,
    ) async {
      final offer = find.text('Show names and birthdays from your contacts?');
      for (final (platform, offered) in [
        (TargetPlatform.android, findsOneWidget),
        (TargetPlatform.iOS, findsOneWidget),
        (TargetPlatform.macOS, findsNothing),
        (TargetPlatform.linux, findsNothing),
        (TargetPlatform.windows, findsNothing),
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        await tester.pumpWidget(const SizedBox());
        await pump(tester, const []);
        expect(find.text('Add a birthday'), findsOneWidget);
        expect(offer, offered, reason: '$platform');
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      stores.settings.setBool(WeftSettings.useDeviceContactNames, value: true);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, const []);
      expect(offer, findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}

/// A phone with an address book, and the demo's chat with Anna found in it by
/// [number].
class _Phone {
  final AddressBookRepository repository = AddressBookRepository();
  final StreamController<void> changes = StreamController.broadcast();
  List<ContactEntry> contacts = [];
  ContactsAccess access = ContactsAccess.granted;
  Completer<void>? gate;
  int reads = 0;

  late final Chat anna;

  static Future<_Phone> open() async {
    final phone = _Phone();
    final chats = await phone.repository.watchChats().first;
    phone.anna = chats.firstWhere(
      (chat) => chat.id == AddressBookRepository.anna,
    );
    return phone;
  }

  Future<(ContactBook?, ContactsAccess)> read(String? country) async {
    reads++;
    await gate?.future;
    return access == ContactsAccess.granted
        ? (ContactBook.fromEntries(contacts), access)
        : (null, access);
  }

  Future<void> dispose() async {
    await changes.close();
    await repository.dispose();
  }
}
