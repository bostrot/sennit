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
    Set<ChatNetwork> connected = const {},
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
    final networks = ProviderScope.containerOf(
      tester.element(find.byType(EmptyChatList)),
    ).read(connectedNetworksProvider.notifier);
    for (final network in connected) {
      networks.mark(network, connected: true);
    }
    await tester.pump();
  }

  testWidgets('a messenger just connected: its chats are coming', (
    tester,
  ) async {
    await pump(tester, chats: const [], connected: {ChatNetwork.whatsapp});
    expect(find.text('Your WhatsApp chats are on their way'), findsOneWidget);
    expect(find.text(en.inboxNoChatsTitle), findsNothing);
    expect(find.text(en.tourBridgesAction), findsNothing);
    expect(find.text(en.commonBridges), findsOneWidget);

    await pump(
      tester,
      chats: const [],
      connected: {ChatNetwork.whatsapp, ChatNetwork.signal},
    );
    expect(find.text('Your chats are on their way'), findsOneWidget);
  });

  testWidgets('a new SimpleX profile has none to wait for', (tester) async {
    await pump(tester, chats: const [], connected: {ChatNetwork.simplex});
    expect(find.text(en.inboxNoChatsTitle), findsOneWidget);
  });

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
