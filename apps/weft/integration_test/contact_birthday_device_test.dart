import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/contact/birthday_tiles.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import '../test/support/bridged_group.dart';

/// Numbers without a country are German from now on, as set in the settings.
void useGermanNumbers(SettingsStore settings, ProviderContainer container) {
  settings.setString(WeftSettings.defaultCountryCode, '49');
  container.read(settingsRevisionProvider.notifier).bump();
}

/// Birthdays out of the real address book of a phone, through the contacts
/// plugin and Sennit's own channel, for chats of an invented account.
///
/// `tooling/scripts/contact_birthday_device.py` puts the invented contacts
/// into an emulator or a simulator, runs this, answers the permission prompt,
/// adds a contact when "STEP change" is printed, and takes the pictures.
/// Without it there is nobody in the address book and the test fails.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  /// Prints without expecting: to see what an older version does.
  const report = bool.fromEnvironment('REPORT_ONLY');

  testWidgets('birthdays from the phone', (tester) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return markTestSkipped('needs the address book of a phone');
    }
    final account = await BridgedGroup.open();
    final db = WeftDatabase.openAt(':memory:');
    final identities = IdentityStore(db);
    final stores = WeftStores.inMemory();

    String room(String chat) => '!$chat:example.org';
    void chat(String id, String ghost, String name, {String? topic}) {
      final made = account.bridged(room(id), '@$ghost:example.org', name);
      if (topic != null) account.topic(made, topic);
    }

    chat('country', 'whatsapp_4915100012341', 'W One (WA)');
    chat('national', 'whatsapp_4915100012342', 'W Two (WA)');
    chat(
      'signal',
      'signal_0a1b2c43',
      'Mia Sample (Signal)',
      topic: 'Signal private chat with +4915100012343',
    );
    chat('name', 'signal_0a1b2c44', 'Nora Example (Signal)');
    chat('telegram', 'telegram_71234567845', 'T Five (Telegram)');
    chat('time', 'whatsapp_4915100012346', 'W Six (WA)');
    chat('two', 'whatsapp_4915100012347', 'W Seven (WA)');
    chat('merged', 'signal_0a1b2c48', 'Ole Beispiel (Signal)');
    chat('mergedwa', 'whatsapp_4915100012348', 'Ole Beispiel (WA)');
    chat('typed', 'whatsapp_4915100012349', 'W Nine (WA)');
    chat('later', 'whatsapp_4915100012350', 'W Ten (WA)');
    chat('nobody', 'signal_0a1b2c51', 'N Eleven (Signal)');

    const signal = '@signal_0a1b2c48:example.org';
    const whatsApp = '@whatsapp_4915100012348:example.org';
    for (final (id, network, at) in [
      (signal, ChatNetwork.signal, room('merged')),
      (whatsApp, ChatNetwork.whatsapp, room('mergedwa')),
    ]) {
      identities.upsertHandle(
        NetworkHandle(
          id: id,
          network: network,
          remoteId: id,
          matrixUserId: id,
          roomId: at,
          displayName: 'Ole Beispiel',
          unifiedContactId: 'contact_ole',
        ),
      );
    }
    identities.saveDecision((
      pair: pairKey(signal, whatsApp),
      verdict: MergeVerdict.merged.name,
      source: MergeDecisionSource.user.name,
      decidedAt: DateTime.utc(2026, 12),
    ));
    stores.settings.setString(
      '${ChatBirthdays.prefix}${room('typed')}',
      '1980-10-10',
    );

    final MatrixChatRepository repository = await account.repository(
      store: identities,
    );
    final cases = [
      for (final id in const [
        'country',
        'national',
        'signal',
        'name',
        'telegram',
        'time',
        'two',
        'merged',
        'typed',
        'later',
        'nobody',
      ])
        (id, repository.chatForRoom(room(id))!),
    ];

    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        storesBootstrapProvider.overrideWith((ref) async => stores),
        chatRepositoryProvider.overrideWithValue(repository),
      ],
    );
    container.listen(contactNamesSyncProvider, (_, _) {});

    Future<void> show(Widget child, {WeftThemeMode mode = WeftThemeMode.dark}) {
      return tester.pumpWidget(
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
    }

    Future<void> wait(Duration time) async {
      final end = DateTime.now().add(time);
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    Future<bool> until(bool Function() there, Duration time) async {
      final end = DateTime.now().add(time);
      while (!there() && DateTime.now().isBefore(end)) {
        await wait(const Duration(milliseconds: 300));
      }
      return there();
    }

    Future<void> step(String name) async {
      // ignore: avoid_print
      print('STEP $name');
      await wait(const Duration(seconds: 4));
    }

    String row(String id) {
      final tile = tester.widget<ListTile>(
        find.descendant(
          of: find.byKey(ValueKey(id), skipOffstage: false),
          matching: find.byKey(
            const ValueKey('contact-birthday'),
            skipOffstage: false,
          ),
          skipOffstage: false,
        ),
      );
      return (tile.subtitle! as Text).data!;
    }

    final rows = Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              for (final (id, chat) in cases)
                Column(
                  key: ValueKey(id),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 16, top: 4),
                      child: Text(id),
                    ),
                    BirthdayTile(chat: chat),
                  ],
                ),
            ],
          ),
        ),
      ),
    );

    void expectRow(String id, String text) {
      final shown = row(id);
      // ignore: avoid_print
      print('ROW $id = $shown');
      if (!report) expect(shown, text, reason: id);
    }

    Future<void> profile(String id, WeftThemeMode mode) async {
      final chat = cases.firstWhere((c) => c.$1 == id).$2;
      await show(ContactProfileScreen(chatId: chat.id), mode: mode);
      await wait(const Duration(seconds: 1));
      final group = find.byKey(const ValueKey('contact-group-occasions'));
      await tester.scrollUntilVisible(
        group,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Occasions and greetings'));
      await wait(const Duration(seconds: 1));
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('contact-birthday')),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await wait(const Duration(seconds: 1));
    }

    // Before the permission: every chat without a birthday offers it, and
    // nothing asks by itself.
    await show(rows);
    await wait(const Duration(seconds: 2));
    expectRow('country', 'Add a birthday');
    expectRow('typed', 'October 10, 1980');
    await profile('signal', WeftThemeMode.light);
    await step('shot offer-light');
    await profile('signal', WeftThemeMode.dark);
    await step('shot offer-dark');

    // ignore: avoid_print
    print('STEP permission');
    if (report) {
      await enableDeviceContacts(
        stores.settings,
        onChanged: container.read(settingsRevisionProvider.notifier).bump,
      );
    } else {
      await tester.tap(find.byKey(const ValueKey('contact-birthday-contacts')));
    }
    expect(
      await until(
        () => stores.settings.getBool(WeftSettings.useDeviceContactNames),
        const Duration(seconds: 60),
      ),
      isTrue,
      reason: 'the permission',
    );

    await show(rows);
    await wait(const Duration(seconds: 6));
    expectRow('country', 'March 14, 1990 · from your contacts');
    // A number without its country, while nobody named one, is only offered.
    expectRow('national', 'Bo Muster in your contacts: January 2');
    useGermanNumbers(stores.settings, container);
    await until(
      () => row('national') == 'January 2 · from your contacts',
      const Duration(seconds: 20),
    );
    expectRow('national', 'January 2 · from your contacts');
    expectRow('signal', 'May 6, 1991 · from your contacts');
    expectRow('name', 'Nora Example in your contacts: April 5, 1993');
    if (Platform.isAndroid) {
      expectRow('telegram', 'July 9, 1994 · from your contacts');
    }
    expectRow('time', 'July 8, 1992 · from your contacts');
    expectRow('two', 'Your contacts give different birthdays. Tap to choose.');
    expectRow('merged', 'August 9, 1988 · from your contacts');
    expectRow('typed', 'October 10, 1980');
    expectRow('later', 'Add a birthday');
    expectRow('nobody', 'Add a birthday');

    await step('change');
    final arrived = await until(
      () => row('later') != 'Add a birthday',
      const Duration(seconds: 40),
    );
    // ignore: avoid_print
    print('STEP changed $arrived');
    expectRow('later', 'November 11 · from your contacts');

    final settings = container.read(occasionSettingsProvider);
    for (final (_, chat) in cases) {
      expect(settings.sendsAutomatically(chat.id), isFalse);
    }

    for (final (mode, name) in const [
      (WeftThemeMode.light, 'light'),
      (WeftThemeMode.dark, 'dark'),
    ]) {
      for (final id in const ['signal', 'name', 'two']) {
        await profile(id, mode);
        await step('shot $id-$name');
      }
    }
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await repository.dispose();
    db.dispose();
    // ignore: avoid_print
    print('STEP done');
  }, timeout: const Timeout(Duration(minutes: 8)));
}
