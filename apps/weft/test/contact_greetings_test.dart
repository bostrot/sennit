import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/birthday_tiles.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft/services/occasions/occasion_notices.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/address_book_repository.dart';
import 'support/golden_harness.dart';

/// Nobody whose birthday is out of the address book is greeted automatically
/// before the user said yes to it. Every name and number here is invented.
void main() {
  const anna = AddressBookRepository.anna;
  const michael = 'merged:michael';
  const konrad = '!konrad_wa_room:example.org';
  const everyone = {anna, michael, konrad};

  /// Five past nine on the day all of them have their birthday.
  final morning = DateTime(2026, 12, 21, 9, 5);

  late AddressBookRepository repository;
  late WeftStores stores;
  late _Notices notices;

  /// What reading the address book says, once the user turned it on.
  late (ContactBook?, ContactsAccess) Function() read;

  ContactEntry entry(
    String chat, {
    String birthday = '1994-12-21',
    String? name,
    String? id,
    List<String> also = const [],
  }) => ContactEntry(
    id: id ?? 'id $chat',
    name: name ?? 'Contact of $chat',
    numbers: [
      for (final chat in [chat, ...also]) repository.numbers[chat]!,
    ],
    birthday: birthday,
  );

  void contacts(Iterable<String> chats) => repository.setDeviceContacts(
    ContactBook.fromEntries([for (final chat in chats) entry(chat)]),
  );

  setUp(() {
    repository = AddressBookRepository();
    repository.numbers.addAll({
      michael: '+4915100012346',
      konrad: '+4915100012347',
    });
    stores = WeftStores.inMemory();
    notices = _Notices();
    read = () => (null, ContactsAccess.denied);
  });
  tearDown(() async {
    await repository.dispose();
    stores.dispose();
  });

  /// As a version before the question left it.
  void saved(OccasionSettings settings) =>
      stores.settings.setJson(kOccasionSettingsKey, settings.toJson());

  Future<List<Chat>> chatsNow() => repository.watchChats().first;
  Future<Chat> chat(String id) async =>
      (await chatsNow()).firstWhere((chat) => chat.id == id);

  group('on the day', () {
    late ProviderContainer container;

    ProviderContainer launch() {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(repository),
          sennitEditionProvider.overrideWithValue(SennitEdition.community),
          occasionNoticesProvider.overrideWithValue(notices),
          deviceContactsReaderProvider.overrideWithValue((_) async => read()),
          deviceContactChangesProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    setUp(() => container = launch());

    /// The chat list comes in at [at], and what is due gets done.
    Future<void> run([DateTime? at]) =>
        withClock(Clock.fixed(at ?? morning), () async {
          final service = container.read(occasionServiceProvider);
          final chats = await chatsNow();
          container.listen(chatsProvider, (_, _) {});
          await container.read(chatsProvider.future);
          await service.onChats(chats);
          await service.replan();
          await service.settle();
        });

    Set<String> sentTo() => {for (final (chat, _) in repository.sent) chat};
    Set<String> drafted() => {
      for (final notice in notices.shown)
        if (notice.body == weftPlatformL10n().occasionNoticeReady)
          notice.chatId,
    };
    Set<String> asked() => {
      for (final person in container.read(contactGreetingsToAskProvider))
        person.chat.id,
    };

    /// Who the chat [id] is with.
    Future<BirthdayPerson> person(String id) async {
      final chats = await chatsNow();
      return container
          .read(Provider((ref) => birthdayPeople(ref, chats).people))
          .firstWhere((p) => p.chats.any((chat) => chat.id == id));
    }

    Future<List<BirthdayPerson>> people() async => [
      for (final id in everyone) await person(id),
    ];
    ContactGreetingsNotifier answers() =>
        container.read(contactGreetingsProvider.notifier);

    for (final (what, settings) in [
      ('for everyone', const OccasionSettings(autoSend: true)),
      ('for one person', const OccasionSettings(autoSendChats: everyone)),
    ]) {
      test('after an update nothing is sent unasked, on $what', () async {
        saved(settings);
        contacts(everyone);
        await run();
        expect(repository.sent, isEmpty);
        expect(drafted(), everyone);
        expect(asked(), everyone);
        expect(stores.settings.getJson(WeftSettings.contactGreetings), isNull);
      });
    }

    test('nor after a restart, nor when the contacts come later', () async {
      saved(const OccasionSettings(autoSend: true));
      await run(DateTime(2026, 12, 21, 8));
      contacts(everyone);
      await run();
      container = launch();
      await run(DateTime(2026, 12, 21, 9, 30));
      expect(repository.sent, isEmpty);
      expect(asked(), everyone);
    });

    test('a yes sends, a no never does and is not asked again', () async {
      saved(const OccasionSettings(autoSend: true));
      contacts(everyone);
      answers().answer(
        yes: [await person(anna), await person(konrad)],
        no: [await person(michael)],
      );
      expect(asked(), isEmpty);
      container = launch();
      await run();
      expect(sentTo(), {anna, konrad});
      expect(drafted(), {michael});
      expect(asked(), isEmpty);
    });

    test('somebody found later is asked about again', () async {
      saved(const OccasionSettings(autoSend: true));
      contacts({anna});
      await run(DateTime(2026, 12, 20, 9, 5));
      answers().answer(yes: [await person(anna)]);
      contacts({anna, konrad});
      await run();
      expect(sentTo(), {anna});
      expect(asked(), {konrad});
    });

    test('a typed birthday is sent without a question', () async {
      saved(const OccasionSettings(autoSend: true));
      stores.settings.setString('${ChatBirthdays.prefix}$anna', '1994-12-21');
      contacts({anna});
      await run();
      expect(sentTo(), {anna});
      expect(asked(), isEmpty);
    });

    test('one taken over on the phone is a draft on a computer', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      saved(const OccasionSettings(autoSend: true));
      stores.settings.setString(
        '${ChatBirthdays.prefix}$anna',
        ChatBirthdays.encode(
          const YearlyDate(12, 21, year: 1994),
          fromContacts: true,
        ),
      );
      await run();
      expect(repository.sent, isEmpty);
      expect(drafted(), {anna});
      expect(asked(), isEmpty);
    });

    test('a yes switches nothing on, and off asks nobody', () async {
      contacts(everyone);
      answers().answer(yes: await people());
      await run();
      expect(repository.sent, isEmpty);
      answers().answer(forget: await people());
      expect(asked(), isEmpty);
      saved(const OccasionSettings(enabled: false, autoSend: true));
      container.read(settingsRevisionProvider.notifier).bump();
      expect(asked(), isEmpty);
      saved(OccasionSettings(autoSend: true, manualOnlyChats: {...everyone}));
      container.read(settingsRevisionProvider.notifier).bump();
      expect(asked(), isEmpty);
    });

    group('the rule:', () {
      // Anna's chat is `a`, Konrad's `b`, Michael's `c`. `b` was used last,
      // `c` first. Today is the contacts' day. What is typed in the chats: `d`
      // this day, `o` the day before, `-` nothing. A chat without a number is
      // found by its account, if a card has it.
      const a = anna;
      const b = konrad;
      const c = michael;
      const none = <String>{};

      const account = 'telegram:55501';

      ContactEntry card(
        String id,
        String name,
        List<String> numbers, {
        String? birthday = '1994-12-21',
        String? account,
      }) => ContactEntry(
        id: id,
        name: name,
        numbers: numbers,
        accounts: [?account],
        birthday: birthday,
      );
      const one = '+4915100055501';
      const two = '+4915100055502';

      // Per kind of contact: the number of `b` (that of `a` is `one`, `c` has
      // none and is there only where something is said of it), the cards, and for what
      // is typed where a greeting goes by itself (`typed`), where it goes
      // after a yes and is a draft before (`contact`), where it is always a
      // draft, and where the contact's birthday is only offered.
      final table =
          <
            String,
            ({
              String? numberB,
              List<ContactEntry> cards,
              Map<
                String,
                ({
                  Set<String> typed,
                  Set<String> contact,
                  Set<String> draft,
                  Set<String> offered,
                })
              >
              cases,
            })
          >{
            'one contact, one number': (
              numberB: one,
              cards: [
                card('1', 'Mia', [one]),
              ],
              cases: const {
                '--': (typed: none, contact: {b}, draft: none, offered: none),
                'd-': (typed: {a}, contact: none, draft: none, offered: none),
                '-d': (typed: {b}, contact: none, draft: none, offered: none),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: none),
                '-o': (typed: none, contact: none, draft: none, offered: none),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'one contact, two numbers': (
              numberB: two,
              cards: [
                card('1', 'Mum and Dad', [one, two]),
              ],
              cases: const {
                '--': (
                  typed: none,
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'one person entered twice': (
              numberB: two,
              cards: [
                card('1', 'Mia Sample', [one]),
                card('2', 'Sample, Mia', [two]),
              ],
              cases: const {
                '--': (typed: none, contact: {b}, draft: none, offered: none),
                'd-': (typed: {a}, contact: none, draft: none, offered: none),
                '-d': (typed: {b}, contact: none, draft: none, offered: none),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: {b}, offered: none),
                '-o': (typed: none, contact: none, draft: {a}, offered: none),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'two people with one birthday': (
              numberB: two,
              cards: [
                card('1', 'Mia', [one]),
                card('2', 'Ben', [two]),
              ],
              cases: const {
                '--': (
                  typed: none,
                  contact: {a, b},
                  draft: none,
                  offered: none,
                ),
                'd-': (typed: {a}, contact: {b}, draft: none, offered: none),
                '-d': (typed: {b}, contact: {a}, draft: none, offered: none),
                'dd': (
                  typed: {a, b},
                  contact: none,
                  draft: none,
                  offered: none,
                ),
                'o-': (typed: none, contact: {b}, draft: none, offered: none),
                '-o': (typed: none, contact: {a}, draft: none, offered: none),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'a contact, and a number nobody knows': (
              numberB: null,
              cards: [
                card('1', 'Mia', [one, two]),
              ],
              cases: const {
                '--': (typed: none, contact: {a}, draft: none, offered: none),
                'd-': (typed: {a}, contact: none, draft: none, offered: none),
                '-d': (typed: {b}, contact: none, draft: {a}, offered: none),
                'dd': (
                  typed: {a, b},
                  contact: none,
                  draft: none,
                  offered: none,
                ),
                'o-': (typed: none, contact: none, draft: none, offered: none),
                '-o': (typed: none, contact: {a}, draft: none, offered: none),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'a contact with two numbers, one chat found by its account': (
              numberB: null,
              cards: [
                card('1', 'Mia', [one, two], account: account),
              ],
              cases: const {
                '--': (typed: none, contact: {a}, draft: none, offered: {b}),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'the same with two chats on one number': (
              numberB: one,
              cards: [
                card('1', 'Mia', [one, two], account: account),
              ],
              cases: const {
                '---': (typed: none, contact: {b}, draft: none, offered: {c}),
                '--d': (
                  typed: {c},
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                '--o': (
                  typed: none,
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                '-d-': (typed: {b}, contact: none, draft: none, offered: {c}),
                '-dd': (typed: {b}, contact: none, draft: none, offered: none),
                '-do': (typed: {b}, contact: none, draft: none, offered: none),
                '-o-': (typed: none, contact: none, draft: none, offered: {c}),
                '-od': (typed: {c}, contact: none, draft: none, offered: none),
                '-oo': (typed: none, contact: none, draft: none, offered: none),
                'd--': (typed: {a}, contact: none, draft: none, offered: {c}),
                'd-d': (typed: {a}, contact: none, draft: none, offered: none),
                'd-o': (typed: {a}, contact: none, draft: none, offered: none),
                'dd-': (typed: {b}, contact: none, draft: none, offered: {c}),
                'ddd': (typed: {b}, contact: none, draft: none, offered: none),
                'ddo': (typed: {b}, contact: none, draft: none, offered: none),
                'do-': (typed: {a}, contact: none, draft: none, offered: {c}),
                'dod': (typed: {a}, contact: none, draft: none, offered: none),
                'doo': (typed: {a}, contact: none, draft: none, offered: none),
                'o--': (typed: none, contact: none, draft: none, offered: {c}),
                'o-d': (typed: {c}, contact: none, draft: none, offered: none),
                'o-o': (typed: none, contact: none, draft: none, offered: none),
                'od-': (typed: {b}, contact: none, draft: none, offered: {c}),
                'odd': (typed: {b}, contact: none, draft: none, offered: none),
                'odo': (typed: {b}, contact: none, draft: none, offered: none),
                'oo-': (typed: none, contact: none, draft: none, offered: {c}),
                'ood': (typed: {c}, contact: none, draft: none, offered: none),
                'ooo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            'a contact with two numbers, one chat with an account two have': (
              numberB: null,
              cards: [
                card('1', 'Mum', [two], birthday: null, account: account),
                card('2', 'Mum and Dad', [one, two], account: account),
              ],
              cases: const {
                '--': (typed: none, contact: {a}, draft: none, offered: {b}),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            "one of two people, whose number is another contact's too": (
              numberB: two,
              cards: [
                card('1', 'Mum', [one], birthday: null),
                card('2', 'Mum and Dad', [one, two]),
              ],
              cases: const {
                '--': (
                  typed: none,
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            "one of two people, whose number may be another contact's too": (
              numberB: two,
              cards: [
                card('1', 'Mum', [one], birthday: null),
                card('2', 'Mum and Dad', ['0151 00055501', two]),
              ],
              cases: const {
                '--': (
                  typed: none,
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
            "one of two people, whose number may only be theirs": (
              numberB: two,
              cards: [
                card('2', 'Mum and Dad', ['0151 00055501', two]),
              ],
              cases: const {
                '--': (
                  typed: none,
                  contact: none,
                  draft: none,
                  offered: {a, b},
                ),
                'd-': (typed: {a}, contact: none, draft: none, offered: {b}),
                '-d': (typed: {b}, contact: none, draft: none, offered: {a}),
                'dd': (typed: {b}, contact: none, draft: none, offered: none),
                'o-': (typed: none, contact: none, draft: none, offered: {b}),
                '-o': (typed: none, contact: none, draft: none, offered: {a}),
                'do': (typed: {a}, contact: none, draft: none, offered: none),
                'od': (typed: {b}, contact: none, draft: none, offered: none),
                'oo': (typed: none, contact: none, draft: none, offered: none),
              },
            ),
          };

      void set(String typed, String? numberB, List<ContactEntry> cards) {
        saved(const OccasionSettings(autoSend: true));
        repository.numbers
          ..clear()
          ..[a] = one;
        repository.accounts.clear();
        if (numberB != null) {
          repository.numbers[b] = numberB;
        } else {
          repository.accounts[b] = account;
        }
        if (typed.length > 2) repository.accounts[c] = account;
        repository.used
          ..[a] = DateTime(2026, 12, 18)
          ..[b] = DateTime(2026, 12, 19)
          ..[c] = DateTime(2026, 12, 17);
        for (final (index, chat) in [a, b, c].take(typed.length).indexed) {
          final date = switch (typed[index]) {
            'd' => '--12-21',
            'o' => '--12-20',
            _ => null,
          };
          if (date == null) continue;
          stores.settings.setString('${ChatBirthdays.prefix}$chat', date);
        }
        repository.setDeviceContacts(ContactBook.fromEntries(cards));
      }

      for (final MapEntry(key: who, value: kind) in table.entries) {
        for (final MapEntry(key: typed, value: expected)
            in kind.cases.entries) {
          for (final answer in [null, true, false]) {
            test('$who, typed $typed, answered $answer', () async {
              set(typed, kind.numberB, kind.cards);
              // Before the day, so that the answer is there in time.
              await run(DateTime(2026, 12, 19, 9, 5));
              expect(asked(), expected.contact);
              if (answer != null) {
                final people = container.read(contactGreetingsToAskProvider);
                answers().answer(
                  yes: [if (answer) ...people],
                  no: [if (!answer) ...people],
                );
                expect(asked(), isEmpty);
              }
              await run();
              final yes = answer ?? false;
              final sends = {...expected.typed, if (yes) ...expected.contact};
              expect(sentTo(), sends);
              expect(repository.sent, hasLength(sends.length));
              expect(drafted(), {
                ...expected.draft,
                if (!yes) ...expected.contact,
              });
              for (final chat in await chatsNow()) {
                final offer = container.read(chatBirthdayOfferProvider(chat));
                if (!expected.offered.contains(chat.id)) {
                  expect(offer, isNull);
                  continue;
                }
                expect(offer, hasLength(1));
                expect(container.read(chatBirthdayProvider(chat)), isNull);
              }
            });
          }
        }
      }

      // `b` has the card's other number, but is out of it for a reason of its
      // own. Then `a` still may be with either of the two.
      for (final (why, leave) in [
        (
          'typed in a further chat with them',
          (Chat other) {
            repository.numbers[c] = '+4915100055503';
            stores.settings.setString('${ChatBirthdays.prefix}$c', '--12-21');
            return card('9', other.title, ['+4915100055503'], birthday: null);
          },
        ),
        (
          'removed there',
          (Chat other) {
            stores.settings.setString(
              '${ChatBirthdays.prefix}$b',
              ChatBirthdays.encode(null),
            );
            return null;
          },
        ),
        (
          'a message request',
          (Chat other) {
            repository.requests.add(b);
            return null;
          },
        ),
      ]) {
        test('several people on a card, one $why', () async {
          final kind = table['one contact, two numbers']!;
          set('--', kind.numberB, kind.cards);
          final more = leave(await chat(b));
          repository.setDeviceContacts(
            ContactBook.fromEntries([...kind.cards, ?more]),
          );
          await run();
          expect(asked(), isEmpty);
          expect(sentTo(), more == null ? isEmpty : {c});
          expect(drafted(), isEmpty);
          expect(
            container.read(chatBirthdayOfferProvider(await chat(a))),
            hasLength(1),
          );
        });
      }

      test('a yes is not one for the chat with the other number', () async {
        final cards = table['one contact, two numbers']!.cards;
        set('--', null, cards);
        await run(DateTime(2026, 12, 19, 9, 5));
        expect(asked(), {a});
        answers().answer(yes: [await person(a)]);
        expect(asked(), isEmpty);
        // The chat goes away, and there is one with the other number.
        repository.numbers.remove(a);
        repository.numberAnswered(b, two);
        await run();
        expect(repository.sent, isEmpty);
        expect(drafted(), {b});
        expect(asked(), {b});
      });

      test('what was offered and taken over is prepared, never sent', () async {
        final kind = table['one contact, two numbers']!;
        set('--', kind.numberB, kind.cards);
        stores.settings.setString(
          '${ChatBirthdays.prefix}$a',
          ChatBirthdays.encode(
            const YearlyDate(12, 21, year: 1994),
            fromContacts: true,
          ),
        );
        await run();
        expect(repository.sent, isEmpty);
        expect(drafted(), {a});
        expect(asked(), isEmpty);
      });

      test('taken over where it was found by its account', () async {
        set('---', one, [
          card('1', 'Mia', [one, two], account: account),
        ]);
        stores.settings.setString(
          '${ChatBirthdays.prefix}$c',
          ChatBirthdays.encode(
            const YearlyDate(12, 21, year: 1994),
            fromContacts: true,
          ),
        );
        await run();
        expect(repository.sent, isEmpty);
        expect(drafted(), {b, c});
        expect(asked(), {b});
      });

      for (final (archived, sent, draft) in [
        ({b}, {a}, none),
        ({a, b}, none, {a, b}),
      ]) {
        for (final typed in ['dd', '--']) {
          test('typed $typed, archived ${archived.length}', () async {
            final kind = table['one contact, one number']!;
            set(typed, kind.numberB, kind.cards);
            await run(DateTime(2026, 12, 19, 9, 5));
            answers().answer(
              yes: container.read(contactGreetingsToAskProvider),
            );
            repository.archived.addAll(archived);
            container = launch();
            await run();
            expect(sentTo(), sent);
            expect(drafted(), draft.isEmpty ? isEmpty : hasLength(1));
          });
        }
      }

      /// In the test's own time; [body] gets what lets some of it pass.
      void timed(
        String what,
        Future<void> Function(Future<void> Function(Duration) pass) body,
      ) => testWidgets(what, (tester) async {
        await withClock(
          Clock.fixed(morning),
          () => body((time) async {
            await tester.pump(time);
            await tester.pump();
            await tester.pump();
          }),
        );
        container.dispose();
        await tester.pump(const Duration(minutes: 5));
      });

      // One contact in both, a yes for them, and the number of `b` still being
      // looked up when the day's time comes: then it turns out to be the same
      // one, to be none, or nobody ever says.
      for (final (typed, number, now, later) in [
        ('--', one, none, {b}),
        ('--', null, none, {a}),
        ('-d', one, none, {b}),
        ('-d', null, none, {b}),
        ('-o', one, none, none),
        ('d-', one, {a}, {a}),
        ('dd', one, none, {b}),
      ]) {
        timed('typed $typed, the number comes later: $number', (pass) async {
          set('--', one, [
            card('1', 'Mia', [one]),
          ]);
          answers().answer(yes: [await person(a)]);
          set(typed, null, [
            card('1', 'Mia', [one]),
          ]);
          repository.numbersAwaited = true;
          container.dispose();
          container = launch();
          await run();
          expect(sentTo(), now);
          expect(notices.shown, hasLength(now.length));
          repository.numberAnswered(b, number);
          await pass(const Duration(seconds: 1));
          expect(sentTo(), later);
          expect(repository.sent, hasLength(later.length));
        });
      }

      for (final (typed, sent, draft) in [
        ('--', none, {a}),
        ('-d', {b}, {a}),
        ('dd', {a, b}, none),
      ]) {
        timed('typed $typed, the number never comes', (pass) async {
          set('--', one, [
            card('1', 'Mia', [one]),
          ]);
          answers().answer(yes: [await person(a)]);
          set(typed, null, [
            card('1', 'Mia', [one]),
          ]);
          repository.numbersAwaited = true;
          container.dispose();
          container = launch();
          await run();
          await pass(kNumbersPatience - const Duration(seconds: 1));
          expect(notices.shown, isEmpty);
          await pass(const Duration(seconds: 2));
          expect(sentTo(), sent);
          expect(drafted(), draft);
        });
      }

      timed('a reading that hangs holds typed ones up for a minute', (
        pass,
      ) async {
        set('dd', two, const []);
        stores.settings.setBool(
          WeftSettings.useDeviceContactNames,
          value: true,
        );
        await run();
        await pass(kContactsPatience - const Duration(seconds: 1));
        expect(repository.sent, isEmpty);
        await pass(const Duration(seconds: 2));
        expect(sentTo(), {a, b});
      });
    });

    group('one contact in two chats', () {
      /// Both the same person's, one used more recently than the other.
      void one({required String last}) {
        repository.numbers[konrad] = repository.numbers[anna]!;
        repository.used
          ..[anna] = DateTime(2026, 12, 19)
          ..[konrad] = DateTime(2026, 12, 19)
          ..[last] = DateTime(2026, 12, 20);
        repository.setDeviceContacts(ContactBook.fromEntries([entry(anna)]));
      }

      for (final last in [anna, konrad]) {
        test('is asked about once and greeted once, in $last', () async {
          saved(const OccasionSettings(autoSend: true));
          one(last: last);
          await run(DateTime(2026, 12, 20, 9, 5));
          expect(asked(), {last});
          answers().answer(yes: [await person(anna)]);
          expect(asked(), isEmpty);
          await run();
          expect(repository.sent, hasLength(1));
          expect(sentTo(), {last});
        });
      }

      test('nor again when the other chat is used after that', () async {
        saved(const OccasionSettings(autoSend: true));
        one(last: anna);
        answers().answer(yes: [await person(anna)]);
        await run();
        one(last: konrad);
        repository.used[konrad] = DateTime(2026, 12, 21, 9, 10);
        container = launch();
        await run(DateTime(2026, 12, 21, 9, 20));
        expect(repository.sent, hasLength(1));
        expect(notices.shown, hasLength(1));
      });

      test('one birthday typed, the other the contact’s', () async {
        saved(const OccasionSettings(autoSend: true));
        // A day off from what the contact says: what was typed goes, there.
        stores.settings.setString('${ChatBirthdays.prefix}$anna', '--12-20');
        one(last: konrad);
        await run(DateTime(2026, 12, 20, 9, 5));
        expect(asked(), isEmpty);
        expect(sentTo(), {anna});
        container = launch();
        await run();
        expect(repository.sent, hasLength(1));
        expect(notices.shown, hasLength(1));
      });

      test('a no for them holds in both', () async {
        saved(const OccasionSettings(autoSend: true));
        one(last: anna);
        answers().answer(no: [await person(anna)]);
        one(last: konrad);
        await run();
        expect(repository.sent, isEmpty);
        expect(asked(), isEmpty);
        expect(drafted(), {konrad});
      });

      test('turned off in one of them, nothing is sent in the other', () async {
        saved(const OccasionSettings(autoSend: true, manualOnlyChats: {anna}));
        one(last: konrad);
        answers().answer(yes: [await person(anna)]);
        await run();
        expect(repository.sent, isEmpty);
      });
    });

    group('a yes is for one contact and one date:', () {
      for (final (what, now) in [
        (
          'another contact with another date',
          () => entry(anna, id: '7', name: 'Ben', birthday: '1980-12-21'),
        ),
        (
          'another contact with the same date',
          () => entry(anna, id: '7', name: 'Ben'),
        ),
        ('the contact got another name', () => entry(anna, name: 'Ben')),
        (
          'the contact got another date',
          () => entry(anna, birthday: '1995-12-21'),
        ),
      ]) {
        test(what, () async {
          saved(const OccasionSettings(autoSend: true));
          contacts({anna});
          await run(DateTime(2026, 12, 20, 9, 5));
          answers().answer(yes: [await person(anna)]);
          expect(asked(), isEmpty);
          repository.setDeviceContacts(ContactBook.fromEntries([now()]));
          await run();
          expect(repository.sent, isEmpty);
          expect(drafted(), {anna});
          expect(asked(), {anna});
        });
      }

      test('and keeps neither the name nor the date', () async {
        saved(const OccasionSettings(autoSend: true));
        contacts({anna});
        answers().answer(yes: [await person(anna)]);
        final kept = stores.settings.getJson(WeftSettings.contactGreetings)!;
        final rooms = (await chat(anna)).roomIds;
        expect(kept['yes'], hasLength(rooms.length));
        for (final word in [
          'Contact',
          '12-21',
          'id ',
          anna,
          annaNumber,
          ...rooms,
        ]) {
          expect('$kept', isNot(contains(word)));
        }
      });
    });

    group('planning', () {
      test('happens when the address book has something new, once', () async {
        saved(const OccasionSettings(autoSend: true));
        await run();
        final service = container.read(occasionServiceProvider);
        final before = service.plannings;
        // By the listener alone: nobody comes with the chat list here.
        await withClock(Clock.fixed(morning), () async {
          for (var i = 0; i < 100; i++) {
            contacts(i.isEven ? {anna} : {anna, konrad});
          }
          await pumpEventQueue();
          await service.settle();
        });
        expect(service.plannings, before + 1);
        expect(drafted(), {anna, konrad});
      });
    });

    group('with the address book in use', () {
      void inUse() {
        stores.settings.setBool(
          WeftSettings.useDeviceContactNames,
          value: true,
        );
        saved(const OccasionSettings(autoSend: true));
      }

      /// Anna's birthday, taken over with a tap and agreed to.
      Future<void> takenOver() async {
        inUse();
        for (final room in {anna, ...(await chat(anna)).roomIds}) {
          stores.settings.setString(
            '${ChatBirthdays.prefix}$room',
            ChatBirthdays.encode(
              const YearlyDate(12, 21, year: 1994),
              fromContacts: true,
            ),
          );
        }
        contacts({anna});
        answers().answer(yes: [await person(anna)]);
      }

      Future<void> readNow() async {
        await withClock(Clock.fixed(morning), () async {
          container.listen(contactNamesSyncProvider, (_, _) {});
          await pumpEventQueue();
          await container.read(occasionServiceProvider).settle();
        });
      }

      test('nobody is greeted before it is read', () async {
        inUse();
        for (final chat in [anna, konrad]) {
          stores.settings.setString('${ChatBirthdays.prefix}$chat', '--12-21');
        }
        repository.used
          ..[anna] = DateTime(2026, 12, 19)
          ..[konrad] = DateTime(2026, 12, 20);
        read = () => (
          ContactBook.fromEntries([
            entry(anna, also: [konrad]),
          ]),
          ContactsAccess.granted,
        );
        await run();
        expect(repository.sent, isEmpty);
        expect(notices.shown, isEmpty);
        await readNow();
        expect(repository.sent, hasLength(1));
        expect(sentTo(), {konrad});
      });

      test('a birthday taken over is sent while it may be read', () async {
        await takenOver();
        read = () =>
            (ContactBook.fromEntries([entry(anna)]), ContactsAccess.granted);
        await run();
        await readNow();
        expect(sentTo(), {anna});
      });

      test('and not once that was taken away', () async {
        await takenOver();
        await run();
        await readNow();
        expect(repository.sent, isEmpty);
        expect(drafted(), {anna});
        expect(asked(), isEmpty);
      });
    });
  });

  group('the answers', () {
    Chat chat(List<String> rooms) => Chat(
      id: rooms.first,
      title: 'Somebody',
      sources: [
        for (final room in rooms)
          ChatSource(roomId: room, network: ChatNetwork.signal),
      ],
    );
    BirthdayPerson known(
      Set<String> keys, [
      List<List<String>> chats = const [
        ['!one:example.org'],
      ],
    ]) => BirthdayPerson(
      chats: [for (final rooms in chats) chat(rooms)],
      date: const YearlyDate(12, 21),
      source: BirthdaySource.contacts,
      contacts: keys,
    );

    test('of a contact entered twice: a no wins', () {
      final answers = const ContactGreetings()
          .answered([
            known({'a'}),
          ], answer: true)
          .answered([
            known({'b'}),
          ], answer: false);
      expect(answers.of(known({'a', 'c'})), isTrue);
      expect(answers.of(known({'a', 'b'})), isFalse);
      expect(answers.of(known({'c'})), isNull);
      expect(
        answers
            .answered([
              known({'a'}),
            ], answer: null)
            .of(known({'a'})),
        isNull,
      );
    });

    test('a yes is for the chats there were, a no for all', () {
      const one = '!one:example.org';
      const two = '!two:example.org';
      BirthdayPerson at(List<List<String>> chats) => known({'a'}, chats);
      final yes = const ContactGreetings().answered([
        at([
          [one],
        ]),
      ], answer: true);
      final both = const ContactGreetings().answered([
        at([
          [one],
          [two],
        ]),
      ], answer: true);
      final no = const ContactGreetings().answered([
        at([
          [one],
        ]),
      ], answer: false);
      for (final (chats, afterOne, afterBoth) in [
        (
          [
            [one],
          ],
          true,
          true,
        ),
        (
          [
            [two],
          ],
          null,
          true,
        ),
        // Greeted in the first; the other one is only there too.
        (
          [
            [one],
            [two],
          ],
          true,
          true,
        ),
        // Merged: it may go out by either.
        (
          [
            [one, two],
          ],
          null,
          true,
        ),
      ]) {
        expect(yes.of(at(chats)), afterOne);
        expect(both.of(at(chats)), afterBoth);
        expect(no.of(at(chats)), isFalse);
        expect(ContactGreetings.fromJson(yes.toJson()).of(at(chats)), afterOne);
      }
    });

    test('that cannot be read are none', () {
      for (final json in [
        null,
        <String, Object?>{},
        <String, Object?>{'yes': 'a', 'no': 1},
        <String, Object?>{
          'yes': [1, null],
        },
      ]) {
        expect(ContactGreetings.fromJson(json).of(known({'a'})), isNull);
      }
    });

    test('stay on this device', () {
      expect(SyncPolicy.syncsSetting(WeftSettings.contactGreetings), isFalse);
    });
  });

  group('the question', () {
    final question = find.byKey(const ValueKey('contact-greetings-question'));
    final yes = find.byKey(const ValueKey('contact-greetings-yes'));
    final choose = find.byKey(const ValueKey('contact-greetings-choose'));
    final no = find.byKey(const ValueKey('contact-greetings-no'));

    Future<void> pump(WidgetTester tester, Widget child) => pumpWeft(
      tester,
      child,
      size: const Size(412, 1600),
      repository: repository,
      stores: stores,
    );

    ContactGreetings answers() => ContactGreetings.fromJson(
      stores.settings.getJson(WeftSettings.contactGreetings),
    );

    Map<String, bool?> given(WidgetTester tester) => {
      for (final person in ProviderScope.containerOf(
        tester.element(find.byType(Navigator).first),
      ).read(birthdayPeopleProvider).people)
        person.chat.id: answers().of(person),
    };

    testWidgets('comes with the switch, says who, and takes a yes', (
      tester,
    ) async {
      contacts(everyone);
      await pump(tester, const OccasionsScreen());
      expect(question, findsNothing);
      await tester.tap(find.byKey(const ValueKey('occasions-auto-send')));
      await tester.pumpAndSettle();
      expect(find.text('3 birthdays found in your contacts'), findsOneWidget);
      expect(
        find.text('Greet these people automatically too?'),
        findsOneWidget,
      );
      for (final id in everyone) {
        final person = (await tester.runAsync(() => chat(id)))!;
        expect(
          find.descendant(
            of: question,
            matching: find.textContaining(person.title),
          ),
          findsOneWidget,
        );
      }
      await tester.tap(yes);
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(given(tester).values, everyElement(isTrue));
    });

    testWidgets('lets the people be chosen; closing it answers nothing', (
      tester,
    ) async {
      saved(const OccasionSettings(autoSend: true));
      contacts(everyone);
      await pump(tester, const OccasionsScreen());
      await tester.tap(choose);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);

      await tester.tap(choose);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('contact-greetings-person-$konrad')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-greetings-save')));
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(given(tester), {anna: false, michael: false, konrad: true});
    });

    testWidgets('is asked in the chat list, once', (tester) async {
      saved(const OccasionSettings(autoSend: true));
      contacts({anna});
      await pump(tester, Material(child: InboxNotes(onSignIn: (_) {})));
      expect(find.text('1 birthday found in your contacts'), findsOneWidget);
      expect(find.text('Greet this person automatically too?'), findsOneWidget);
      expect(choose, findsNothing);
      await tester.tap(no);
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(given(tester)[anna], isFalse);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, Material(child: InboxNotes(onSignIn: (_) {})));
      expect(question, findsNothing);
    });

    testWidgets('can be answered and changed on the person’s page', (
      tester,
    ) async {
      final person = (await tester.runAsync(() => chat(anna)))!;
      contacts({anna});
      await pump(
        tester,
        Material(
          child: Consumer(
            builder: (context, ref, _) =>
                Column(children: occasionTiles(context, ref, person)),
          ),
        ),
      );
      final auto = find.byKey(const ValueKey('contact-greetings-auto-send'));
      final birthday = find.byKey(const ValueKey('contact-greetings-birthday'));
      expect(birthday, findsNothing);
      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(given(tester)[anna], isTrue);
      expect(tester.widget<SwitchListTile>(birthday).value, isTrue);
      await tester.tap(birthday);
      await tester.pumpAndSettle();
      expect(given(tester)[anna], isFalse);
      await tester.tap(birthday);
      await tester.pumpAndSettle();
      expect(given(tester)[anna], isTrue);
      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(given(tester)[anna], isNull);
      expect(birthday, findsNothing);
    });
  });
}

class _Notices implements OccasionNotices {
  final List<OccasionNotice> shown = [];

  @override
  Future<void> show(OccasionNotice notice) async => shown.add(notice);

  @override
  Future<void> schedule(OccasionNotice notice) async {}

  @override
  Future<void> cancel(int id) async {}
}
