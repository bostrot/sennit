/// The messages a to-do came from: kept on the entry, found by the agent,
/// merged when it is asked for again, and opened by a tap on the list.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_opener.dart';
import 'package:weft/app/home_assistant_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/ai/auto_reply_service.dart'
    show AutoReplyEndpoint;
import 'package:weft/services/todo/todo_agent.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_sources.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const room = '!anna:example.org';
  const chat = Chat(
    id: room,
    title: 'Anna',
    sources: [ChatSource(roomId: room, network: ChatNetwork.signal)],
  );

  var minute = 0;
  WeftMessage msg(
    String body, {
    String? id,
    bool own = false,
    String roomId = room,
    ChatNetwork network = ChatNetwork.signal,
  }) {
    minute++;
    return WeftMessage(
      eventId: id ?? '\$m$minute',
      roomId: roomId,
      network: network,
      senderId: own ? '@me:example.org' : '@signal_anna:example.org',
      senderName: own ? 'Me' : 'Anna',
      timestamp: DateTime.utc(2026, 12, 22, 10, minute),
      kind: MessageKind.text,
      isOwn: own,
      body: body,
    );
  }

  TodoSource src(String event, int minute, {String roomId = room}) =>
      TodoSource(
        roomId: roomId,
        eventId: event,
        at: DateTime.utc(2026, 12, 22, 10, minute).toLocal(),
      );

  group('TodoItem sources', () {
    test('round-trip through JSON, oldest first', () {
      final item = TodoItem(
        id: 'a',
        title: 'Send the photos',
        createdAt: DateTime(2026, 12, 22),
        chatId: room,
        fromAi: true,
        sources: [src(r'$1', 1), src(r'$2', 5)],
      );
      final back = TodoItem.fromJson(item.toJson())!;
      expect(back.sources, [src(r'$1', 1), src(r'$2', 5)]);
      expect(back.latestSource!.eventId, r'$2');
      expect(back.sources.first.at, src(r'$1', 1).at);
    });

    test('a row from before sources opens its chat, a typed one nothing', () {
      final legacy = TodoItem.fromJson({
        'id': 'b',
        'title': 'Call Anna',
        'created': '2026-12-01T10:00:00Z',
        'chat': room,
        'ai': true,
      })!;
      expect(legacy.sources, isEmpty);
      expect(legacy.latestSource, isNull);
      expect(legacy.hasOrigin, isTrue);

      final typed = TodoItem(
        id: 'c',
        title: 'Milk',
        createdAt: DateTime(2026, 12, 22),
      );
      expect(typed.hasOrigin, isFalse);
      expect(typed.toJson().containsKey('sources'), isFalse);
    });

    test('a broken source is dropped, not the entry', () {
      final item = TodoItem.fromJson({
        'id': 'd',
        'title': 'Bring the cable',
        'created': '2026-12-01T10:00:00Z',
        'sources': [
          {'room': room},
          'nonsense',
          {'room': room, 'event': r'$ok', 'at': '2026-12-01T10:00:00Z'},
        ],
      })!;
      expect(item.sources.single.eventId, r'$ok');
    });

    test('edits and new ids keep the sources', () {
      final item = TodoItem(
        id: 'a',
        title: 'Send the photos',
        createdAt: DateTime(2026, 12, 22),
        sources: [src(r'$1', 1)],
      );
      expect(item.copyWith(done: true).sources, item.sources);
      expect(item.withId('z').sources, item.sources);
    });

    test('merging keeps each message once and only the newest few', () {
      final merged = mergeTodoSources(
        [src(r'$3', 3), src(r'$1', 1)],
        [src(r'$1', 1), src(r'$2', 2)],
      );
      expect(merged.map((s) => s.eventId), [r'$1', r'$2', r'$3']);

      final many = mergeTodoSources(const [], [
        for (var i = 0; i < kTodoMaxSources + 3; i++) src('\$$i', i),
      ]);
      expect(many, hasLength(kTodoMaxSources));
      expect(many.last.eventId, '\$${kTodoMaxSources + 2}');
    });
  });

  group('todoSourcesFor', () {
    test('finds the message that asked, not the small talk around it', () {
      final ask = msg('Kannst du morgen die Fotos von Samstag schicken?');
      final reviewed = [
        msg('Hey!'),
        ask,
        msg('Klar, mache ich', own: true),
        msg('Wie war dein Tag?'),
      ];
      final sources = todoSourcesFor(
        'Fotos von Samstag an Anna schicken',
        reviewed,
      );
      expect(sources.single.eventId, ask.eventId);
      expect(sources.single.roomId, room);
    });

    test('several matching messages, oldest first', () {
      final first = msg('Could you bring the long cable?');
      final again = msg('Don’t forget the cable please');
      final sources = todoSourcesFor('Bring the long cable', [
        first,
        msg('See you'),
        again,
      ]);
      expect(sources.map((s) => s.eventId), [first.eventId, again.eventId]);
    });

    test('words in Chinese match by character pairs', () {
      final ask = msg('你能帮我买牛奶吗？');
      final sources = todoSourcesFor('买牛奶', [ask, msg('好的')]);
      expect(sources.single.eventId, ask.eventId);
    });

    test('without a word in common, the latest request is the source', () {
      final request = msg('Can you do that thing for me?');
      final sources = todoSourcesFor('Renew passport', [
        msg('Hi'),
        request,
        msg('Great weather', own: true),
      ]);
      expect(sources.single.eventId, request.eventId);
    });

    test('nothing to point at gives no source', () {
      expect(todoSourcesFor('Anything', const []), isEmpty);
    });

    test('a message in a merged chat keeps its own network room', () {
      const telegramRoom = '!anna_tg:example.org';
      final ask = msg(
        'Please send the invoice',
        roomId: telegramRoom,
        network: ChatNetwork.telegram,
      );
      final sources = todoSourcesFor('Send the invoice', [msg('Hello'), ask]);
      expect(sources.single.roomId, telegramRoom);
    });

    test('edits are given the message that changed them', () {
      final open = TodoItem(
        id: 'call',
        title: 'Call Anna on Wednesday',
        createdAt: DateTime(2026, 12, 20),
        chatId: room,
        fromAi: true,
      );
      final moved = msg('Call me on Friday instead');
      final changes = withTodoSources(
        const TodoChanges(
          add: [TodoProposal(title: 'Bring the cake')],
          edit: {'call': TodoEdit(title: 'Call Anna on Friday')},
        ),
        [msg('Could you bring the cake?'), moved],
        open: [open],
      );
      expect(changes.add.single.sources, isNotEmpty);
      expect(changes.edit['call']!.sources.single.eventId, moved.eventId);
    });
  });

  group('TodoList.applyChanges', () {
    ProviderContainer container(WeftStores stores) {
      final c = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          homeAssistantProvider.overrideWithValue(null),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('an added entry keeps its sources across a restart', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      container(stores)
          .read(todoListProvider.notifier)
          .applyChanges(
            chat,
            TodoChanges(
              add: [
                TodoProposal(
                  title: 'Send the photos',
                  sources: [src(r'$1', 1)],
                ),
              ],
            ),
          );
      final item = container(stores).read(todoListProvider).single;
      expect(item.latestSource!.eventId, r'$1');
      expect(TodoStore.read(stores.settings).single.sources, item.sources);
    });

    test('asked for again, the entry gains the newer message', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final list = container(stores).read(todoListProvider.notifier)
        ..applyChanges(
          chat,
          TodoChanges(
            add: [
              TodoProposal(title: 'Send the photos', sources: [src(r'$1', 1)]),
            ],
          ),
        )
        ..applyChanges(
          chat,
          TodoChanges(
            add: [
              TodoProposal(title: 'Send the photos', sources: [src(r'$9', 9)]),
            ],
          ),
        );
      final item = list.state.single;
      expect(item.sources.map((s) => s.eventId), [r'$1', r'$9']);
      expect(item.latestSource!.eventId, r'$9');
    });

    test('an edit adds the message that changed it', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final list = container(stores).read(todoListProvider.notifier)
        ..applyChanges(
          chat,
          TodoChanges(
            add: [
              TodoProposal(title: 'Call Anna', sources: [src(r'$1', 1)]),
            ],
          ),
        );
      final id = list.state.single.id;
      list.applyChanges(
        chat,
        TodoChanges(
          edit: {
            id: TodoEdit(due: DateTime(2026, 12, 25), sources: [src(r'$4', 4)]),
          },
        ),
      );
      expect(list.state.single.latestSource!.eventId, r'$4');
      expect(list.state.single.due, DateTime(2026, 12, 25));
    });
  });

  test(
    'the agent applies the changes with the messages they came from',
    () async {
      final applied = <TodoChanges>[];
      final agent = TodoAgent(
        incoming: const Stream.empty(),
        chatForRoom: (id) => id == room ? chat : null,
        isServiceChat: (_) => false,
        isBroadcast: (_) => false,
        enabled: () => true,
        endpoint: () =>
            const AutoReplyEndpoint(baseUrl: 'http://llm.local', model: 'm'),
        openItemsFor: (_) => const [],
        apply: (_, changes) => applied.add(changes),
        settle: Duration.zero,
        proposer:
            ({
              required baseUrl,
              required model,
              apiKey,
              required chatTitle,
              required transcript,
              required open,
              required finished,
              required today,
              budget,
              memory,
              promptTemplate,
            }) async => const TodoChanges(
              add: [TodoProposal(title: 'Bring the cable')],
            ),
      );
      final ask = msg('Could you bring the cable tomorrow?', id: r'$ask');
      await agent.handleMessage(ask);
      expect(applied.single.add.single.sources.single.eventId, r'$ask');
      expect(applied.single.add.single.sources.single.roomId, room);
    },
  );

  group('TodoScreen', () {
    late List<(String, String?)> opened;

    Future<WeftStores> pump(WidgetTester tester, List<TodoItem> items) async {
      opened = [];
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      for (final item in items) {
        TodoStore.put(stores.settings, item);
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            homeAssistantProvider.overrideWithValue(null),
            chatOpenerProvider.overrideWithValue(
              (context, chatId, {eventId}) => opened.add((chatId, eventId)),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const TodoScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return stores;
    }

    const mergedId = 'merged:anna';
    const telegramRoom = '!anna_tg:example.org';
    final fromChat = TodoItem(
      id: 'photos',
      title: 'Send the photos',
      createdAt: DateTime(2026, 12, 22, 9),
      chatId: mergedId,
      chatTitle: 'Anna',
      fromAi: true,
      sources: [
        src(r'$old', 1),
        src(r'$new', 7, roomId: telegramRoom),
      ],
    );

    testWidgets('a tap opens the right network room at the latest message', (
      tester,
    ) async {
      final stores = await pump(tester, [fromChat]);
      await tester.tap(find.text('Send the photos'));
      await tester.pumpAndSettle();
      expect(opened, [(telegramRoom, r'$new')]);
      // Opening is not ticking.
      expect(TodoStore.read(stores.settings).single.done, isFalse);

      // The box still ticks it.
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(TodoStore.read(stores.settings).single.done, isTrue);
      expect(opened, hasLength(1));
    });

    testWidgets('the details offer the other messages', (tester) async {
      await pump(tester, [fromChat]);
      await tester.tap(find.byTooltip(en.todoEditTitle));
      await tester.pumpAndSettle();
      expect(find.text(en.todoSourcesTitle), findsOneWidget);
      expect(find.byKey(const ValueKey(r'todo-source-$new')), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey(r'todo-source-$old')),
      );
      await tester.tap(find.byKey(const ValueKey(r'todo-source-$old')));
      await tester.pumpAndSettle();
      expect(opened, [(room, r'$old')]);
      // The dialog closed on the way.
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('an entry from before sources opens its chat', (tester) async {
      await pump(tester, [
        TodoItem(
          id: 'legacy',
          title: 'Call Anna',
          createdAt: DateTime(2026, 12, 1),
          chatId: room,
          chatTitle: 'Anna',
          fromAi: true,
        ),
      ]);
      await tester.tap(find.text('Call Anna'));
      await tester.pumpAndSettle();
      expect(opened, [(room, null)]);

      await tester.tap(find.byTooltip(en.todoEditTitle));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('todo-open-chat')));
      await tester.tap(find.byKey(const ValueKey('todo-open-chat')));
      await tester.pumpAndSettle();
      expect(opened, [(room, null), (room, null)]);
    });

    testWidgets('an entry typed by hand still ticks on a tap', (tester) async {
      final stores = await pump(tester, [
        TodoItem(id: 'milk', title: 'Buy milk', createdAt: DateTime(2026, 12)),
      ]);
      await tester.tap(find.text('Buy milk'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(TodoStore.read(stores.settings).single.done, isTrue);

      await tester.tap(find.text(en.todoDoneSection(1)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(en.todoEditTitle));
      await tester.pumpAndSettle();
      expect(find.text(en.todoSourcesTitle), findsNothing);
      expect(find.text(en.todoOpenChat), findsNothing);
    });
  });
}
