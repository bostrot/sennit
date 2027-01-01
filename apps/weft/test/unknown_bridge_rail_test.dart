import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

/// The demo inbox with a Kleinanzeigen chat and a chat on a bridge Sennit has
/// no network for.
class BridgedDemoRepository extends DemoChatRepository {
  static const fancy = BridgeIdentity(id: 'fancynewapp', name: 'Fancy Chat');

  static final extra = [
    Chat(
      id: '!ka:example.org',
      title: 'Sofa, kaum benutzt',
      sources: const [
        ChatSource(
          roomId: '!ka:example.org',
          network: ChatNetwork.kleinanzeigen,
          unread: 1,
        ),
      ],
      unreadCount: 1,
      activityAt: DemoChatRepository.fixtureNow,
    ),
    Chat(
      id: '!fancy:example.org',
      title: 'Fancy friend',
      sources: const [
        ChatSource(
          roomId: '!fancy:example.org',
          network: ChatNetwork.unknown,
          bridge: fancy,
          unread: 2,
        ),
      ],
      unreadCount: 2,
      activityAt: DemoChatRepository.fixtureNow,
    ),
  ];

  @override
  List<ChatNetwork> get availableNetworks => [
    ...super.availableNetworks,
    ChatNetwork.kleinanzeigen,
  ];

  @override
  Stream<List<Chat>> watchChats() =>
      super.watchChats().map((chats) => [...chats, ...extra]);
}

void main() {
  setUpAll(loadGoldenFonts);

  testWidgets('a bridge Sennit has no network for gets its own rail entry', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      repository: BridgedDemoRepository(),
      stores: WeftStores.inMemory(),
    );

    final rail = find.byType(NetworkRail);
    final entry = find.descendant(
      of: rail,
      matching: find.byTooltip('Fancy Chat'),
    );
    expect(entry, findsOneWidget, reason: 'named by the bridge itself');
    expect(
      find.descendant(of: rail, matching: find.byTooltip('Kleinanzeigen')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: rail, matching: find.byTooltip('Unknown')),
      findsNothing,
    );

    // Its chats are behind it, and only its chats.
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('Fancy friend'), findsWidgets);
    expect(find.text('Sofa, kaum benutzt'), findsNothing);
  });

  testWidgets('a network signed in to with no chats yet is in the rail', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      repository: BridgedDemoRepository(),
      stores: WeftStores.inMemory(),
    );
    final rail = find.byType(NetworkRail);
    final x = find.descendant(of: rail, matching: find.byTooltip('X'));
    expect(x, findsNothing, reason: 'no chats and no sign-in');

    final container = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    container
        .read(connectedNetworksProvider.notifier)
        .mark(ChatNetwork.twitter, connected: true);
    await tester.pumpAndSettle();
    expect(x, findsOneWidget);
    final networks = container.read(availableNetworksProvider);
    expect(
      networks.indexWhere((n) => n.network == ChatNetwork.twitter),
      lessThan(
        networks.indexWhere((n) => n.network == ChatNetwork.kleinanzeigen),
      ),
      reason: 'in the same order as the networks with chats',
    );

    container
        .read(connectedNetworksProvider.notifier)
        .mark(ChatNetwork.twitter, connected: false);
    await tester.pumpAndSettle();
    expect(x, findsNothing, reason: 'signed out again');
  });

  testWidgets('the Kleinanzeigen chip draws its mark, not a lettermark', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: const NetworkGlyph(network: ChatNetwork.kleinanzeigen),
      ),
    );
    expect(find.text('Ka'), findsNothing);
    expect(find.bySemanticsLabel('Kleinanzeigen'), findsOneWidget);
  });

  testWidgets('the Steam chip draws its glyph and says its name', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: const NetworkGlyph(network: ChatNetwork.steam),
      ),
    );
    expect(find.byIcon(Icons.hub_rounded), findsNothing);
    expect(find.text('St'), findsNothing);
    expect(find.bySemanticsLabel('Steam'), findsOneWidget);
  });

  testWidgets('a bridge with no picture shows the generic bridge glyph', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: const NetworkGlyph(
          network: ChatNetwork.unknown,
          bridge: BridgedDemoRepository.fancy,
        ),
      ),
    );
    expect(find.byIcon(Icons.hub_rounded), findsOneWidget);
    expect(find.text('?'), findsNothing);
    expect(find.bySemanticsLabel('Fancy Chat'), findsOneWidget);
  });
}
