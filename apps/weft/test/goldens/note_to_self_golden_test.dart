import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/new_chat_sheet.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/note_to_self_repository.dart';

/// The note to self where it is started and where it is written: the row in
/// New chat, and the chat with its note, its name and nothing to call.
void main() {
  setUpAll(loadGoldenFonts);

  for (final (name, screen, mode, variant) in const [
    (
      'new_chat_light',
      NewChatScreen(),
      WeftThemeMode.light,
      weftGoldenBaseline,
    ),
    ('new_chat_dark', NewChatScreen(), WeftThemeMode.dark, weftGoldenBaseline),
    (
      'new_chat_rtl',
      NewChatScreen(),
      WeftThemeMode.light,
      WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
    ),
    (
      'chat_light',
      ChatView(chatId: noteRoom),
      WeftThemeMode.light,
      weftGoldenBaseline,
    ),
  ]) {
    testWidgets(name, (tester) async {
      await pumpWeft(
        tester,
        screen,
        size: const Size(412, 560),
        mode: mode,
        variant: variant,
        repository: NoteRepository(
          messages: [
            note(r'$1', 'Buy milk and bread'),
            note(r'$2', 'https://example.org/recipe'),
          ],
        ),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('note_to_self_$name.png'),
      );
    });
  }
}
