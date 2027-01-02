import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_tools_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/features/settings/companion_server_screen.dart';
import 'package:weft/features/settings/companion_tools_section.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/testing.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../support/companion_fixtures.dart';
import '../support/companion_tools_fixtures.dart';
import '../support/golden_harness.dart';
import '../support/settings_pages.dart';

/// Goldens for the companion's tools: the settings, a server, the mode and
/// its warning, and the cards in the chat. Everybody in them is invented.
void main() {
  setUpAll(loadGoldenFonts);

  final start = DateTime.utc(2026, 12, 18, 17, 5);
  const server = CompanionToolServer(
    id: 's1',
    name: 'City library',
    host: 'library.example.com',
    tools: [
      CompanionServerTool(
        name: 'find_book',
        title: 'Find a book',
        description: 'Searches the catalogue by title or author.',
        readOnlyHint: true,
        fingerprint: 'a',
        on: true,
        allowed: true,
      ),
      CompanionServerTool(
        name: 'renew_loan',
        title: 'Renew a loan',
        description: 'Extends the loan of a book by four weeks.',
        fingerprint: 'b',
        on: true,
        changed: true,
      ),
      CompanionServerTool(
        name: 'reserve_book',
        title: 'Reserve a book',
        description: 'Puts a book on hold at a branch.',
        fingerprint: 'c',
      ),
    ],
  );

  CompanionMessage line(
    int minutes,
    String text, {
    bool ai = false,
    bool fromSennit = false,
  }) => CompanionMessage(
    id: 'm$minutes',
    fromCompanion: ai,
    text: text,
    at: start.add(Duration(minutes: minutes)),
    fromSennit: fromSennit,
  );

  CompanionMessage card(
    int minutes,
    String text, {
    required String chat,
    required String title,
    required ChatNetwork network,
    CompanionCardStatus status = CompanionCardStatus.pending,
    bool auto = false,
  }) => CompanionMessage(
    id: 'm$minutes',
    fromCompanion: true,
    text: text,
    at: start.add(Duration(minutes: minutes)),
    kind: CompanionMessageKind.sendCard,
    card: CompanionSendCard(
      chatId: chat,
      roomId: chat,
      network: network.id,
      title: title,
      status: status,
      auto: auto,
      doneAt: status == CompanionCardStatus.sent
          ? start.add(Duration(minutes: minutes))
          : null,
    ),
  );

  WeftStores stores(
    CompanionToolSettings tools, {
    List<CompanionMessage> conversation = const [],
  }) {
    final stores = toolsStores(tools);
    showAdvanced(stores);
    stores.settings
      ..setJson(
        kCompanionSettingsKey,
        const CompanionSettings(name: 'Robin').toJson(),
      )
      ..setJson(kCompanionConversationKey, {
        'messages': [for (final m in conversation) m.toJson()],
      })
      ..setJson(kCompanionOpenCardsKey, {
        'ids': [
          for (final m in conversation)
            if (m.card != null) m.id,
        ],
      })
      ..setInt(
        kCompanionReadKey,
        start.add(const Duration(days: 1)).millisecondsSinceEpoch,
      );
    return stores;
  }

  final people = ToolsRepository([
    toolsChat('!mia', 'Mia Lindgren'),
    toolsChat('!choir', 'Choir', network: ChatNetwork.signal),
  ]);

  for (final (mode, suffix) in const [
    (WeftThemeMode.dark, 'dark'),
    (WeftThemeMode.light, 'light'),
  ]) {
    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('companion_tools_${name}_$suffix.png'),
    );

    testWidgets('the settings, $suffix', (tester) async {
      await pumpWeft(
        tester,
        Scaffold(
          body: ListView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: const [CompanionToolsSection(name: 'Robin')],
          ),
        ),
        size: const Size(560, 1010),
        mode: mode,
        stores: stores(
          const CompanionToolSettings(
            read: true,
            write: true,
            mode: CompanionToolMode.trusted,
            trustedChats: {
              '!mia': {'!mia'},
            },
            servers: [server],
          ),
        ),
        repository: people,
      );
      await shot('settings');
    });

    testWidgets('adding a server, $suffix', (tester) async {
      await pumpWeft(
        tester,
        const CompanionServerScreen(),
        size: const Size(560, 460),
        mode: mode,
        stores: stores(const CompanionToolSettings()),
      );
      Future<void> type(String key, String text) =>
          tester.enterText(find.byKey(ValueKey(key)), text);
      await type('companion-server-name', 'Home');
      await type('companion-server-token', 'invented');
      await type('companion-server-url', 'http://192.168.1.20:8123/mcp');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await shot('add_server');
    });

    testWidgets('a server and its tools, $suffix', (tester) async {
      final store = stores(const CompanionToolSettings(servers: [server]));
      await const CompanionServerSecret(
        url: 'https://library.example.com/mcp',
        token: 'invented',
      ).write(store.secrets, 's1');
      await pumpWeft(
        tester,
        const CompanionServerScreen(serverId: 's1'),
        size: const Size(560, 930),
        mode: mode,
        stores: store,
      );
      await shot('server');
    });

    testWidgets('a card to send, and one sent without asking, $suffix', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const CompanionChatScreen(),
        size: const Size(480, 1000),
        mode: mode,
        stores: stores(
          const CompanionToolSettings(
            read: true,
            write: true,
            mode: CompanionToolMode.trusted,
          ),
          conversation: [
            line(1, 'Tell Mia I will bring the cake on Sunday.'),
            card(
              2,
              'Hi Mia, I’ll bring the cake on Sunday. See you at three!',
              chat: '!mia',
              title: 'Mia Lindgren',
              network: ChatNetwork.whatsapp,
              status: CompanionCardStatus.sent,
              auto: true,
            ),
            line(3, 'Done, Mia knows about the cake.', ai: true),
            line(4, 'And ask the choir who has the sheet music.'),
            card(
              5,
              'Hello everyone, who has the sheet music for the Christmas '
              'concert? I would like to copy it before Thursday.',
              chat: '!choir',
              title: 'Choir',
              network: ChatNetwork.signal,
            ),
            line(6, 'It is ready. Have a look and tap Send.', ai: true),
          ],
        ),
        repository: people,
      );
      await shot('cards');
    });

    for (final design in WeftDesign.values) {
      if (design == WeftDesign.current) continue;
      testWidgets('the whole settings page, ${design.id}, $suffix', (
        tester,
      ) async {
        await pumpWeft(
          tester,
          const CompanionScreen(),
          size: const Size(480, 2560),
          mode: mode,
          design: design,
          stores: stores(
            const CompanionToolSettings(
              read: true,
              write: true,
              mode: CompanionToolMode.trusted,
              trustedChats: {
                '!mia': {'!mia'},
              },
              servers: [server],
            ),
          ),
          repository: people,
        );
        await shot('settings_${design.id}');
      });
    }

    for (final (image, read) in [('question', false), ('ask_again', true)]) {
      testWidgets('a tool that asks, $image, $suffix', (tester) async {
        final fake = FakeMcpServer(
          tools: [
            {
              ...FakeMcpServer.tool(
                'find_book',
                description: 'Searches the catalogue.',
              ),
              'title': 'Find a book',
            },
          ],
        );
        final listed = const CompanionToolServer(
          id: 's1',
          name: 'City library',
          host: 'library.example.com',
        ).listing([McpRemoteTool.fromJson(fake.tools.single)!]);
        final store = stores(
          CompanionToolSettings(
            mode: CompanionToolMode.askActions,
            servers: [
              listed.withTool(
                listed.tools.single.copyWith(on: true, allowed: read),
              ),
            ],
          ),
          conversation: [
            if (read) ...[
              line(-3, 'Which book does Mia want?'),
              line(
                -2,
                'She wrote that she would love The Winter Garden.',
                ai: true,
                fromSennit: true,
              ),
            ],
          ],
        );
        await const CompanionServerSecret(
          url: 'https://library.example.com/mcp',
        ).write(store.secrets, 's1');
        await pumpWeft(
          tester,
          const CompanionChatScreen(),
          size: const Size(480, 720),
          mode: mode,
          stores: store,
          repository: people,
          companionServer: fake,
          companionAi: FakeLlmClient(
            replies: [
              FakeLlmReply.tools([
                toolCall('x1_find_book', '{"q": "The Winter Garden"}'),
              ]),
            ],
          ),
        );
        await tester.enterText(
          CompanionScene.field,
          'Does the library have The Winter Garden?',
        );
        // The message says when it was written.
        await withClock(
          Clock.fixed(start),
          () => tester.tap(CompanionScene.send),
        );
        FocusManager.instance.primaryFocus?.unfocus();
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          find.byKey(const ValueKey('companion-question')),
          findsOneWidget,
        );
        await shot(image);
        await tester.tap(find.byKey(const ValueKey('companion-stop')));
        await tester.pumpAndSettle();
      });
    }

    testWidgets('picking the mode, and the warning before Yolo, $suffix', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const CompanionChatScreen(),
        size: const Size(480, 860),
        mode: mode,
        stores: stores(
          const CompanionToolSettings(read: true, write: true),
          conversation: [
            line(1, 'Can you look at my chats now?'),
            line(2, 'Yes. I ask you before every step.', ai: true),
          ],
        ),
        repository: people,
      );
      await tester.tap(find.byKey(const ValueKey('companion-mode-chip')));
      await tester.pumpAndSettle();
      await shot('mode');
      await tester.tap(find.byKey(const ValueKey('companion-mode-yolo')));
      await tester.pumpAndSettle();
      await shot('yolo');
    });
  }

  testWidgets('the settings in Arabic', (tester) async {
    await pumpWeft(
      tester,
      Scaffold(
        body: ListView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: const [CompanionToolsSection(name: 'Robin')],
        ),
      ),
      size: const Size(412, 950),
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      stores: stores(
        const CompanionToolSettings(read: true, write: true, servers: [server]),
      ),
      repository: people,
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('companion_tools_settings_rtl_dark.png'),
    );
  });
}
