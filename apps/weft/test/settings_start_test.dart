/// The settings' start page and its one switch: what the simple view leaves
/// out, what it never leaves out, and who starts with what.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/advanced_settings.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft/app/inbox_shortcuts.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/mcp_service.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/app/settings_paths.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/sync_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/settings/device_sync_screen.dart';
import 'package:weft/features/settings/integrations_screen.dart';
import 'package:weft/features/settings/look_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const tall = Size(500, 2400);
  final tools = find.byKey(const ValueKey('settings-entry-tools'));
  final note = find.byKey(const ValueKey('settings-tidy-note'));

  Future<void> pump(WidgetTester tester, WeftStores stores) =>
      pumpWeft(tester, const SettingsScreen(), size: tall, stores: stores);

  /// Stores somebody has used Sennit with.
  WeftStores used() =>
      WeftStores.inMemory()
        ..settings.setBool(WeftSettings.onboardingDone, value: true);

  bool startsAdvanced(WeftStores stores) {
    decideAdvancedStart(stores.settings);
    return stores.settings.getBool(WeftSettings.advancedStart);
  }

  group('what the switch starts as', () {
    test('off for somebody new, without a note', () {
      final stores = WeftStores.inMemory();
      expect(startsAdvanced(stores), isFalse);
      expect(stores.settings.getBool(WeftSettings.advancedNote), isFalse);
    });

    test('off for somebody who changed nothing advanced, with the note', () {
      final stores = used();
      stores.settings.setString(WeftSettings.themeMode, 'light');
      expect(startsAdvanced(stores), isFalse);
      expect(stores.settings.getBool(WeftSettings.advancedNote), isTrue);
    });

    test('on for each advanced setting that was changed', () {
      final changes = <AdvancedSetting, void Function(SettingsStore)>{
        AdvancedSetting.density: (s) => s.setDouble(WeftSettings.density, -1),
        AdvancedSetting.hideDeleted: (s) =>
            s.setBool(WeftSettings.hideDeletedMessages, value: true),
        AdvancedSetting.emojiBubble: (s) =>
            s.setBool(WeftSettings.emojiOnlyBubble, value: false),
        AdvancedSetting.mentionsOnly: (s) => s.setJson(
          WeftSettings.notifyPolicy,
          NotificationPolicy(mentionsOnly: true).toJson(),
        ),
        AdvancedSetting.syncSecrets: (s) =>
            s.setBool(WeftSettings.syncSecrets, value: true),
        AdvancedSetting.voiceLanguage: (s) =>
            s.setString(WeftSettings.transcriptionLanguage, 'de'),
        AdvancedSetting.chatListIcons: (s) =>
            s.setJson(WeftSettings.inboxBar(WeftDesign.clean.name), {
              'bottom': [kChatsTab, 'calendar'],
            }),
      };
      for (final MapEntry(key: setting, value: change) in changes.entries) {
        final stores = used();
        expect(setting.changedIn(stores.settings), isFalse, reason: '$setting');
        change(stores.settings);
        expect(setting.changedIn(stores.settings), isTrue, reason: '$setting');
        expect(startsAdvanced(stores), isTrue, reason: '$setting');
        expect(stores.settings.getBool(WeftSettings.advancedNote), isFalse);
      }
    });

    test('a bar that was set back counts as unchanged', () {
      final settings = WeftStores.inMemory().settings;
      for (final design in WeftDesign.values) {
        settings.setJson(WeftSettings.inboxBar(design.name), {
          'top': [for (final s in HomeBar.header) s.id],
        });
      }
      expect(AdvancedSetting.chatListIcons.changedIn(settings), isFalse);
    });

    test('nothing counts as changed before anybody changed anything', () {
      final settings = WeftStores.inMemory().settings;
      expect([
        for (final s in AdvancedSetting.values)
          if (s.changedIn(settings)) s,
      ], isEmpty);
    });

    test('on for somebody who uses one of the tools', () {
      final tools = <String, void Function(SettingsStore)>{
        'Home Assistant': (s) =>
            s.setString(WeftSettings.homeAssistantUrl, 'http://ha.local'),
        'paperless': (s) =>
            s.setString(WeftSettings.paperlessUrl, 'http://paper.local'),
        'the relay': (s) =>
            s.setString(kSennitWebRelayUrl, 'https://relay.example'),
        'a paired browser': (s) => PairingRegistry(s).pair('key', 'Firefox'),
        'an MCP key': (s) => s.setJson(kMcpKeysSetting, {
          'keys': [
            {'id': 'a', 'revoked': false},
          ],
        }),
      };
      for (final MapEntry(key: name, value: setUp) in tools.entries) {
        final stores = used();
        setUp(stores.settings);
        expect(startsAdvanced(stores), isTrue, reason: name);
      }
      // A key that was withdrawn is no longer in use.
      final stores = used();
      stores.settings.setJson(kMcpKeysSetting, {
        'keys': [
          {'id': 'a', 'revoked': true},
        ],
      });
      expect(startsAdvanced(stores), isFalse);
      // Shared calendars are kept in the keychain, not among the settings.
      final linked = used();
      decideAdvancedStart(linked.settings, calendarLinks: true);
      expect(linked.settings.getBool(WeftSettings.advancedStart), isTrue);
    });

    test('is decided once, and changes no setting', () {
      final stores = used();
      stores.settings.setString(WeftSettings.themeMode, 'light');
      final before = stores.settings.all();
      expect(startsAdvanced(stores), isFalse);
      final after = stores.settings.all();
      expect(after.keys.toSet().difference(before.keys.toSet()), {
        WeftSettings.advancedStart,
        WeftSettings.advancedNote,
      });
      for (final key in before.keys) {
        expect(after[key], before[key], reason: key);
      }
      // What is changed later does not turn it by itself.
      stores.settings.setDouble(WeftSettings.density, -1);
      expect(startsAdvanced(stores), isFalse);
      // Only the user's own choice travels to their other devices.
      expect(stores.settings.getString(WeftSettings.showAdvanced), isNull);
    });
  });

  group('the start page', () {
    testWidgets(
      'has eight entries and Discover, and the tools with the switch on',
      (tester) async {
        final stores = WeftStores.inMemory();
        await pump(tester, stores);
        final entries = find.byWidgetPredicate((widget) {
          final key = widget.key;
          return key is ValueKey<String> &&
              key.value.startsWith('settings-entry-');
        });
        expect(entries, findsNWidgets(9));
        expect(tools, findsNothing);

        await tester.tap(find.byKey(const ValueKey('settings-show-advanced')));
        await tester.pumpAndSettle();
        expect(entries, findsNWidgets(10));
        expect(tools, findsOneWidget);
        expect(stores.settings.getBool(WeftSettings.showAdvanced), isTrue);

        await tester.tap(find.byKey(const ValueKey('settings-show-advanced')));
        await tester.pumpAndSettle();
        expect(entries, findsNWidgets(9));
      },
    );

    testWidgets('keeps the tools in sight while one is set up', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings.setString(
        WeftSettings.homeAssistantUrl,
        'http://ha.local',
      );
      await pump(tester, stores);
      expect(tools, findsOneWidget);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('settings-show-advanced')),
            )
            .value,
        isFalse,
      );
    });

    for (final (name, serving, text) in [
      (
        'running',
        const SennitWebServing(running: true, port: kSennitWebPort),
        en.sennitWebServingBanner,
      ),
      (
        'failing',
        const SennitWebServing(failed: true),
        en.sennitWebServeFailed(kSennitWebPort),
      ),
      (
        'open in two places',
        const SennitWebServing(
          running: true,
          port: kSennitWebPort,
          twoPlaces: true,
        ),
        en.sennitWebTwoPlacesStatus,
      ),
    ]) {
      testWidgets('shows Sennit Web $name in the simple view', (tester) async {
        final stores = WeftStores.inMemory();
        tester.view.physicalSize = tall;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storesProvider.overrideWithValue(stores),
              chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
              sennitWebServerProvider.overrideWith(() => _Serving(serving)),
            ],
            child: MaterialApp(
              localizationsDelegates: weftLocalizationsDelegates,
              theme: WeftTheme.build(),
              home: const SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: tools, matching: find.text(text)),
          findsOneWidget,
        );
      });
    }

    final account = find.byKey(const ValueKey('settings-entry-account'));

    /// The start page with sync on that ended with [outcome], on a device
    /// that waits for its keys or does not.
    Future<void> synced(
      WidgetTester tester,
      SyncOutcome outcome, {
      required bool waiting,
      Widget page = const SettingsScreen(),
    }) async {
      final stores = WeftStores.inMemory();
      stores.settings.setBool(WeftSettings.syncEnabled, value: true);
      tester.view.physicalSize = tall;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
            unlockWaitingProvider.overrideWith(() => _Waiting(waiting)),
            deviceSyncStatusProvider.overrideWith(() => _Synced(outcome)),
            deviceSyncRunnerProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: page,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Color? colorOf(WidgetTester tester, Finder text) =>
        tester.widget<Text>(text).style?.color;
    final error = WeftTheme.build().colorScheme.error;
    final noKey = en.deviceSyncStatusNoKey(SettingsPaths.recoveryKey(en));

    testWidgets('waits calmly for the key of another device', (tester) async {
      await synced(tester, SyncOutcome.noKey, waiting: true);
      final said = find.descendant(
        of: account,
        matching: find.text(en.unlockWaitingTitle),
      );
      expect(said, findsOneWidget);
      expect(colorOf(tester, said), isNull);
      expect(find.text(noKey), findsNothing);

      // And so do the pages behind it.
      await openSettingsPage(tester, SettingsPage.account);
      final row = find.text(en.unlockWaitingTitle);
      expect(row, findsOneWidget);
      expect(colorOf(tester, row), isNull);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(DeviceSyncScreen), findsOneWidget);
      expect(find.text(en.unlockWaitingTitle), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsNothing);
    });

    testWidgets('says that the key is missing when none is coming', (
      tester,
    ) async {
      await synced(tester, SyncOutcome.noKey, waiting: false);
      final said = find.descendant(of: account, matching: find.text(noKey));
      expect(colorOf(tester, said), error);
      expect(find.text(en.unlockWaitingTitle), findsNothing);
    });

    testWidgets('keeps another sync problem in sight while it waits', (
      tester,
    ) async {
      await synced(tester, SyncOutcome.failed, waiting: true);
      final said = find.descendant(
        of: account,
        matching: find.text(en.deviceSyncStatusFailed),
      );
      expect(colorOf(tester, said), error);
    });

    testWidgets('names a messenger that is signed out', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings.setJson(WeftSettings.lostSignIns, {
        'lost': [
          const LostSignIn(
            network: ChatNetwork.whatsapp,
            loginId: '1',
            accountName: '+49 30 000001',
          ).toJson(),
        ],
        'accounts': {
          'whatsapp': ['1'],
        },
      });
      await pump(tester, stores);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-entry-messengers')),
          matching: find.textContaining('WhatsApp'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('says once that things were tidied up', (tester) async {
      final stores = used();
      decideAdvancedStart(stores.settings);
      await pump(tester, stores);
      expect(note, findsOneWidget);
      await tester.tap(
        find.descendant(of: note, matching: find.byType(IconButton)),
      );
      await tester.pumpAndSettle();
      expect(note, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await pump(tester, stores);
      expect(note, findsNothing);
    });
  });

  group('a folded part', () {
    final fold = find.byKey(const ValueKey('settings-advanced-look'));
    Finder inFold(String text) =>
        find.descendant(of: fold, matching: find.text(text));

    Future<void> look(WidgetTester tester, WeftStores stores) =>
        pumpWeft(tester, const LookScreen(), size: tall, stores: stores);

    testWidgets('says what is in it, or how much was changed', (tester) async {
      final stores = WeftStores.inMemory();
      await look(tester, stores);
      expect(inFold(en.settingsAdvancedLookSummary), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      stores.settings
        ..setBool(WeftSettings.hideDeletedMessages, value: true)
        ..setBool(WeftSettings.emojiOnlyBubble, value: false);
      await look(tester, stores);
      expect(inFold(en.settingsAdvancedChanged(2)), findsOneWidget);
      expect(find.text(en.appearanceHideDeletedTitle), findsNothing);

      // Set back, it is not changed any more.
      await tester.tap(fold);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.appearanceHideDeletedTitle));
      await tester.pumpAndSettle();
      expect(inFold(en.settingsAdvancedChanged(1)), findsOneWidget);
    });

    testWidgets('opens and closes with the keyboard', (tester) async {
      await look(tester, WeftStores.inMemory());
      Focus.of(tester.element(inFold(en.settingsAdvancedTitle))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(en.appearanceHideDeletedTitle), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(en.appearanceHideDeletedTitle), findsNothing);
    });

    testWidgets('tells a screen reader whether it is open', (tester) async {
      final semantics = tester.ensureSemantics();
      await look(tester, WeftStores.inMemory());
      expect(
        tester.getSemantics(fold),
        isSemantics(
          isHeader: true,
          hasExpandedState: true,
          isExpanded: false,
          hasTapAction: true,
        ),
      );
      await tester.tap(fold);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(fold),
        isSemantics(hasExpandedState: true, isExpanded: true),
      );
      semantics.dispose();
    });
  });

  group('search', () {
    testWidgets('says that a found setting was changed', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings.setBool(WeftSettings.hideDeletedMessages, value: true);
      await pump(tester, stores);
      await tester.enterText(
        find.byType(SettingsSearchField),
        en.appearanceHideDeletedTitle,
      );
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(SettingsBadge, en.settingsChangedBadge),
        findsOneWidget,
      );
    });

    testWidgets('unfolds a part without turning the switch', (tester) async {
      final stores = WeftStores.inMemory();
      await pump(tester, stores);
      await openFoundSetting(tester, en.appearanceHideDeletedTitle);
      expect(find.byType(LookScreen), findsOneWidget);
      expect(find.text(en.appearanceHideDeletedTitle), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-target-mark')),
        findsOneWidget,
      );
      expect(stores.settings.getString(WeftSettings.showAdvanced), isNull);
    });

    testWidgets('leads to the tools while they are not listed', (tester) async {
      await pump(tester, WeftStores.inMemory());
      expect(tools, findsNothing);
      await openFoundSetting(tester, en.integrationsHomeAssistantTitle);
      expect(find.byType(IntegrationsScreen), findsOneWidget);
    });
  });

  // Every page draws in every design, in Arabic and with large text, without
  // a row that does not fit.
  for (final design in WeftDesign.values) {
    for (final (name, variant, size) in [
      ('on a phone', weftGoldenBaseline, const Size(360, 3000)),
      ('on a tablet', weftGoldenBaseline, const Size(1024, 3000)),
      ('in Arabic', weftAccessibilityVariants[0], const Size(360, 3000)),
      ('with large text', weftAccessibilityVariants[1], const Size(360, 5200)),
    ]) {
      testWidgets('all pages fit in ${design.name} $name', (tester) async {
        for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
          for (final page in <Widget>[
            const SettingsScreen(),
            for (final page in SettingsPage.values) page.screen,
          ]) {
            final stores = WeftStores.inMemory();
            showAdvanced(stores);
            await pumpWeft(
              tester,
              page,
              size: size,
              mode: mode,
              design: design,
              variant: variant,
              stores: stores,
              ownUserId: '@alex:example.org',
            );
            expect(tester.takeException(), isNull, reason: '$page $mode');
            await tester.pumpWidget(const SizedBox());
          }
        }
      });
    }
  }
}

class _Waiting extends UnlockWaiting {
  _Waiting(this.waiting);

  final bool waiting;

  @override
  bool build() => waiting;
}

class _Synced extends DeviceSyncStatusNotifier {
  _Synced(this.outcome);

  final SyncOutcome outcome;

  @override
  DeviceSyncStatus? build() => (outcome: outcome, at: DateTime(2027));
}

class _Serving extends SennitWebController {
  _Serving(this.serving);

  final SennitWebServing serving;

  @override
  SennitWebServing build() => serving;
}
