import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_settings/program_setting_host.dart';
import 'package:weft/app/ai_settings/setting_catalogue.dart';
import 'package:weft/app/ai_settings/setting_changes.dart';
import 'package:weft/app/ai_settings/setting_spec.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/setting_page_opener.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft_store/weft_store.dart';

import 'support/ai_settings_scenes.dart';
import 'support/companion_tools_fixtures.dart';
import 'support/golden_harness.dart';
import 'support/session_fakes.dart';

/// What a tap on the cards, the note and the list does.
void main() {
  void scene(
    String what,
    AiSettingsScene scene,
    Future<void> Function(WidgetTester tester) check,
  ) => testWidgets(what, (tester) async {
    await withClock(Clock.fixed(toolsNow), () async {
      await pumpAiSettingsScene(tester, scene);
      await check(tester);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  SettingsStore settings(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(Navigator).first),
    listen: false,
  ).read(storesProvider).settings;

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder keyed(String prefix) => find.byWidgetPredicate(
    (w) => switch (w.key) {
      ValueKey(value: final String key) => key.startsWith(prefix),
      _ => false,
    },
  );

  scene('the cards of the three levels', AiSettingsScene.cards, (tester) async {
    final semantics = tester.ensureSemantics();
    // Changed: Undo puts it back.
    expect(find.bySemanticsLabel('From Light to Dark'), findsOneWidget);
    semantics.dispose();
    await tap(tester, find.byKey(const ValueKey('setting-undo-c1')));
    expect(settings(tester).getString(WeftSettings.themeMode), 'light');
    expect(find.text('Undone'), findsOneWidget);

    // Waiting: nothing is changed before the tap.
    expect(find.text('Not changed yet'), findsOneWidget);
    expect(
      settings(tester).getBool(WeftSettings.sendReadReceipts, fallback: true),
      isTrue,
    );
    await tap(tester, find.byKey(const ValueKey('setting-approve-c2')));
    expect(
      settings(tester).getBool(WeftSettings.sendReadReceipts, fallback: true),
      isFalse,
    );

    // Only the user: a button, and nothing about how it is set.
    expect(find.text('Only you can change this'), findsOneWidget);
    expect(find.text('Open page'), findsOneWidget);
  });

  scene('a card says what else would start', AiSettingsScene.asks, (
    tester,
  ) async {
    for (final (id, text) in const [
      ('a2', 'greetings are then sent without asking you'),
      ('a3', 'your contacts then see your points'),
      ('a4', 'your AI then reads waiting messages'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('setting-brings-$id')),
          matching: find.textContaining(text),
        ),
        findsOneWidget,
      );
    }
    expect(find.byKey(const ValueKey('setting-brings-a1')), findsNothing);
    // Nothing has changed until the tap, the harmless one included.
    expect(settings(tester).getString(WeftSettings.themeMode), 'dark');
    await tap(tester, find.byKey(const ValueKey('setting-approve-a1')));
    expect(settings(tester).getString(WeftSettings.themeMode), 'light');
  });

  scene('not now', AiSettingsScene.cards, (tester) async {
    await tap(tester, find.byKey(const ValueKey('setting-refuse-c2')));
    expect(find.text('Declined, nothing changed'), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-approve-c2')), findsNothing);
    expect(
      settings(tester).getBool(WeftSettings.sendReadReceipts, fallback: true),
      isTrue,
    );
  });

  scene('the user changed it themselves since', AiSettingsScene.cards, (
    tester,
  ) async {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
      listen: false,
    );
    container.read(_ledgerProvider);
    final spec = settingById('theme')!;
    await spec.control!.set(container.read(_refProvider), 'amoled', null);
    await tester.pumpAndSettle();
    expect(find.textContaining('Changed again since then'), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-undo-c1')), findsNothing);
  });

  scene('a program asks, over any page', AiSettingsScene.request, (
    tester,
  ) async {
    expect(
      find.text('“Desk assistant” wants to change a setting'),
      findsOneWidget,
    );
    await tap(tester, keyed('setting-approve-'));
    expect(
      settings(tester).getBool(WeftSettings.sendReadReceipts, fallback: true),
      isFalse,
    );
    expect(find.textContaining('wants to change'), findsNothing);
  });

  testWidgets('a tap meant for something else does not agree', (tester) async {
    await pumpAiSettingsScene(tester, AiSettingsScene.note);
    await tester.pump(const Duration(seconds: 10));
    ledgerOf(
      tester,
    ).ask(settingById('read_receipts')!, false, client: 'Desk', clientId: 'k1');
    await tester.pump();
    await tester.tap(keyed('setting-approve-'), warnIfMissed: false);
    await tester.pump();
    expect(ledgerOf(tester).state.last.status, SettingChangeStatus.waiting);
    await tester.pump(kProgramSettingArmTime);
    await tester.tap(keyed('setting-approve-'));
    await tester.pumpAndSettle();
    expect(ledgerOf(tester).state.last.status, SettingChangeStatus.changed);
  });

  scene('the note about a program has Undo, and goes', AiSettingsScene.note, (
    tester,
  ) async {
    expect(find.text('“Desk assistant” changed a setting'), findsOneWidget);
    expect(settings(tester).getBool(WeftSettings.sendOnEnter), isTrue);
    await tester.tap(keyed('setting-undo-'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings(tester).getBool(WeftSettings.sendOnEnter), isFalse);
    expect(find.text('Undone'), findsOneWidget);
    await tester.pump(kProgramSettingNoteTime);
    expect(find.text('“Desk assistant” changed a setting'), findsNothing);
  });

  scene('the list says what, when, by whom', AiSettingsScene.history, (
    tester,
  ) async {
    expect(find.text('AI companion'), findsWidgets);
    expect(find.text('“Desk assistant” over MCP'), findsWidgets);
    expect(find.textContaining('Anna Berg'), findsOneWidget);
    // What waits or only led somewhere was no change.
    expect(find.byKey(const ValueKey('ai-change-c2')), findsNothing);
    expect(find.byKey(const ValueKey('ai-change-c3')), findsNothing);
    await tap(tester, find.byKey(const ValueKey('setting-undo-h4')));
    expect(settings(tester).getDouble(WeftSettings.textScale), 1);
  });

  scene('a new key may not change settings', AiSettingsScene.mcpKey, (
    tester,
  ) async {
    final box = find.widgetWithText(CheckboxListTile, 'settings');
    expect(tester.widget<CheckboxListTile>(box).value, isFalse);
    expect(find.textContaining('Change settings'), findsOneWidget);
    await tap(tester, box);
    expect(tester.widget<CheckboxListTile>(box).value, isTrue);
  });

  scene('the switch of the companion', AiSettingsScene.permission, (
    tester,
  ) async {
    bool on() => CompanionToolSettings.fromJson(
      settings(tester).getJson(kCompanionToolsKey),
    ).changeSettings;
    expect(on(), isTrue);
    expect(const CompanionToolSettings().changeSettings, isFalse);
    // The switch itself: the middle of the row may be its "More".
    await tap(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('companion-tools-settings')),
        matching: find.byType(Switch),
      ),
    );
    expect(on(), isFalse);
  });

  for (final page in SettingPage.values) {
    testWidgets('a card opens the page ${page.name}', (tester) async {
      late BuildContext at;
      await pumpWeft(
        tester,
        Builder(
          builder: (context) {
            at = context;
            return const Scaffold(body: Text('here'));
          },
        ),
        size: const Size(800, 1600),
        stores: toolsStores(const CompanionToolSettings()),
        deviceManager: FakeDeviceManager(const []),
        keyBackup: FakeKeyBackup(),
      );
      openSettingPage(
        ProviderScope.containerOf(at, listen: false).read(_refProvider),
        messengers: const Scaffold(body: Text('messengers')),
        discover: const Scaffold(body: Text('discover')),
      )(at, page);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(Navigator.of(at).canPop(), isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}

final _refProvider = Provider<Ref>((ref) => ref);
final _ledgerProvider = Provider((ref) => ref.watch(settingChangesProvider));
