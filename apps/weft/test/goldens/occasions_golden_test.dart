import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';
import '../support/seeded_repository.dart';

/// Goldens for occasions and greetings: the settings screen with a holiday
/// on and the birthdays coming up, and a chat on the day, its greeting
/// waiting in the composer.
void main() {
  setUpAll(loadGoldenFonts);

  final today = DateTime(2026, 12, 20, 10);
  late DemoChatRepository demo;

  setUp(() => demo = DemoChatRepository(uploadTick: Duration.zero));
  tearDown(() => demo.dispose());

  WeftStores settingsStores() {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings
      ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
      ..setString(WeftSettings.llmModel, 'qwen3:8b')
      ..setString('${ChatBirthdays.prefix}merged:anna', '1994-12-21')
      ..setString(
        '${ChatBirthdays.prefix}!konrad_wa_room:example.org',
        '--12-28',
      )
      ..setString(
        '${ChatBirthdays.prefix}!sofia_tg_room:example.org',
        '1990-01-06',
      )
      ..setJson(
        kOccasionSettingsKey,
        const OccasionSettings(
          holidays: {Holiday.christmas},
          holidayChats: {
            'merged:anna',
            '!konrad_wa_room:example.org',
            '!design_room:example.org',
          },
        ).toJson(),
      );
    return stores;
  }

  testWidgets('the settings screen, both themes', (tester) async {
    await withClock(Clock.fixed(today), () async {
      for (final (mode, suffix) in const [
        (WeftThemeMode.dark, 'dark'),
        (WeftThemeMode.light, 'light'),
      ]) {
        await pumpWeft(
          tester,
          OccasionsScreen(key: ValueKey(suffix)),
          size: const Size(620, 1420),
          mode: mode,
          repository: demo,
          stores: settingsStores(),
        );
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('occasions_settings_$suffix.png'),
        );
      }
    });
  });

  testWidgets('a greeting waiting in the composer, both themes', (
    tester,
  ) async {
    const greeting =
        'Happy birthday, Anna! 🎂 I hope the new flat feels like home by now. '
        'Have a wonderful day!';
    for (final (mode, suffix) in const [
      (WeftThemeMode.dark, 'dark'),
      (WeftThemeMode.light, 'light'),
    ]) {
      final repository = SeededChatRepository(
        demo,
        title: 'Anna Maven',
        messages: [
          seededMessage(
            eventId: r'$1',
            body: 'Finally moved in! Boxes everywhere 📦',
            minutesAgo: 60 * 30,
          ),
          seededMessage(
            eventId: r'$2',
            body: 'congrats!! need a hand with the shelves on saturday?',
            isOwn: true,
            minutesAgo: 60 * 29,
          ),
          seededMessage(
            eventId: r'$3',
            body: 'Yes please, I’ll bring pizza 🍕',
            minutesAgo: 60 * 29 - 5,
          ),
        ],
      );
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.settings.setString(
        '${DraftsNotifier.prefix}${repository.chatId}',
        greeting,
      );
      await pumpWeft(
        tester,
        ChatView(key: ValueKey(suffix), chatId: repository.chatId),
        size: const Size(600, 900),
        mode: mode,
        repository: repository,
        stores: stores,
      );
      await expectLater(
        find.byType(ChatView),
        matchesGoldenFile('occasions_greeting_$suffix.png'),
      );
    }
  });
}
