import 'package:clock/clock.dart';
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

  ContactEntry entry(String chat, {String birthday = '1994-12-21'}) =>
      ContactEntry(
        name: 'Contact of $chat',
        numbers: [repository.numbers[chat]!],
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
      for (final chat in container.read(contactGreetingsToAskProvider)) chat.id,
    };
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
        yes: [await chat(anna), await chat(konrad)],
        no: [await chat(michael)],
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
      answers().answer(yes: [await chat(anna)]);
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

    test('one taken over from the contacts is asked about', () async {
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
      answers().answer(yes: await chatsNow());
      await run();
      expect(repository.sent, isEmpty);
      answers().answer(forget: await chatsNow());
      expect(asked(), isEmpty);
      saved(const OccasionSettings(enabled: false, autoSend: true));
      container.read(settingsRevisionProvider.notifier).bump();
      expect(asked(), isEmpty);
      saved(OccasionSettings(autoSend: true, manualOnlyChats: {...everyone}));
      container.read(settingsRevisionProvider.notifier).bump();
      expect(asked(), isEmpty);
    });
  });

  group('the answers', () {
    Chat merged(List<String> rooms) => Chat(
      id: 'merged:${rooms.join()}',
      title: 'Person',
      sources: [
        for (final room in rooms)
          ChatSource(roomId: room, network: ChatNetwork.signal),
      ],
    );

    test('go with the rooms, and a no wins when chats are merged', () {
      final answers = const ContactGreetings()
          .answered([
            merged(['a']),
          ], answer: true)
          .answered([
            merged(['b']),
          ], answer: false);
      expect(answers.of(merged(['a', 'c'])), isTrue);
      expect(answers.of(merged(['a', 'b'])), isFalse);
      expect(answers.of(merged(['c'])), isNull);
      expect(
        answers
            .answered([
              merged(['a']),
            ], answer: null)
            .of(merged(['a'])),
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
        expect(ContactGreetings.fromJson(json).of(merged(['a'])), isNull);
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

    Future<Map<String, bool?>> given() async => {
      for (final chat in await chatsNow())
        if (everyone.contains(chat.id)) chat.id: answers().of(chat),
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
      expect((await tester.runAsync(given))!.values, everyElement(isTrue));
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
      expect(await tester.runAsync(given), {
        anna: false,
        michael: false,
        konrad: true,
      });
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
      expect((await tester.runAsync(given))![anna], isFalse);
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
      expect(answers().of(person), isTrue);
      expect(tester.widget<SwitchListTile>(birthday).value, isTrue);
      await tester.tap(birthday);
      await tester.pumpAndSettle();
      expect(answers().of(person), isFalse);
      await tester.tap(birthday);
      await tester.pumpAndSettle();
      expect(answers().of(person), isTrue);
      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(answers().of(person), isNull);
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
