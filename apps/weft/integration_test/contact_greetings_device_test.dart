import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft/services/occasions/occasion_notices.dart';
import 'package:weft_design/weft_design.dart';

import '../test/support/bridged_group.dart';
import 'contact_birthday_device_test.dart' as birthdays;

/// The question whether to greet the people whose birthday is in the phone's
/// contacts, and what is sent with and without a yes: after
/// `contact_birthday_device_test.dart`, with the same contacts, started by the
/// same script. The account answers itself, nothing leaves the device.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  birthdays.main();

  testWidgets(
    'nobody in the contacts is greeted without a yes',
    (tester) async {
      if (!Platform.isAndroid && !Platform.isIOS) {
        return markTestSkipped('needs the address book of a phone');
      }
      final account = await BridgedGroup.open();
      final stores = WeftStores.inMemory();
      final notices = _Notices();

      String room(String chat) => '!$chat:example.org';
      for (final (id, ghost, name) in const [
        ('ada', 'whatsapp_4915100012341', 'W One (WA)'),
        ('gil', 'whatsapp_4915100012346', 'W Six (WA)'),
        ('two', 'whatsapp_4915100012347', 'W Seven (WA)'),
        ('mia', 'signal_0a1b2c43', 'Mia Sample (Signal)'),
      ]) {
        final chat = account.bridged(room(id), '@$ghost:example.org', name);
        if (id == 'mia') {
          account.topic(chat, 'Signal private chat with +4915100012343');
        }
        // Written to before, so it is no message request.
        await account.say(chat, '\$$id', me, 'Hello');
      }
      final repository = await account.repository();
      String chat(String id) => repository.chatForRoom(room(id))!.id;

      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) async => stores),
          chatRepositoryProvider.overrideWithValue(repository),
          sennitEditionProvider.overrideWithValue(SennitEdition.community),
          occasionNoticesProvider.overrideWithValue(notices),
        ],
      );
      container
        ..listen(contactNamesSyncProvider, (_, _) {})
        ..listen(chatsProvider, (_, _) {})
        // As the chat list does: it is what has numbers looked up.
        ..listen(contactGreetingsToAskProvider, (_, _) {})
        ..listen(birthdayPeopleProvider, (_, _) {});
      await container.read(chatsProvider.future);

      Future<void> wait(Duration time) async {
        final end = DateTime.now().add(time);
        while (DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      Future<void> show(Widget child, WeftThemeMode mode) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            key: UniqueKey(),
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: weftLocalizationsDelegates,
              supportedLocales: weftSupportedLocales,
              theme: WeftAppearance(
                mode: mode,
                seed: WeftTheme.defaultSeed,
              ).themeFor(Brightness.dark, surface: WeftSurface.touch),
              home: child,
            ),
          ),
        );
        await wait(const Duration(seconds: 1));
      }

      Future<void> shot(String name) async {
        // ignore: avoid_print
        print('STEP shot $name');
        await wait(const Duration(seconds: 4));
      }

      /// Five past nine on a day: what is due then gets done.
      Future<void> day(int year, int month, int day) =>
          withClock(Clock.fixed(DateTime(year, month, day, 9, 5)), () async {
            final service = container.read(occasionServiceProvider);
            await service.onChats(await container.read(chatsProvider.future));
            await service.replan();
            await service.settle();
            // ignore: avoid_print
            print(
              'DAY $year-$month-$day: ${account.sent.length} sent, '
              '${notices.shown.length} notices',
            );
          });
      Set<String> asked() => {
        for (final person in container.read(contactGreetingsToAskProvider))
          person.chat.id,
      };

      await enableDeviceContacts(
        stores.settings,
        onChanged: container.read(settingsRevisionProvider.notifier).bump,
      );
      birthdays.useGermanNumbers(stores.settings, container);
      await wait(const Duration(seconds: 6));

      // Finding birthdays neither turns sending on nor asks about it.
      expect(container.read(birthdayPeopleProvider).people, hasLength(3));
      expect(container.read(occasionSettingsProvider).autoSend, isFalse);
      expect(asked(), isEmpty);

      final question = find.byKey(const ValueKey('contact-greetings-question'));
      await show(const OccasionsScreen(), WeftThemeMode.light);
      expect(question, findsNothing);
      final sendThem = find.byKey(const ValueKey('occasions-auto-send'));
      await tester.scrollUntilVisible(
        sendThem,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(sendThem);
      await wait(const Duration(seconds: 1));
      expect(container.read(occasionSettingsProvider).autoSend, isTrue);
      expect(asked(), {chat('ada'), chat('gil'), chat('mia')});

      // Nobody answered: prepared, not sent.
      await day(2027, 3, 14);
      expect(account.sent, isEmpty);
      expect(notices.shown.single.chatId, chat('ada'));
      expect(notices.shown.single.body, weftPlatformL10n().occasionNoticeReady);

      for (final (mode, name) in const [
        (WeftThemeMode.light, 'light'),
        (WeftThemeMode.dark, 'dark'),
      ]) {
        await show(const OccasionsScreen(), mode);
        await tester.scrollUntilVisible(
          question,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await wait(const Duration(seconds: 1));
        await shot('question-settings-$name');
        await show(
          Scaffold(
            body: SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: InboxNotes(onSignIn: (_) {}),
              ),
            ),
          ),
          mode,
        );
        expect(question, findsOneWidget);
        await shot('question-chats-$name');
        await tester.tap(
          find.byKey(const ValueKey('contact-greetings-choose')),
        );
        await wait(const Duration(seconds: 1));
        await tester.tap(
          find.byKey(ValueKey('contact-greetings-person-${chat('mia')}')),
        );
        await wait(const Duration(seconds: 1));
        await shot('question-choose-$name');
        if (mode == WeftThemeMode.light) {
          // Closed without saving: no answer.
          await tester.tapAt(const Offset(10, 60));
          await wait(const Duration(seconds: 1));
          expect(asked(), hasLength(3));
        }
      }
      await tester.tap(find.byKey(const ValueKey('contact-greetings-save')));
      await wait(const Duration(seconds: 1));
      expect(question, findsNothing);
      expect(asked(), isEmpty);

      // The one yes was for Mia: one greeting, once.
      await day(2027, 5, 6);
      await day(2027, 5, 6);
      expect(account.sent.single['body'], contains('Mia'));
      expect(notices.shown.last.chatId, chat('mia'));
      expect(notices.shown.last.body, weftPlatformL10n().occasionNoticeSent);

      // Not ticked, and next year for whoever was a draft before the answer.
      for (final (id, year, month, date) in const [
        ('gil', 2027, 7, 8),
        ('ada', 2028, 3, 14),
      ]) {
        await day(year, month, date);
        expect(notices.shown.last.chatId, chat(id));
        expect(notices.shown.last.body, weftPlatformL10n().occasionNoticeReady);
      }
      // Two contacts with one number and two birthdays: nothing on either.
      await day(2028, 2, 3);
      await day(2028, 9, 19);
      expect(notices.shown, hasLength(4));
      expect(account.sent, hasLength(1));

      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await repository.dispose();
      stores.dispose();
      // ignore: avoid_print
      print('STEP asked');
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

/// Keeps what would be announced, so that nothing asks for that permission.
class _Notices implements OccasionNotices {
  final List<OccasionNotice> shown = [];

  @override
  Future<void> show(OccasionNotice notice) async => shown.add(notice);

  @override
  Future<void> schedule(OccasionNotice notice) async {}

  @override
  Future<void> cancel(int id) async {}
}
