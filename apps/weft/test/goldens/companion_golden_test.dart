import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/inbox/inbox_shell.dart' show formatInboxTime;
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';

/// Goldens for the AI companion: its settings, its chat with the crisis
/// card, and its row in the inbox.
void main() {
  setUpAll(loadGoldenFonts);

  final start = DateTime.utc(2026, 12, 18, 17, 5);

  CompanionMessage message(
    int minutes,
    String text, {
    bool ai = false,
    CompanionMessageKind kind = CompanionMessageKind.text,
  }) => CompanionMessage(
    id: 'm$minutes-${kind.name}-$ai',
    fromCompanion: ai,
    text: text,
    at: start.add(Duration(minutes: minutes)),
    kind: kind,
  );

  WeftStores companionStores({bool crisis = false}) {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings
      ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
      ..setString(WeftSettings.llmModel, 'qwen3:8b')
      ..setBool(kCompanionEnabledKey, value: true)
      ..setJson(
        kCompanionSettingsKey,
        const CompanionSettings(
          name: 'Robin',
          personality: CompanionPersonality.calm,
          frequency: CompanionFrequency.fewTimesAWeek,
        ).toJson(),
      )
      ..setJson(kCompanionMemoryKey, {
        'notes': [
          CompanionNote(
            id: 'n1',
            text: 'Sings in the church choir on Thursdays',
            at: start,
          ).toJson(),
          CompanionNote(
            id: 'n2',
            text: 'Daughter Mia lives in Hamburg',
            at: start,
          ).toJson(),
        ],
      })
      ..setJson(kCompanionConversationKey, {
        'messages': [
          message(
            0,
            'Hi, I’m Robin, an AI companion, not a person. I’m here to chat '
            'whenever you’d like some company. How has your day been so far?',
            ai: true,
            kind: CompanionMessageKind.intro,
          ).toJson(),
          message(3, 'Quiet. Choir practice was cancelled again.').toJson(),
          message(
            4,
            'That’s a shame, you were looking forward to it. Have you told '
            'Mia? She might enjoy hearing about the Christmas concert.',
            ai: true,
          ).toJson(),
          if (crisis) ...[
            message(9, 'Some evenings I don’t want to live anymore.').toJson(),
            message(
              9,
              '',
              ai: true,
              kind: CompanionMessageKind.crisisResources,
            ).toJson(),
            message(
              10,
              'I’m really glad you told me. That sounds very heavy, and you '
              'deserve support right now. Could you call one of the lines '
              'above, or someone close to you like Mia, tonight?',
              ai: true,
            ).toJson(),
          ],
        ],
      })
      ..setInt(
        kCompanionReadKey,
        start.add(const Duration(days: 1)).millisecondsSinceEpoch,
      );
    return stores;
  }

  for (final (mode, suffix) in const [
    (WeftThemeMode.dark, 'dark'),
    (WeftThemeMode.light, 'light'),
  ]) {
    testWidgets('the settings, $suffix', (tester) async {
      await pumpWeft(
        tester,
        const CompanionScreen(),
        size: const Size(620, 1440),
        mode: mode,
        stores: companionStores(),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('companion_settings_$suffix.png'),
      );
    });

    testWidgets('the chat with the crisis lines, $suffix', (tester) async {
      await pumpWeft(
        tester,
        const CompanionChatScreen(),
        size: const Size(600, 1300),
        mode: mode,
        stores: companionStores(crisis: true),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('companion_chat_$suffix.png'),
      );
    });
  }

  testWidgets('the row in the inbox', (tester) async {
    await pumpWeft(
      tester,
      const Scaffold(
        body: Padding(
          padding: EdgeInsets.only(top: 16),
          child: Column(children: [CompanionEntry(time: formatInboxTime)]),
        ),
      ),
      size: const Size(420, 110),
      stores: companionStores(),
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('companion_inbox_row_dark.png'),
    );
  });
}
