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
          .read(Provider((ref) => birthdayPeople(ref, chats)))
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

    test('one taken over on the phone is asked about on a computer', () async {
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
      expect(asked(), {anna});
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

    group('one contact in two chats', () {
      /// Both the same person's, one used more recently than the other.
      void one({required String last}) {
        repository.used
          ..[anna] = DateTime(2026, 12, 19)
          ..[konrad] = DateTime(2026, 12, 19)
          ..[last] = DateTime(2026, 12, 20);
        repository.setDeviceContacts(
          ContactBook.fromEntries([
            entry(anna, also: [konrad]),
          ]),
        );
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
        // A day off from what the contact says: what was typed goes.
        stores.settings.setString('${ChatBirthdays.prefix}$anna', '--12-20');
        one(last: konrad);
        await run(DateTime(2026, 12, 20, 9, 5));
        expect(asked(), isEmpty);
        expect(sentTo(), {konrad});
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
        expect(kept['yes'], hasLength(1));
        for (final word in ['Contact', '12-21', 'id ', anna, annaNumber]) {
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
        stores.settings.setString('${ChatBirthdays.prefix}$anna', '1994-12-21');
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
    BirthdayPerson known(Set<String> keys) => BirthdayPerson(
      chats: const [],
      date: const YearlyDate(12, 21),
      source: BirthdaySource.contacts,
      answerKeys: keys,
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
      ).read(birthdayPeopleProvider))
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
