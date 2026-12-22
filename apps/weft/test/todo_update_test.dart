/// The to-do assistant keeping entries it already wrote up to date: ticking
/// them off, changing them and calling them off when later messages say so,
/// and never writing back one that was finished or removed.
///
/// End to end where it matters: the agent, the real parser behind a fake
/// model that answers what a test tells it, and the real list over an
/// in-memory store. No chat content comes from anybody's account.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/settings/integrations_screen.dart';
import 'package:weft/services/ai/auto_reply_service.dart'
    show AutoReplyEndpoint;
import 'package:weft/services/todo/todo_agent.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  const room = '!grace:example.org';
  const chat = Chat(
    id: room,
    title: 'Grace',
    sources: [ChatSource(roomId: room, network: ChatNetwork.whatsapp)],
  );
  const other = Chat(
    id: '!bob:example.org',
    title: 'Bob',
    sources: [
      ChatSource(roomId: '!bob:example.org', network: ChatNetwork.signal),
    ],
  );

  var seq = 0;
  WeftMessage msg(String body, {bool own = false}) => WeftMessage(
    eventId: '\$e${seq++}',
    roomId: room,
    network: ChatNetwork.whatsapp,
    senderId: own ? '@me:example.org' : '@whatsapp_grace:example.org',
    senderName: own ? 'Me' : 'Grace',
    timestamp: DateTime.utc(2026, 10, 17, 10),
    kind: MessageKind.text,
    isOwn: own,
    body: body,
  );

  late WeftStores stores;
  late ProviderContainer container;

  setUp(() {
    stores = WeftStores.inMemory();
    container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        homeAssistantProvider.overrideWithValue(null),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    stores.dispose();
  });

  TodoList list() => container.read(todoListProvider.notifier);
  List<TodoItem> items() => container.read(todoListProvider);
  TodoItem only(String title) => items().singleWhere((i) => i.title == title);

  group('applyChanges', () {
    test('ticks off, changes and removes the chat\'s own entries', () {
      list().applyChanges(
        chat,
        const TodoChanges(
          add: [
            TodoProposal(title: 'Bring the cable'),
            TodoProposal(title: 'Call Grace on Wednesday'),
            TodoProposal(title: 'Bake a cake'),
          ],
        ),
      );
      final [cable, call, cake] = list().openFor(chat.id);

      list().applyChanges(
        chat,
        TodoChanges(
          complete: {cable.id},
          edit: {
            call.id: TodoEdit(
              title: 'Call Grace on Friday',
              due: DateTime(2026, 10, 23),
            ),
          },
          remove: {cake.id},
        ),
      );

      expect(only('Bring the cable').done, isTrue);
      final moved = only('Call Grace on Friday');
      expect(moved.id, call.id);
      expect(moved.due, DateTime(2026, 10, 23));
      expect(moved.done, isFalse);
      expect(items().where((i) => i.title == 'Bake a cake'), isEmpty);
      expect(list().finishedFor(chat.id).map((i) => i.id), [cable.id]);
    });

    test('an edit without a day keeps the day the entry had', () {
      list().applyChanges(
        chat,
        TodoChanges(
          add: [TodoProposal(title: 'Pay Grace back', due: DateTime(2026, 11))],
        ),
      );
      final entry = list().openFor(chat.id).single;
      list().applyChanges(
        chat,
        TodoChanges(
          edit: {entry.id: const TodoEdit(title: 'Pay Grace back 20 euros')},
        ),
      );
      expect(only('Pay Grace back 20 euros').due, DateTime(2026, 11));
    });

    test('never touches an entry from another chat or one typed by hand', () {
      final typed = list().add('Water the plants')!;
      list().applyChanges(
        other,
        const TodoChanges(add: [TodoProposal(title: 'Return the drill')]),
      );
      final drill = list().openFor(other.id).single;

      list().applyChanges(
        chat,
        TodoChanges(
          complete: {drill.id, typed.id},
          remove: {drill.id, typed.id},
          edit: {drill.id: const TodoEdit(title: 'Return the hammer')},
        ),
      );

      expect(only('Return the drill').done, isFalse);
      expect(only('Water the plants').done, isFalse);
    });

    test(
      'a finished entry is not reopened when the model proposes it again',
      () {
        list().applyChanges(
          chat,
          const TodoChanges(add: [TodoProposal(title: 'Bring the cable')]),
        );
        final cable = list().openFor(chat.id).single;
        list().setDone(cable.id, done: true);

        list().applyChanges(
          chat,
          const TodoChanges(add: [TodoProposal(title: 'Bring the  cable')]),
        );

        expect(items(), hasLength(1));
        expect(items().single.done, isTrue);
      },
    );

    test('a removed entry is not written back, on this device or after '
        'a restart', () {
      list().applyChanges(
        chat,
        const TodoChanges(add: [TodoProposal(title: 'Bring the cable')]),
      );
      list().remove(list().openFor(chat.id).single.id);
      expect(items(), isEmpty);

      const again = TodoChanges(add: [TodoProposal(title: 'Bring the cable')]);
      list().applyChanges(chat, again);
      expect(items(), isEmpty);

      final restarted = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          homeAssistantProvider.overrideWithValue(null),
        ],
      );
      addTearDown(restarted.dispose);
      expect(restarted.read(todoListProvider), isEmpty);
      restarted.read(todoListProvider.notifier).applyChanges(chat, again);
      expect(restarted.read(todoListProvider), isEmpty);
    });

    test('an entry typed by hand leaves nothing behind when deleted', () {
      final typed = list().add('Water the plants')!;
      list().remove(typed.id);
      expect(TodoStore.known(stores.settings, typed.id), isFalse);
    });
  });

  group('TodoStore removal markers', () {
    test('are not entries, and are forgotten after a month', () {
      final settings = stores.settings;
      TodoStore.markRemoved(settings, 'old', now: DateTime(2026, 9));
      TodoStore.markRemoved(settings, 'recent', now: DateTime(2026, 10, 10));

      expect(TodoStore.read(settings), isEmpty);
      // An older build reads the marker as a row it cannot use, and skips it.
      expect(
        TodoItem.fromJson(
          jsonDecode(settings.getString('${TodoStore.itemPrefix}old')!),
        ),
        isNull,
      );

      expect(TodoStore.migrate(settings, now: DateTime(2026, 10, 17)), isTrue);
      expect(TodoStore.known(settings, 'old'), isFalse);
      expect(TodoStore.known(settings, 'recent'), isTrue);
    });
  });

  group('TodoAgent with the list', () {
    late List<String> answers;
    late List<String> prompts;
    late List<TodoProblem?> reviewed;
    var failApply = false;

    TodoAgent agent() {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        prompts.add((body['messages'] as List).last['content'] as String);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': answers.removeAt(0)},
                'finish_reason': 'stop',
              },
            ],
          }),
          200,
        );
      });
      return TodoAgent(
        incoming: const Stream.empty(),
        chatForRoom: (id) => id == room ? chat : null,
        isServiceChat: (_) => false,
        isBroadcast: (_) => false,
        enabled: () => true,
        endpoint: () =>
            const AutoReplyEndpoint(baseUrl: 'http://llm.local/v1', model: 'm'),
        openItemsFor: (id) => list().openFor(id),
        finishedItemsFor: (id) => list().finishedFor(id),
        apply: (chat, changes) {
          if (failApply) throw StateError('broken');
          list().applyChanges(chat, changes);
        },
        onReviewed: reviewed.add,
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
            }) => proposeTodoChanges(
              baseUrl: baseUrl,
              model: model,
              chatTitle: chatTitle,
              transcript: transcript,
              open: open,
              finished: finished,
              today: today,
              budget: budget,
              client: HttpLlmClient(client),
            ),
      );
    }

    setUp(() {
      answers = [];
      prompts = [];
      reviewed = [];
      failApply = false;
    });

    test('keeps an entry up to date as the chat goes on', () async {
      final assistant = agent();
      answers.add('{"add": [{"title": "Bring the cable", "due": null}]}');
      await assistant.handleMessage(
        msg('Could you bring the cable on Monday?'),
      );
      expect(only('Bring the cable').done, isFalse);

      // No cue in it: read because the chat has an open entry.
      answers.add(
        '{"edit": [{"number": 1, "title": "Bring the cable", '
        '"due": "2026-10-23"}]}',
      );
      await assistant.handleMessage(msg('Make it Friday instead'));
      expect(prompts.last, contains('1. Bring the cable'));
      expect(only('Bring the cable').due, DateTime(2026, 10, 23));

      answers.add('{"done": [1]}');
      await assistant.handleMessage(msg('Got the cable, thanks!'));
      expect(only('Bring the cable').done, isTrue);

      // The request is still in the conversation; the model proposes it
      // again. It stays done, and the model was told it is.
      answers.add('{"add": ["Bring the cable", "Bring snacks"]}');
      await assistant.handleMessage(msg('Can you also bring snacks?'));
      expect(prompts.last, contains('- Bring the cable'));
      expect(only('Bring the cable').done, isTrue);
      expect(only('Bring snacks').done, isFalse);

      answers.add('{"remove": [1]}');
      await assistant.handleMessage(msg('Never mind the snacks'));
      expect(items().where((i) => i.title == 'Bring snacks'), isEmpty);

      answers.add('{"add": ["Bring snacks"]}');
      await assistant.handleMessage(msg('Can you remember the plan?'));
      expect(items().where((i) => i.title == 'Bring snacks'), isEmpty);

      expect(reviewed, everyElement(isNull));
      expect(reviewed, hasLength(6));
    });

    test('a failure while applying is reported, not swallowed', () async {
      final assistant = agent();
      failApply = true;
      answers.add('{"add": ["Bring the cable"]}');
      await assistant.handleMessage(msg('Could you bring the cable?'));
      expect(reviewed, [TodoProblem.unreadable]);
      expect(items(), isEmpty);
    });
  });
}
