import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/inbox/empty_chat_list.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// An account without chats is shown the way to its first ones; only one that
/// has some is told about a filter.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  Future<void> pump(
    WidgetTester tester, {
    required List<Chat> chats,
    bool catchingUp = false,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
          chatsProvider.overrideWith((ref) => Stream.value(chats)),
          catchingUpProvider.overrideWith((ref) => Stream.value(catchingUp)),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const Scaffold(body: EmptyChatList(filtered: Text('filtered'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('no chats: connect a messenger', (tester) async {
    await pump(tester, chats: const []);
    expect(find.text(en.inboxNoChatsTitle), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, en.tourBridgesAction),
      findsOneWidget,
    );
    expect(find.text('filtered'), findsNothing);
  });

  testWidgets('nothing is said to be missing before the first sync', (
    tester,
  ) async {
    await pump(tester, chats: const [], catchingUp: true);
    expect(find.text(en.inboxNoChatsTitle), findsNothing);
    expect(find.text(en.inboxCatchingUp), findsOneWidget);
  });

  testWidgets('chats behind a filter: as before', (tester) async {
    final chats = await DemoChatRepository().watchChats().first;
    await pump(tester, chats: chats);
    expect(find.text('filtered'), findsOneWidget);
  });
}
