import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/sign_in_bot_chat.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft_design/weft_design.dart';

import 'support/shown_secret.dart';

/// Passwords, codes and QR pictures stay in what was written with a
/// messenger's sign-in bot, so its whole chat is kept out of screenshots.
void main() {
  late DemoChatRepository repository;
  late String chatId;
  late String roomId;
  setUp(() async {
    repository = DemoChatRepository();
    final chat = (await repository.watchChats().first).firstWhere(
      (chat) => chat.isMerged,
    );
    chatId = chat.id;
    roomId = chat.sources.last.roomId;
  });

  Future<void> pump(
    WidgetTester tester, {
    required bool bot,
    bool preview = false,
  }) => tester.pumpWidget(
    ProviderScope(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repository),
        signInBotRoomProvider.overrideWithValue((id) => bot && id == roomId),
      ],
      child: MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: ChatView(chatId: chatId, preview: preview),
      ),
    ),
  );

  for (final preview in [false, true]) {
    testWidgets('the chat with a sign-in bot is a secret, preview: $preview', (
      tester,
    ) async {
      await pump(tester, bot: true, preview: preview);
      await tester.pumpAndSettle();
      expect(shownSecret, findsOneWidget);
    });
  }

  testWidgets('any other chat is not', (tester) async {
    await pump(tester, bot: false);
    await tester.pumpAndSettle();
    expect(find.byType(ChatView), findsOneWidget);
    expect(shownSecret, findsNothing);
  });
}
