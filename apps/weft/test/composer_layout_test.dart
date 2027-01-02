import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/ai_reply_button.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/composer_shell.dart';
import 'package:weft/features/chat/send_network_chip.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// How much of the row the phone composer leaves to the field.
///
/// The network chip, attach, emoji, AI and send each took 48dp beside the
/// field, which left a 360dp phone 120dp of it and a hint that wrapped to four
/// lines. On a phone only attach and send stay outside.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pumpMerged(
    WidgetTester tester, {
    required Size size,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = WeftStores.inMemory();
    stores.settings.setBool(WeftSettings.aiComposerButton, value: true);
    await pumpWeft(
      tester,
      const ChatView(chatId: 'merged:anna'),
      size: size,
      variant: variant,
      stores: stores,
    );
  }

  Finder inField(Type type) =>
      find.descendant(of: find.byType(TextField), matching: find.byType(type));

  for (final variant in [
    weftGoldenBaseline,
    const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
    const WeftGoldenVariant(name: 'large_text', textScale: 2.0),
  ]) {
    testWidgets('a 360dp phone keeps 60% of the row, ${variant.name}', (
      tester,
    ) async {
      await pumpMerged(tester, size: const Size(360, 760), variant: variant);

      final field = tester.getSize(find.byType(TextField));
      expect(field.width, greaterThanOrEqualTo(360 * 0.6));

      // The chip and the AI button moved into the field, not away.
      expect(inField(SendNetworkChip), findsOneWidget);
      expect(inField(AiReplyButton), findsOneWidget);
      final chip = tester.getSize(find.byType(SendNetworkChip));
      expect(chip.width, greaterThanOrEqualTo(48));
      expect(chip.height, greaterThanOrEqualTo(48));

      // One line of hint, at any text size.
      final hint = tester.widget<TextField>(find.byType(TextField));
      expect(hint.decoration?.hintMaxLines, 1);
    });
  }

  testWidgets('the attach menu takes over emoji and stickers on a phone', (
    tester,
  ) async {
    await pumpMerged(tester, size: const Size(360, 760));
    final l10n = tester.element(find.byType(ChatView)).l10n;

    expect(find.byTooltip(l10n.composerPickerTooltip), findsNothing);
    await tester.tap(find.byTooltip(l10n.attachSheetTitle));
    await tester.pumpAndSettle();
    expect(find.text(l10n.composerPickerTooltip), findsOneWidget);
  });

  testWidgets('a tablet keeps every control beside the field', (tester) async {
    await pumpMerged(tester, size: const Size(1000, 760));

    expect(find.byType(SendNetworkChip), findsOneWidget);
    expect(inField(SendNetworkChip), findsNothing);
    expect(inField(AiReplyButton), findsNothing);
    expect(find.byType(AiReplyButton), findsOneWidget);
  });

  for (final design in WeftDesign.values) {
    testWidgets('Send and AI have names of their own, ${design.name}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final stores = WeftStores.inMemory();
      stores.settings
        ..setBool(WeftSettings.aiComposerButton, value: true)
        ..setString(WeftSettings.design, design.name);
      await pumpWeft(
        tester,
        const ChatView(chatId: 'merged:anna'),
        size: const Size(360, 760),
        stores: stores,
      );
      await tester.enterText(find.byType(TextField), 'On my way');
      await tester.pumpAndSettle();
      final l10n = tester.element(find.byType(ChatView)).l10n;

      for (final (button, name) in [
        (find.byType(ComposerSendButton), l10n.commonSend),
        (
          find.byKey(const ValueKey('ai-reply-button')),
          l10n.aiReplySetUpTooltip,
        ),
      ]) {
        // The node of the button itself, not of the page around it.
        expect(
          tester.getSemantics(
            find.descendant(
              of: button,
              matching: find.byType(IconButton),
              matchRoot: true,
            ),
          ),
          isSemantics(
            label: name,
            isButton: true,
            hasTapAction: true,
            isEnabled: true,
          ),
        );
      }
      semantics.dispose();
    });
  }
}
