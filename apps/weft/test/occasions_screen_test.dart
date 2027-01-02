import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/birthday_tiles.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';

/// What the occasions screen and the person page write.
void main() {
  WeftStores stores() {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    return stores;
  }

  OccasionSettings saved(WeftStores stores) =>
      OccasionSettings.fromJson(stores.settings.getJson(kOccasionSettingsKey));

  testWidgets('a holiday is switched on, and the switch is stored', (
    tester,
  ) async {
    final store = stores();
    await pumpWeft(
      tester,
      const OccasionsScreen(),
      size: const Size(620, 1600),
      stores: store,
    );
    expect(find.text('Occasions and greetings'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('occasions-holiday-christmas')));
    await tester.pumpAndSettle();
    expect(saved(store).holidays, {Holiday.christmas});
    await tester.tap(find.byKey(const ValueKey('occasions-enabled')));
    await tester.pumpAndSettle();
    expect(saved(store).enabled, isFalse);
    // Everything under the master switch is hidden while it is off.
    expect(find.byKey(const ValueKey('occasions-time')), findsNothing);
  });

  testWidgets('a birthday entered on the person page is kept per room', (
    tester,
  ) async {
    final store = stores();
    await pumpWeft(
      tester,
      const ContactProfileScreen(chatId: 'merged:anna'),
      size: const Size(412, 1600),
      stores: store,
    );
    final group = find.text('Occasions and greetings');
    await tester.scrollUntilVisible(
      group,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('Add a birthday'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('contact-birthday')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('birthday-month')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('February').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(WeftDropdownField<int>).last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('29'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('29').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('birthday-save')));
    await tester.pumpAndSettle();

    final rows = {
      for (final MapEntry(:key, :value) in store.settings.all().entries)
        if (key.startsWith(ChatBirthdays.prefix)) key: value,
    };
    expect(rows, isNotEmpty);
    expect(rows.values.toSet(), {'--02-29'});
    expect(rows.keys, contains('${ChatBirthdays.prefix}merged:anna'));
    expect(find.text('February 29'), findsOneWidget);
  });

  testWidgets('a year that does not exist cannot be saved', (tester) async {
    await pumpWeft(
      tester,
      Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const BirthdayDialog(initial: YearlyDate(3, 14)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
      size: const Size(500, 700),
      stores: stores(),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('birthday-year')), '12');
    await tester.pumpAndSettle();
    final save = tester.widget<FilledButton>(
      find.byKey(const ValueKey('birthday-save')),
    );
    expect(save.onPressed, isNull);
    expect(find.text('Not a valid year'), findsOneWidget);
  });
}
