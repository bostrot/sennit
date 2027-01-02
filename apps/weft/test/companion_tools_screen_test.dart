import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_tools_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/testing.dart';
import 'package:weft_mcp/weft_mcp.dart';

import 'support/companion_fixtures.dart';
import 'support/companion_tools_fixtures.dart';
import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

/// What a tap does: the switches, the mode, a server, and the cards.
void main() {
  CompanionToolSettings saved(WeftStores stores) =>
      readCompanionToolSettings(stores.settings);

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  bool switchedOn(WidgetTester tester, String key) =>
      tester.widget<SwitchListTile>(find.byKey(ValueKey(key))).value;

  Future<void> settings(
    WidgetTester tester,
    WeftStores stores, {
    FakeLlmClient? ai,
    FakeMcpServer? server,
  }) {
    showAdvanced(stores);
    return pumpWeft(
      tester,
      const CompanionScreen(),
      size: const Size(620, 3200),
      stores: stores,
      companionAi: ai ?? FakeLlmClient(),
      companionServer: server,
    );
  }

  testWidgets('everything is off, and the subtitle says what the switch is', (
    tester,
  ) async {
    final stores = toolsStores(const CompanionToolSettings());
    await settings(tester, stores);
    expect(switchedOn(tester, 'companion-tools-read'), isFalse);
    expect(switchedOn(tester, 'companion-tools-write'), isFalse);
    expect(find.textContaining('Off until you turn it on'), findsNothing);
    expect(
      find.text('On. Your conversation is kept if you turn it off.'),
      findsOneWidget,
    );
    expect(find.textContaining('it looks up'), findsNothing);
  });

  testWidgets('the privacy line says what each switch changes, and a model '
      'without tools is named', (tester) async {
    final stores = toolsStores(const CompanionToolSettings());
    await settings(
      tester,
      stores,
      // Answers in words when told to use a tool.
      ai: FakeLlmClient.answering('I cannot do that.'),
    );
    await tap(tester, 'companion-tools-read');
    expect(saved(stores).read, isTrue);
    expect(saved(stores).write, isFalse);
    expect(find.textContaining('can’t use tools'), findsOneWidget);
    // Nothing is read, so nothing is said to be.
    expect(find.textContaining('it looks up'), findsNothing);

    // The user picked another model.
    await tester.pumpWidget(const SizedBox());
    await settings(
      tester,
      stores,
      ai: FakeLlmClient(
        replies: [
          FakeLlmReply.tools([toolCall('check')]),
        ],
      ),
    );
    await tap(tester, 'companion-tools-check');
    expect(find.textContaining('can’t use tools'), findsNothing);
    // Said without a tap; the whole of it unfolds.
    expect(find.textContaining('it looks up'), findsOneWidget);
    await tester.tap(find.textContaining('it looks up'));
    await tester.pumpAndSettle();
    expect(find.textContaining('saved only on this device'), findsOneWidget);
    expect(find.textContaining('people you see on their cards'), findsNothing);
    await tap(tester, 'companion-tools-write');
    expect(
      find.textContaining('people you see on their cards'),
      findsOneWidget,
    );
  });

  testWidgets('Yolo needs a yes to its warning', (tester) async {
    final stores = toolsStores(const CompanionToolSettings(read: true));
    await settings(tester, stores);
    await tap(tester, 'companion-mode-yolo');
    expect(find.text('Never ask again?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(saved(stores).mode, CompanionToolMode.manual);

    await tap(tester, 'companion-mode-yolo');
    await tap(tester, 'companion-yolo-confirm');
    expect(saved(stores).mode, CompanionToolMode.yolo);
  });

  testWidgets('a server is added with every tool off, and removed with its '
      'token', (tester) async {
    final server = FakeMcpServer(
      token: 'right',
      tools: [FakeMcpServer.tool('find_book', description: 'Finds a book.')],
    );
    final stores = toolsStores(const CompanionToolSettings());
    final keychain = fakeKeychain();
    await settings(tester, stores, server: server);
    await tap(tester, 'companion-server-add');

    Future<void> type(String key, String text) async {
      await tester.enterText(find.byKey(ValueKey(key)), text);
      await tester.pumpAndSettle();
    }

    bool canConnect() =>
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('companion-server-connect')),
            )
            .onPressed !=
        null;

    await type('companion-server-url', 'http://books.example.com/mcp');
    expect(canConnect(), isFalse);
    expect(find.textContaining('only works for addresses'), findsOneWidget);
    await type('companion-server-url', 'http://192.168.1.20/mcp');
    expect(find.textContaining('not encrypted'), findsOneWidget);
    await type('companion-server-url', 'https://books.example.com/mcp');
    expect(find.textContaining('not encrypted'), findsNothing);

    await type('companion-server-name', 'Library');
    await type('companion-server-token', 'wrong');
    await tap(tester, 'companion-server-connect');
    expect(find.textContaining('refused access'), findsOneWidget);
    expect(saved(stores).servers, isEmpty);
    expect(keychain, isEmpty);

    await type('companion-server-token', 'right');
    await tap(tester, 'companion-server-connect');
    expect(find.textContaining('1 tool found'), findsOneWidget);
    final added = saved(stores).servers.single;
    expect(added.name, 'Library');
    expect(added.tools.single.on, isFalse);
    expect('${stores.settings.all()}', isNot(contains('right')));
    expect(keychain.values.single, contains('right'));

    await tap(tester, 'companion-tool-find_book');
    expect(saved(stores).servers.single.tools.single.on, isTrue);
    expect(saved(stores).servers.single.tools.single.allowed, isFalse);
    await tap(tester, 'companion-tool-allow-find_book');
    expect(saved(stores).servers.single.tools.single.allowed, isTrue);

    // Another address is another server.
    await type('companion-server-url', 'https://other.example.com/mcp');
    await tap(tester, 'companion-server-connect');
    expect(saved(stores).servers.single.tools.single.on, isFalse);

    await tap(tester, 'companion-server-remove');
    await tap(tester, 'companion-server-remove-confirm');
    expect(saved(stores).servers, isEmpty);
    expect(keychain, isEmpty);
    expect(find.byKey(const ValueKey('companion-server-add')), findsOneWidget);
  });

  Future<ToolsRepository> chat(
    WidgetTester tester,
    WeftStores stores,
    List<FakeLlmReply> replies, {
    List<Chat>? chats,
    FakeMcpServer? server,
  }) async {
    final repository = ToolsRepository(
      chats ?? [toolsChat('!anna', 'Anna Berg', handle: '+49 170 0000001')],
    );
    await pumpWeft(
      tester,
      const CompanionChatScreen(),
      size: const Size(600, 1000),
      stores: stores,
      repository: repository,
      companionAi: FakeLlmClient(replies: replies),
      companionServer: server,
    );
    return repository;
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.enterText(CompanionScene.field, text);
    await tester.tap(CompanionScene.send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Finder keyed(String start) => find.byWidgetPredicate(
    (w) => switch (w.key) {
      ValueKey<String>(:final value) => value.startsWith(start),
      _ => false,
    },
  );

  FakeLlmReply send(String body) => FakeLlmReply.tools([
    toolCall('send_message', '{"chat_id":"!anna","body":"$body"}'),
  ]);

  testWidgets('a card shows it all; edited, then sent by a tap', (
    tester,
  ) async {
    final stores = toolsStores(const CompanionToolSettings(write: true));
    final repository = await chat(
      tester,
      stores,
      [send('See you at seven'), const FakeLlmReply.text('Ready to send.')],
      chats: [
        toolsChat('!anna', 'Anna Berg', handle: '+49 170 0000001'),
        toolsChat('!anna2', 'Anna Berg'),
      ],
    );
    await say(tester, 'Tell Anna');
    await tester.pumpAndSettle();
    expect(find.text('Message to Anna Berg'), findsOneWidget);
    expect(find.text('See you at seven'), findsOneWidget);
    expect(find.textContaining('WhatsApp'), findsOneWidget);
    expect(
      find.textContaining('Another chat has the same name'),
      findsOneWidget,
    );
    expect(find.textContaining('+49 170 0000001'), findsOneWidget);
    expect(repository.sent, isEmpty);

    await tester.tap(keyed('companion-card-edit-'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('companion-card-text')),
      'See you at eight',
    );
    await tester.tap(find.byKey(const ValueKey('companion-card-save')));
    await tester.pumpAndSettle();
    expect(repository.sent, isEmpty);

    await tester.tap(keyed('companion-card-send-'));
    await tester.pumpAndSettle();
    expect(repository.sent.single.body, 'See you at eight');
    expect(find.textContaining('Sent at'), findsOneWidget);
    expect(keyed('companion-card-send-'), findsNothing);
  });

  testWidgets('the mode shows above the field, and changes there', (
    tester,
  ) async {
    final stores = toolsStores(const CompanionToolSettings(write: true));
    final repository = await chat(tester, stores, [
      send('Hello'),
      const FakeLlmReply.text('Sent.'),
    ]);
    expect(find.text('Ask every time'), findsOneWidget);
    await tap(tester, 'companion-mode-chip');
    await tap(tester, 'companion-mode-yolo');
    await tap(tester, 'companion-yolo-confirm');
    expect(find.text('Yolo'), findsOneWidget);

    await say(tester, 'Say hello to Anna');
    await tester.pumpAndSettle();
    expect(repository.sent.single.body, 'Hello');
    expect(find.textContaining('Sent without asking at'), findsOneWidget);
  });

  testWidgets('a call waits for its answer, and Stop ends it', (tester) async {
    final stores = toolsStores(const CompanionToolSettings(read: true));
    await chat(tester, stores, [
      FakeLlmReply.tools([toolCall('get_chat', '{"chat_id":"!anna"}')]),
    ]);
    await say(tester, 'What did Anna write?');
    expect(find.text('May Robin use Chat history?'), findsOneWidget);
    // The chat by its name, not only by its id.
    expect(find.text('Chat: Anna Berg'), findsOneWidget);
    expect(find.byKey(const ValueKey('companion-ask-always')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('companion-stop')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('companion-question')), findsNothing);
    expect(find.text('Stopped.'), findsOneWidget);
  });

  testWidgets('an allowed tool asks again after reading, and says why', (
    tester,
  ) async {
    final server = FakeMcpServer(tools: [FakeMcpServer.tool('find_book')]);
    final listed = const CompanionToolServer(
      id: 's1',
      name: 'City library',
      host: 'library.example.com',
    ).listing([McpRemoteTool.fromJson(server.tools.single)!]);
    final stores = toolsStores(
      CompanionToolSettings(
        mode: CompanionToolMode.askActions,
        read: true,
        servers: [
          listed.withTool(
            listed.tools.single.copyWith(on: true, allowed: true),
          ),
        ],
      ),
    );
    await const CompanionServerSecret(
      url: 'https://library.example.com/mcp',
    ).write(stores.secrets, 's1');
    await chat(tester, stores, [
      FakeLlmReply.tools([toolCall('get_chat', '{"chat_id":"!anna"}')]),
      FakeLlmReply.tools([toolCall('x1_find_book', '{"q":"Tea for Anna"}')]),
      const FakeLlmReply.text('Found it.'),
    ], server: server);
    await say(tester, 'Find the book Anna wants');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const ValueKey('companion-ask-data')), findsOneWidget);
    expect(find.textContaining('has read some of your data'), findsOneWidget);
    expect(find.textContaining('City library'), findsWidgets);
    expect(find.textContaining('Tea for Anna'), findsOneWidget);
    expect(find.byKey(const ValueKey('companion-ask-always')), findsNothing);
    expect(server.calls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('companion-ask-once')));
    await tester.pumpAndSettle();
    expect(server.calls, hasLength(1));
    expect(find.byKey(const ValueKey('companion-question')), findsNothing);
  });

  testWidgets('without tools there is no mode, and the notice says what is '
      'true', (tester) async {
    final stores = toolsStores(const CompanionToolSettings());
    await chat(tester, stores, []);
    expect(find.byKey(const ValueKey('companion-mode-chip')), findsNothing);
    expect(find.textContaining('receives your messages'), findsOneWidget);
    expect(find.textContaining('is sent to this AI too'), findsNothing);
  });
}
