import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/chat/chat_composer.dart';
import 'package:weft_design/weft_design.dart';

/// A soft keyboard starts a sentence with a capital only where the field asks
/// for it, and Flutter's default is not to ask. Where people write prose the
/// field has to; whether the keyboard then does it stays the phone's setting.
void main() {
  testWidgets('the composer asks the keyboard to capitalise sentences', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: ChatComposer(
            controller: controller,
            focusNode: focus,
            onSend: () {},
            onPaste: () {},
            sendOnEnter: false,
          ),
        ),
      ),
    );
    await tester.showKeyboard(find.byType(TextField));

    // What actually reaches the platform keyboard.
    final config = tester.testTextInput.setClientArgs!;
    expect(config['textCapitalization'], 'TextCapitalization.sentences');
    // The rest of the keyboard's behaviour is left as it was.
    expect(config['autocorrect'], true);
    expect(config['enableSuggestions'], true);
  });

  // The other prose fields sit behind screens and dialogs of their own, so
  // they are checked where they are declared: file and controller.
  const fields = {
    'lib/app/outgoing_card.dart': ['_text'],
    'lib/features/chat/attachment_preview_sheet.dart': ['_caption'],
    'lib/features/inbox/new_chat_sheet.dart': ['name'],
    'lib/features/schedule/scheduled_screen.dart': ['_controller'],
    'lib/features/settings/ai_prompt_screen.dart': ['_text'],
    'lib/features/settings/auto_reply_screen.dart': ['_name', '_prompt'],
    'lib/features/settings/main_screen_settings_screen.dart': ['_title'],
    'lib/features/settings/occasions_screen.dart': ['_text'],
    'lib/features/settings/quick_messages_screen.dart': ['_title', '_prompt'],
    'lib/features/share/share_target_sheet.dart': ['caption'],
    'lib/features/status/status_viewer.dart': ['_reply'],
    'lib/features/stickers/stickers_screen.dart': ['_name'],
  };

  for (final MapEntry(key: path, value: controllers) in fields.entries) {
    test('prose fields in $path capitalise sentences', () {
      final source = File(path).readAsStringSync();
      for (final controller in controllers) {
        expect(
          source,
          matches(
            RegExp(
              'controller: $controller,\\s+'
              'textCapitalization: TextCapitalization\\.sentences,',
            ),
          ),
          reason: controller,
        );
      }
    });
  }
}
