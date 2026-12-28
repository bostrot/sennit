import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as device;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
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
          expect(certain(found(entries, country: country)), '1990-03-14');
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
        [entry('Mia', birthday: '1990-03-14'), entry('Mia Sample')],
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
      expect(asked.options, const [
        (name: 'Mia Sample', date: YearlyDate(3, 14, year: 1990)),
        (name: 'Mia S.', date: YearlyDate(3, 15, year: 1990)),
      ]);
    });

    test('a number two people share says nothing for certain', () {
      final asked = found([
        entry('Ben Sample'),
        entry('Mia Sample', birthday: '1990-03-14'),
      ])!;
      expect(asked.certain, isFalse);
      expect(asked.options.single.name, 'Mia Sample');
    });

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

    test('the cache keeps only what is certain', () {
      ContactBook cached(List<ContactEntry> entries) {
        final cache = ContactBook.fromEntries(entries).toCache();
        return ContactBook.fromCache(
          cache.names,
          cache.photos,
          birthdays: cache.birthdays,
        );
      }

      expect(
        cached([
          entry('Mia Sample', birthday: '1990-03-14'),
          entry('Mia S.', birthday: '1990-03-15'),
        ]).birthdayOf(phones: [number]),
        isNull,
      );
      expect(
        cached([
          entry('Mia Sample'),
          entry('Mia Sample', birthday: '1990-03-14'),
        ]).birthdayOf(phones: [number])?.date?.encode(),
        '1990-03-14',
      );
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

    /// The answer now, and again once the bridge has been asked.
    Future<String?> birthday(String room) async {
      repository.contactBirthdayFor(chat(room));
      await BridgedGroup.settle();
      return repository.contactBirthdayFor(chat(room))?.date?.encode();
    }

    final mia = [entry('Mia Sample', birthday: '1990-03-14')];

    test('WhatsApp, by the number that is the account', () async {
      account.direct(
        maraWhatsAppRoom,
        '@whatsapp_4915100012345:example.org',
        'M (WA)',
      );
      await start(mia);
      expect(await birthday(maraWhatsAppRoom), '1990-03-14');
    });

    test('Signal, by the number in the topic', () async {
      final room = account.direct(maraSignalRoom, maraSignal, 'M (Signal)');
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
        ..direct(maraSignalRoom, maraSignal, 'M (Signal)')
        ..identifiers[maraSignal] = ['tel:$number', 'signal:mia.01'];
      await start(mia);
      var told = 0;
      repository.contactChanges.addListener(() => told++);
      expect(repository.contactBirthdayFor(chat(maraSignalRoom)), isNull);
      expect(await birthday(maraSignalRoom), '1990-03-14');
      expect(told, 1);
    });

    test('Signal without any number has none', () async {
      account.direct(maraSignalRoom, maraSignal, 'M (Signal)');
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
    });

    test('Signal without a number offers a contact of the same name', () async {
      account.direct(maraSignalRoom, maraSignal, 'Mia Sample (Signal)');
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
      final offer = repository.contactBirthdayFor(chat(maraSignalRoom))!;
      expect(offer.options.single.name, 'Mia Sample');
    });

    test('a topic the user wrote is no number', () async {
      final room = account.direct(maraSignalRoom, maraSignal, 'M (Signal)');
      account.topic(room, 'Signal private chat with $number', by: me);
      await start(mia);
      expect(await birthday(maraSignalRoom), isNull);
    });

    test('Telegram, by the account the contact lists', () async {
      const telegram = '@telegram_71234567890:example.org';
      account.direct(maraMatrixRoom, telegram, 'M (Telegram)');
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
          ..direct(maraSignalRoom, maraSignal, 'M (Signal)')
          ..direct(maraWhatsAppRoom, whatsApp, 'M (WA)');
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
          entry('Mia', birthday: '--04-01', numbers: ['+4915100099999']),
          entry('Mia Sample', birthday: '1990-03-14', numbers: const []),
        ]);
        // The number without a birthday leaves the one of the other network.
        expect(await birthday(maraSignalRoom), '--04-01');

        repository.setDeviceContacts(
          ContactBook.fromEntries([
            ...mia,
            entry('Mia', birthday: '--04-01', numbers: ['+4915100099999']),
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
