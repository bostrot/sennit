/// Several shared calendars on the integrations screen.
///
/// The claim is about what is kept: every address the user typed, one per
/// line under the single secret that used to hold one, so an install that had
/// one calendar still has it and gains a way to add the next.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/integrations_screen.dart';
import 'package:weft/services/agenda/ics_calendar.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';
import 'support/shown_secret.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  // Tall, because the screen is a lazy list and the calendars are at its end.
  const tall = Size(500, 2400);

  Finder calendarFields() => find.byWidgetPredicate(
    (w) =>
        w is TextField &&
        w.decoration?.labelText == en.integrationsCalendarUrlField,
  );

  testWidgets('a stored address shows as one field, and more can be added', (
    tester,
  ) async {
    final stores = WeftStores.inMemory(secretStore: _Keychain())
      ..calendarIcsUrl = 'https://cal.example/work.ics';
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
    );

    expect(calendarFields(), findsOneWidget);
    // Whoever has the link reads the calendar: out of screenshots with it.
    expect(
      find.ancestor(of: calendarFields(), matching: shownSecret),
      findsOneWidget,
    );
    // One calendar has nothing to remove but its own text.
    expect(find.byTooltip(en.integrationsCalendarRemove), findsNothing);

    await tester.tap(find.text(en.integrationsCalendarAdd));
    await tester.pump();
    expect(calendarFields(), findsNWidgets(2));

    await tester.enterText(
      calendarFields().last,
      'webcal://cal.example/home.ics',
    );
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();

    expect(
      stores.calendarIcsUrl,
      'https://cal.example/work.ics\nwebcal://cal.example/home.ics',
    );
  });

  testWidgets('removing a calendar keeps the others', (tester) async {
    final stores = WeftStores.inMemory(secretStore: _Keychain())
      ..calendarIcsUrl =
          'https://cal.example/work.ics\nhttps://cal.example/home.ics';
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
    );

    expect(calendarFields(), findsNWidgets(2));
    await tester.tap(find.byTooltip(en.integrationsCalendarRemove).first);
    await tester.pump();
    expect(calendarFields(), findsOneWidget);

    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(stores.calendarIcsUrl, 'https://cal.example/home.ics');
  });

  testWidgets('a calendar that does not load stays listed, says so, and can be '
      'tried again', (tester) async {
    var down = true;
    final url = Uri.parse('https://cal.example/work.ics');
    final stores = WeftStores.inMemory(secretStore: _Keychain())
      ..calendarIcsUrl = '$url';
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
      sharedCalendar: IcsCalendarGroup([
        IcsCalendar(
          url: url,
          client: MockClient(
            (_) async => down
                ? http.Response('', 503)
                : http.Response('BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n', 200),
          ),
        ),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('$url'), findsOneWidget);
    expect(find.text(en.integrationsCalendarUnavailable), findsOneWidget);

    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(stores.calendarIcsUrl, '$url');

    down = false;
    await tester.tap(find.text(en.settingsTryAgain));
    await tester.pumpAndSettle();
    expect(find.text(en.integrationsCalendarUnavailable), findsNothing);
    expect(find.text('$url'), findsOneWidget);
  });

  testWidgets('saving keeps a link another device added meanwhile', (
    tester,
  ) async {
    final stores = WeftStores.inMemory(secretStore: _Keychain())
      ..calendarIcsUrl = 'https://cal.example/work.ics';
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
    );
    await stores.setCalendarIcsUrl(
      'https://cal.example/work.ics\nhttps://cal.example/synced.ics',
    );
    await tester.enterText(calendarFields(), 'https://cal.example/new.ics');
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(
      stores.calendarIcsUrl!.split('\n'),
      unorderedEquals([
        'https://cal.example/new.ics',
        'https://cal.example/synced.ics',
      ]),
    );
    expect(calendarFields(), findsNWidgets(2));
  });

  testWidgets('lost links are told until they are added again', (tester) async {
    final stores = WeftStores.inMemory(
      secretStore: _Keychain(),
      lostSecrets: {SecretStore.calendarIcsUrl},
    );
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
    );
    expect(find.text(en.integrationsCalendarLinksLost), findsOneWidget);
    // Saving something else is no answer to it.
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(stores.calendarLinksLost, isTrue);

    await tester.enterText(calendarFields(), 'https://cal.example/work.ics');
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(find.text(en.integrationsCalendarLinksLost), findsNothing);
    expect(stores.calendarIcsUrl, 'https://cal.example/work.ics');
  });

  testWidgets('a save the keychain refuses says so', (tester) async {
    final stores = WeftStores.inMemory(
      secretStore: _Keychain()..refuses = true,
    );
    await pumpWeft(
      tester,
      const IntegrationsScreen(),
      size: tall,
      stores: stores,
    );
    await tester.enterText(calendarFields(), 'https://cal.example/work.ics');
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(find.text(en.integrationsCalendarNotSaved), findsOneWidget);
    expect(find.text(en.commonSaved), findsNothing);
    expect(find.text('https://cal.example/work.ics'), findsOneWidget);
    expect(stores.calendarIcsUrl, isNull);
  });
}

class _Keychain extends SecretStore {
  final Map<String, String> _values = {};
  bool refuses = false;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (refuses) throw StateError('locked');
    if (value == null || value.isEmpty) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}
