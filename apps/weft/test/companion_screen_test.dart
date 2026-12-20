import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// What the companion's settings and chat do with a tap.
void main() {
  WeftStores withServer() {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings
      ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
      ..setString(WeftSettings.llmModel, 'qwen3:8b');
    return stores;
  }

  testWidgets('off until the user turns it on; on, it introduces itself', (
    tester,
  ) async {
    final stores = withServer();
    await pumpWeft(
      tester,
      const CompanionScreen(),
      size: const Size(620, 1600),
      stores: stores,
    );
    final toggle = find.byKey(const ValueKey('companion-enabled'));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    // Nothing below the switch while it is off.
    expect(find.byKey(const ValueKey('companion-name')), findsNothing);
    expect(stores.settings.getJson(kCompanionConversationKey), isNull);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(find.byKey(const ValueKey('companion-name')), findsOneWidget);
    final saved = stores.settings.getJson(kCompanionConversationKey)!;
    final first = CompanionMessage.fromJson(
      (saved['messages']! as List).single,
    )!;
    expect(first.kind, CompanionMessageKind.intro);
    expect(first.text, contains('not a person'));
  });

  testWidgets('a frequency picked is stored', (tester) async {
    final stores = withServer();
    stores.settings.setBool(kCompanionEnabledKey, value: true);
    await pumpWeft(
      tester,
      const CompanionScreen(),
      size: const Size(620, 2000),
      stores: stores,
    );
    await tester.tap(find.byKey(const ValueKey('companion-frequency-daily')));
    await tester.pumpAndSettle();
    expect(
      CompanionSettings.fromJson(
        stores.settings.getJson(kCompanionSettingsKey),
      ).frequency,
      CompanionFrequency.daily,
    );
  });

  testWidgets('a crisis message shows the helplines though no answer came', (
    tester,
  ) async {
    final stores = withServer();
    stores.settings.setBool(kCompanionEnabledKey, value: true);
    await pumpWeft(
      tester,
      const CompanionChatScreen(),
      size: const Size(600, 1000),
      stores: stores,
    );
    expect(find.text('AI companion · not a person'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('companion-composer')),
      'I want to kill myself',
    );
    await tester.tap(find.byKey(const ValueKey('companion-send')));
    await tester.pump();
    expect(find.byKey(const ValueKey('companion-crisis-card')), findsOneWidget);
    // The request to the model fails in a test; the card stays.
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('companion-crisis-card')), findsOneWidget);
  });
}
