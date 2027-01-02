/// Searching the settings screen.
///
/// Three claims: every typed word has to appear somewhere in a row's title,
/// description or the screens above it; a row from a screen further down is
/// found and opens that screen at the row; and a row in a folded part is
/// found like any other.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/show_more.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/notifications_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/services/audio/voice_earpiece.dart';

import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const tall = Size(500, 2400);

  group('matching', () {
    const quiet = SettingsSearchEntry(
      title: 'Quiet hours',
      subtitle: 'A time of day that recurs',
      trail: ['Notifications'],
    );
    const previews = SettingsSearchEntry(
      title: 'Link previews',
      subtitle: 'Cards under links',
    );

    test('every word must appear, in any order and case', () {
      expect(quiet.matches('QUIET'), isTrue);
      expect(previews.matches('previews link'), isTrue);
      expect(previews.matches('link sound'), isFalse);
    });

    test('description and trail count', () {
      expect(quiet.matches('recurs'), isTrue);
      expect(quiet.matches('notifications quiet'), isTrue);
    });

    test('a word folded behind More counts', () {
      const receipts = SettingsSearchEntry(
        title: 'Read receipts',
        subtitle: 'Off, nobody sees that you read a message.',
        more: 'Your own devices still sync.',
      );
      expect(receipts.matches('devices sync'), isTrue);
    });

    test('title hits come before description hits', () {
      const describes = SettingsSearchEntry(
        title: 'Reply reminders',
        subtitle: 'Held during quiet hours',
      );
      final hits = searchSettings([describes, quiet], 'quiet');
      expect(hits.map((e) => e.title), ['Quiet hours', 'Reply reminders']);
    });

    test('an empty query finds nothing', () {
      expect(searchSettings([quiet, previews], '  '), isEmpty);
    });
  });

  group('settings screen', () {
    Future<void> pump(WidgetTester tester) => pumpWeft(
      tester,
      const SettingsScreen(),
      size: tall,
      stores: WeftStores.inMemory(),
    );

    Future<void> type(WidgetTester tester, String query) async {
      await tester.enterText(find.byType(SettingsSearchField), query);
      await tester.pumpAndSettle();
    }

    testWidgets('finds a setting by its folded words', (tester) async {
      await pump(tester);
      // A switch on one of the pages, found by what stands behind its "More".
      await type(tester, 'own devices still sync');
      expect(find.text(en.settingsReadReceiptsTitle), findsOneWidget);
      // And on a screen further down.
      await type(tester, 'already attached to a message');
      expect(find.text(en.linkPreviewsEncryptedTitle), findsOneWidget);
    });

    // A tablet is often typed on with a keyboard case, and the composer's
    // Return and Ctrl/⌘+Return work there, so the sheet saying so is offered;
    // a phone's would list keys almost nobody has.
    testWidgets('offers the shortcuts on a tablet and not on a phone', (
      tester,
    ) async {
      await pump(tester);
      await openSettingsPage(tester, SettingsPage.help);
      expect(find.text(en.settingsShortcutsTitle), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: const Size(900, 2400),
        stores: WeftStores.inMemory(),
      );
      await openSettingsPage(tester, SettingsPage.help);
      expect(find.text(en.settingsShortcutsTitle), findsOneWidget);
    });

    testWidgets('finds raise to listen only on a device with the sensor', (
      tester,
    ) async {
      const channel = MethodChannel(kVoiceEarpieceChannelName);
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final sensor in [true, false]) {
        messenger.setMockMethodCallHandler(channel, (_) async => sensor);
        await tester.pumpWidget(const SizedBox());
        await pumpWeft(
          tester,
          const SettingsScreen(),
          size: tall,
          stores: WeftStores.inMemory(),
        );
        await type(tester, en.raiseToListenTitle);
        expect(
          find.text(en.raiseToListenTitle),
          // The search field itself holds the words, too.
          sensor ? findsNWidgets(2) : findsOneWidget,
        );
      }
    });

    testWidgets('finds a row on a deeper screen and opens it', (tester) async {
      await pump(tester);
      expect(find.text(en.notificationsQuietHoursTitle), findsNothing);

      await type(tester, en.notificationsQuietHoursTitle.toLowerCase());
      expect(find.text(en.notificationsQuietHoursTitle), findsOneWidget);
      // The sections are gone while a search is showing.
      expect(find.text(en.settingsSectionChats), findsNothing);

      await tester.tap(find.text(en.notificationsQuietHoursTitle));
      await tester.pumpAndSettle();
      expect(find.byType(NotificationsScreen), findsOneWidget);
    });

    testWidgets('a found switch is opened where it stands, and marked', (
      tester,
    ) async {
      await pump(tester);
      await openFoundSetting(tester, en.settingsReadReceiptsTitle);

      final toggle = find.widgetWithText(
        MoreTile,
        en.settingsReadReceiptsTitle,
      );
      expect(toggle, findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-target-mark')),
        findsOneWidget,
      );
      expect(tester.widget<MoreTile>(toggle).value, isTrue);
      await tester.tap(find.text(en.settingsReadReceiptsTitle).last);
      await tester.pumpAndSettle();
      expect(tester.widget<MoreTile>(toggle).value, isFalse);
    });

    testWidgets('the online-status switch is on until turned off', (
      tester,
    ) async {
      await pump(tester);
      await openFoundSetting(tester, en.settingsSharePresenceTitle);

      final toggle = find.widgetWithText(
        SwitchListTile,
        en.settingsSharePresenceTitle,
      );
      expect(toggle, findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    });

    testWidgets('archived chats come back until told to stay', (tester) async {
      await pump(tester);
      await openFoundSetting(tester, en.settingsKeepArchivedTitle);

      final toggle = find.widgetWithText(
        SwitchListTile,
        en.settingsKeepArchivedTitle,
      );
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    });

    testWidgets('says so when nothing matches, and clears back', (
      tester,
    ) async {
      await pump(tester);
      await type(tester, 'zzzz no such setting');
      expect(find.text(en.settingsSearchNoResults), findsOneWidget);

      await tester.tap(find.byTooltip(en.settingsSearchClear));
      await tester.pumpAndSettle();
      expect(find.text(en.settingsSearchNoResults), findsNothing);
      expect(find.text(en.settingsSectionChats), findsOneWidget);
    });
  });
}
