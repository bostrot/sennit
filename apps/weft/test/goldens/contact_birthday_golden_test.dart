import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_design/weft_design.dart';

import '../support/address_book_repository.dart';
import '../support/golden_harness.dart';

/// The birthday on a person's page, by what the phone's contacts say, and the
/// question whether to greet the people found there automatically.
void main() {
  setUpAll(loadGoldenFonts);

  ContactEntry contact(String name, String birthday, {bool number = true}) =>
      ContactEntry(
        name: name,
        numbers: [if (number) annaNumber],
        birthday: birthday,
      );

  for (final (scene, contacts) in [
    // Contacts were never read: the offer, on a phone.
    ('ask', null),
    ('found', [contact('Anna Maven', '1994-12-21')]),
    ('name_only', [contact('Anna Maven', '1994-12-21', number: false)]),
    (
      'choose',
      [contact('Anna Maven', '1994-12-21'), contact('Anna M.', '1994-12-20')],
    ),
  ]) {
    testWidgets('$scene, both themes', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final (mode, suffix) in const [
        (WeftThemeMode.dark, 'dark'),
        (WeftThemeMode.light, 'light'),
      ]) {
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        final repository = AddressBookRepository();
        addTearDown(repository.dispose);
        if (contacts != null) {
          repository.setDeviceContacts(ContactBook.fromEntries(contacts));
        }
        await pumpWeft(
          tester,
          ContactProfileScreen(
            key: ValueKey(suffix),
            chatId: AddressBookRepository.anna,
          ),
          size: const Size(412, 1100),
          mode: mode,
          repository: repository,
          stores: stores,
        );
        final group = find.text('Occasions and greetings');
        await tester.scrollUntilVisible(
          group,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(group);
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('contact_birthday_${scene}_$suffix.png'),
        );
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final (where, size, screen) in [
    ('settings', const Size(412, 900), const OccasionsScreen()),
    (
      'chats',
      const Size(412, 220),
      Material(
        child: Align(
          alignment: Alignment.topCenter,
          child: InboxNotes(onSignIn: (_) {}),
        ),
      ),
    ),
  ]) {
    testWidgets('whom to greet, asked in the $where, both themes', (
      tester,
    ) async {
      for (final (mode, suffix) in const [
        (WeftThemeMode.dark, 'dark'),
        (WeftThemeMode.light, 'light'),
      ]) {
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        stores.settings.setJson(
          kOccasionSettingsKey,
          const OccasionSettings(autoSend: true).toJson(),
        );
        final repository = AddressBookRepository();
        addTearDown(repository.dispose);
        final chats = [
          for (final chat in await repository.watchChats().first)
            if (!chat.isGroup) chat,
        ].take(5);
        repository.numbers.addAll({
          for (final (index, chat) in chats.indexed)
            chat.id: '+491510001234$index',
        });
        repository.setDeviceContacts(
          ContactBook.fromEntries([
            for (final chat in chats)
              ContactEntry(
                name: chat.title,
                numbers: [repository.numbers[chat.id]!],
                birthday: '1994-12-21',
              ),
          ]),
        );
        await pumpWeft(
          tester,
          KeyedSubtree(key: ValueKey(suffix), child: screen),
          size: size,
          mode: mode,
          repository: repository,
          stores: stores,
        );
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('contact_greetings_${where}_$suffix.png'),
        );
      }
    });
  }
}
