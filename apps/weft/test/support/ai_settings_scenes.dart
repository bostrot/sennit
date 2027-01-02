import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_settings/program_setting_host.dart';
import 'package:weft/app/ai_settings/setting_catalogue.dart';
import 'package:weft/app/ai_settings/setting_changes.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/settings/ai_changes_screen.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/features/settings/mcp_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'companion_tools_fixtures.dart';
import 'golden_harness.dart';

/// The pictures of settings changed by an AI. Everything in them is invented.
enum AiSettingsScene {
  cards(Size(480, 1080)),

  /// Cards that ask although the setting is a harmless one, and cards that say
  /// what else starts.
  asks(Size(480, 1500)),
  permission(Size(480, 900)),
  mcpKey(Size(480, 980)),
  request(Size(480, 700)),
  note(Size(480, 700)),
  history(Size(480, 860));

  const AiSettingsScene(this.size);
  final Size size;
}

/// The changes of the app that is up.
SettingChanges ledgerOf(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(Navigator).first),
  listen: false,
).read(settingChangesProvider.notifier);

/// Puts [scene] up. Run it inside a clock fixed at [toolsNow].
Future<void> pumpAiSettingsScene(
  WidgetTester tester,
  AiSettingsScene scene, {
  WeftThemeMode mode = WeftThemeMode.dark,
  WeftDesign design = WeftDesign.current,
  Locale locale = const Locale('en'),
}) async {
  final german = locale.languageCode == 'de';
  String say(String en, String de) => german ? de : en;
  int ago(int minutes) =>
      toolsNow.subtract(Duration(minutes: minutes)).millisecondsSinceEpoch;

  final stores =
      toolsStores(
          const CompanionToolSettings(
            mode: CompanionToolMode.askActions,
            read: true,
            changeSettings: true,
          ),
        )
        ..settings.setString(WeftSettings.themeMode, 'dark')
        ..settings.setDouble(WeftSettings.textScale, 1.1)
        ..settings.setJson(
          kCompanionSettingsKey,
          const CompanionSettings(name: 'Robin').toJson(),
        );
  if (scene == AiSettingsScene.asks) {
    stores.settings
      ..setJson(
        kOccasionSettingsKey,
        const OccasionSettings(enabled: false, autoSend: true).toJson(),
      )
      ..setBool(TodoGamificationSettings.enabled, value: false)
      ..setBool(TodoGamificationSettings.share, value: true);
  }
  // The companion's tools are in the folded part of its page.
  if (scene == AiSettingsScene.permission) {
    stores.settings.setBool(WeftSettings.showAdvanced, value: true);
  }
  Map<String, Object?> change(
    String id,
    String setting,
    int minutes,
    SettingChangeStatus status, {
    Object? before,
    Object? after,
    String? client,
    String? chat,
    String? chatTitle,
  }) => {
    'id': id,
    'setting': setting,
    'at': ago(minutes),
    'status': status.name,
    'before': ?before,
    'after': ?after,
    'client': ?client,
    'client_id': client == null ? null : 'k1',
    'chat': ?chat,
    'chat_title': ?chatTitle,
  };
  final desk = say('Desk assistant', 'Schreibtisch');
  stores.settings.setJson(kSettingChangesKey, {
    'changes': [
      if (scene == AiSettingsScene.history) ...[
        change(
          'h1',
          'chat_muted',
          1600,
          SettingChangeStatus.changed,
          before: false,
          after: true,
          chat: '!anna',
          chatTitle: 'Anna Berg',
        ),
        change(
          'h2',
          'design',
          95,
          SettingChangeStatus.undone,
          before: 'current',
          after: 'bold',
          client: desk,
        ),
        change(
          'h3',
          'read_receipts',
          40,
          SettingChangeStatus.changed,
          before: false,
          after: true,
        ),
        change(
          'h4',
          'text_size',
          12,
          SettingChangeStatus.changed,
          before: 100,
          after: 110,
          client: desk,
        ),
      ],
      change(
        'c1',
        'theme',
        6,
        SettingChangeStatus.changed,
        before: 'light',
        after: 'dark',
      ),
      change(
        'c2',
        'read_receipts',
        4,
        SettingChangeStatus.waiting,
        before: true,
        after: false,
      ),
      change('c3', 'app_lock', 2, SettingChangeStatus.page),
      if (scene == AiSettingsScene.asks) ...[
        change(
          'a1',
          'theme',
          9,
          SettingChangeStatus.waiting,
          before: 'dark',
          after: 'light',
        ),
        change(
          'a2',
          'greetings_prepared',
          7,
          SettingChangeStatus.waiting,
          before: false,
          after: true,
        ),
        change(
          'a3',
          'todo_points',
          5,
          SettingChangeStatus.waiting,
          before: false,
          after: true,
        ),
        change(
          'a4',
          'reply_reminders',
          3,
          SettingChangeStatus.waiting,
          before: false,
          after: true,
        ),
      ],
    ],
  });
  CompanionMessage said(
    String id,
    int minutes,
    String text, {
    bool ai = true,
  }) => CompanionMessage(
    id: id,
    fromCompanion: ai,
    text: text,
    at: DateTime.fromMillisecondsSinceEpoch(ago(minutes)),
  );
  CompanionMessage card(String id, int minutes) => CompanionMessage(
    id: 'line-$id',
    fromCompanion: true,
    text: '',
    at: DateTime.fromMillisecondsSinceEpoch(ago(minutes)),
    kind: CompanionMessageKind.settingCard,
    setting: id,
  );
  stores.settings
    ..setJson(kCompanionConversationKey, {
      'messages': [
        for (final m in [
          if (scene == AiSettingsScene.asks) ...[
            said('q1', 9, say('Light mode', 'Heller Modus'), ai: false),
            card('a1', 9),
            said(
              'q2',
              8,
              say('Prepare birthday greetings', 'Bereite Grüße vor'),
              ai: false,
            ),
            card('a2', 7),
            said(
              'q3',
              6,
              say('Turn on points', 'Schalte die Punkte ein'),
              ai: false,
            ),
            card('a3', 5),
            said(
              'q4',
              4,
              say('Turn on reply reminders', 'Antworterinnerungen ein'),
              ai: false,
            ),
            card('a4', 3),
          ] else ...[
            said(
              'm1',
              7,
              say('Dark mode please', 'Dunkelmodus bitte'),
              ai: false,
            ),
            card('c1', 6),
            said(
              'm2',
              6,
              say('Done, it is dark now.', 'Erledigt, jetzt ist es dunkel.'),
            ),
            said(
              'm3',
              5,
              say('Turn off read receipts', 'Lesebestätigungen ausschalten'),
              ai: false,
            ),
            card('c2', 4),
            said(
              'm4',
              4,
              say(
                'Tap Change on the card if you want that.',
                'Tippe auf der Karte auf Ändern, wenn du das möchtest.',
              ),
            ),
            said(
              'm5',
              3,
              say(
                'And turn off the app lock',
                'Und schalte die App-Sperre aus',
              ),
              ai: false,
            ),
            card('c3', 2),
            said(
              'm6',
              2,
              say(
                'Only you can do that. The button takes you there.',
                'Das kannst nur du. Der Knopf bringt dich hin.',
              ),
            ),
          ],
        ])
          m.toJson(),
      ],
    })
    ..setInt(
      kCompanionReadKey,
      toolsNow.add(const Duration(days: 1)).millisecondsSinceEpoch,
    );

  await pumpWeft(
    tester,
    switch (scene) {
      AiSettingsScene.cards ||
      AiSettingsScene.asks => const CompanionChatScreen(),
      AiSettingsScene.permission => const CompanionScreen(),
      AiSettingsScene.mcpKey => const McpScreen(),
      AiSettingsScene.history => const AiChangesScreen(),
      AiSettingsScene.request || AiSettingsScene.note =>
        const ProgramSettingHost(child: AiSettingsScreen()),
    },
    size: scene.size,
    mode: mode,
    design: design,
    variant: WeftGoldenVariant(name: 'scene', locale: locale),
    stores: stores,
    repository: ToolsRepository([toolsChat('!anna', 'Anna Berg')]),
  );

  switch (scene) {
    case AiSettingsScene.permission:
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('companion-tools-settings')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    case AiSettingsScene.mcpKey:
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pumpAndSettle();
    case AiSettingsScene.request:
      ledgerOf(
        tester,
      ).ask(settingById('read_receipts')!, false, client: desk, clientId: 'k1');
      await tester.pump();
      await tester.pump(kProgramSettingArmTime);
      await tester.pumpAndSettle();
    case AiSettingsScene.note:
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ProgramSettingHost)),
        listen: false,
      );
      final change = await ledgerOf(
        tester,
      ).change(settingById('enter_sends')!, true, client: desk, clientId: 'k1');
      container.read(programSettingNoteProvider.notifier).show(change);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    case AiSettingsScene.cards ||
        AiSettingsScene.asks ||
        AiSettingsScene.history:
      break;
  }
}
