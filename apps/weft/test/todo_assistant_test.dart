/// The to-do assistant's prompt, parser and gate.
///
/// The parser is the part that decides what lands on someone's list, so it is
/// pinned against the shapes small local models actually produce: fenced
/// JSON, bare-string entries, reasoning before the answer, numbers that point
/// past the end of the list, and titles the list already has.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft_ai/weft_ai.dart';

void main() {
  final open = [
    TodoItem(id: 'a', title: 'Return the drill', createdAt: DateTime(2026)),
    TodoItem(id: 'b', title: 'Book the table', createdAt: DateTime(2026)),
  ];

  group('parseTodoChanges', () {
    test('reads adds with due dates and maps done numbers to ids', () {
      final changes = parseTodoChanges(
        '{"add": [{"title": "Send Anna the photos", "due": "2026-05-05"}], '
        '"done": [2]}',
        open: open,
      );
      expect(changes.add.single.title, 'Send Anna the photos');
      expect(changes.add.single.due, DateTime(2026, 5, 5));
      expect(changes.complete, {'b'});
    });

    test('takes fenced JSON after reasoning, and bare-string entries', () {
      final changes = parseTodoChanges(
        '<think>she asked for the cable</think>\n'
        '```json\n{"add": ["Bring the long cable"], "done": ["1"]}\n```',
        open: open,
      );
      expect(changes.add.single.title, 'Bring the long cable');
      expect(changes.add.single.due, isNull);
      expect(changes.complete, {'a'});
    });

    test(
      'drops out-of-range numbers, duplicates, junk and impossible dates',
      () {
        final changes = parseTodoChanges(
          '{"add": [{"title": "return the DRILL!"}, {"title": ""}, 7, '
          '{"title": "Call the bank", "due": "2026-02-30"}, '
          '{"title": "Call the bank"}], "done": [0, 3, "x"]}',
          open: open,
        );
        expect(changes.add.map((p) => p.title), ['Call the bank']);
        expect(changes.add.single.due, isNull);
        expect(changes.complete, isEmpty);
      },
    );

    test('maps edit and remove numbers to the open entries they name', () {
      final changes = parseTodoChanges(
        '{"add": [], "done": [], '
        '"edit": [{"number": 2, "title": "Book the table for six", '
        '"due": "2026-05-08"}], "remove": [1]}',
        open: open,
      );
      expect(changes.remove, {'a'});
      expect(changes.edit.keys, ['b']);
      expect(changes.edit['b']!.title, 'Book the table for six');
      expect(changes.edit['b']!.due, DateTime(2026, 5, 8));
      expect(changes.complete, isEmpty);
      expect(changes.isEmpty, isFalse);
    });

    test(
      'an edit keeps what it does not change and skips what is unusable',
      () {
        final changes = parseTodoChanges(
          '{"edit": [{"number": "1", "due": "2026-05-08"}, '
          '{"n": 2, "title": "Book the table", "due": null}, '
          '{"number": 7, "title": "Nothing there"}, '
          '{"title": "No number"}, "1"]}',
          open: open,
        );
        // Only the first changes anything: the second repeats its title.
        expect(changes.edit.keys, ['a']);
        expect(changes.edit['a']!.title, isNull);
        expect(changes.edit['a']!.due, DateTime(2026, 5, 8));
      },
    );

    test('an entry both removed and done or changed is removed', () {
      final changes = parseTodoChanges(
        '{"done": [1, 2], "remove": [1], '
        '"edit": [{"number": 1, "title": "Return the hammer"}]}',
        open: open,
      );
      expect(changes.remove, {'a'});
      expect(changes.complete, {'b'});
      expect(changes.edit, isEmpty);
    });

    test('a finished entry is not added again, in any letter case', () {
      final changes = parseTodoChanges(
        '{"add": ["bring the CABLE", "Buy snacks"]}',
        open: open,
        finished: [
          TodoItem(
            id: 'c',
            title: 'Bring the cable',
            createdAt: DateTime(2026),
            done: true,
          ),
        ],
      );
      expect(changes.add.map((p) => p.title), ['Buy snacks']);
    });

    test('caps how many entries one answer may add', () {
      final many = [for (var i = 0; i < 8; i++) '"Task $i"'].join(',');
      final changes = parseTodoChanges('{"add": [$many], "done": []}');
      expect(changes.add, hasLength(kTodoMaxAddsPerAnswer));
    });

    test('anything that is not JSON changes nothing', () {
      expect(parseTodoChanges('Sure! I added it.').isEmpty, isTrue);
      expect(parseTodoChanges('<think>still going').isEmpty, isTrue);
      expect(parseTodoChanges('{"add": "nope"').isEmpty, isTrue);
    });
  });

  group('mightConcernTodo', () {
    test(
      'lets requests, promises and reports through in several languages',
      () {
        expect(mightConcernTodo('Could you bring the cable?'), isTrue);
        expect(mightConcernTodo('Kannst du morgen die Fotos schicken'), isTrue);
        expect(mightConcernTodo("N'oublie pas le pain"), isTrue);
        expect(mightConcernTodo('记得买牛奶'), isTrue);
        expect(mightConcernTodo('ok, erledigt'), isTrue);
      },
    );

    test('keeps small talk away from the model', () {
      expect(mightConcernTodo('haha nice'), isFalse);
      expect(mightConcernTodo('Good morning!'), isFalse);
      expect(mightConcernTodo('   '), isFalse);
    });
  });

  group('proposeTodoChanges', () {
    test(
      'sends the numbered open list and the transcript, reads the answer',
      () async {
        late Map<String, Object?> sent;
        final client = MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, Object?>;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content':
                        '{"add": [{"title": "Bring the cable"}], '
                        '"done": [1]}',
                  },
                },
              ],
            }),
            200,
          );
        });

        final changes = await proposeTodoChanges(
          baseUrl: 'http://llm.local/v1/',
          model: 'small',
          chatTitle: 'Grace',
          transcript: const ['Grace: Could you bring the cable?'],
          open: open,
          today: DateTime(2026, 10, 17),
          client: HttpLlmClient(client),
        );

        final messages = (sent['messages']! as List).cast<Map>();
        final last = messages.last['content'] as String;
        expect(last, contains('Today is 2026-10-17.'));
        expect(last, contains('1. Return the drill'));
        expect(last, contains('2. Book the table'));
        expect(last, contains('Grace: Could you bring the cable?'));
        expect(changes!.add.single.title, 'Bring the cable');
        expect(changes.complete, {'a'});
      },
    );

    test('shows finished entries unnumbered, and asks for every change', () {
      final prompt = todoUserPrompt(
        chatTitle: 'Grace',
        transcript: const ['Grace: Thanks for the cable!'],
        open: const ['Book the table'],
        finished: const ['Bring the cable'],
        today: DateTime(2026, 10, 17),
      );
      expect(prompt, contains('1. Book the table'));
      expect(prompt, contains('Already done (never add these again):'));
      expect(prompt, contains('- Bring the cable'));
      expect(prompt, isNot(contains('2. Bring the cable')));
      for (final key in ['"add"', '"done"', '"edit"', '"remove"']) {
        expect(AiPrompt.todo.defaultTemplate, contains(key));
      }
    });

    test('a failing endpoint says so rather than answering nothing', () async {
      final client = MockClient((_) async => http.Response('nope', 500));
      await expectLater(
        proposeTodoChanges(
          baseUrl: 'http://llm.local/v1',
          model: 'small',
          chatTitle: 'Grace',
          transcript: const ['Grace: please call me'],
          open: const [],
          today: DateTime(2026, 10, 17),
          client: HttpLlmClient(client),
        ),
        throwsA(
          isA<TodoReviewFailed>().having(
            (f) => f.problem,
            'problem',
            TodoProblem.refused,
          ),
        ),
      );
    });

    test('an unreachable endpoint is told apart from a refusal', () async {
      final client = MockClient((_) async => throw http.ClientException('x'));
      await expectLater(
        proposeTodoChanges(
          baseUrl: 'http://llm.local/v1',
          model: 'small',
          chatTitle: 'Grace',
          transcript: const ['Grace: please call me'],
          open: const [],
          today: DateTime(2026, 10, 17),
          client: HttpLlmClient(client),
        ),
        throwsA(
          isA<TodoReviewFailed>().having(
            (f) => f.problem,
            'problem',
            TodoProblem.unreachable,
          ),
        ),
      );
    });

    test('runs the edited prompt, with the memory where it says', () async {
      late Map<String, Object?> sent;
      final client = MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return _completion('{"add": [], "done": []}');
      });
      await proposeTodoChanges(
        baseUrl: 'http://llm.local/v1',
        model: 'small',
        chatTitle: 'Grace',
        transcript: const ['Grace: please call me'],
        open: const [],
        today: DateTime(2026, 10, 17),
        promptTemplate: 'Only work things. "add" and "done".{{memory}}',
        client: HttpLlmClient(client),
      );
      final system = (sent['messages']! as List).cast<Map>().first;
      expect(system['content'], startsWith('Only work things.'));
    });

    test('an empty transcript never reaches the endpoint', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });
      final changes = await proposeTodoChanges(
        baseUrl: 'http://llm.local/v1',
        model: 'small',
        chatTitle: 'Grace',
        transcript: const [],
        open: const [],
        today: DateTime(2026, 10, 17),
        client: HttpLlmClient(client),
      );
      expect(changes, isNull);
      expect(called, isFalse);
    });
  });

  // Sennit AI's gateway answers like any OpenAI-compatible API, but the
  // model behind it reasons by default: left to its default it spends the
  // whole short answer thinking and is cut off inside the JSON.
  group('on Sennit AI', () {
    const gateway = 'https://api.openai.com/v1';

    Future<TodoChanges?> ask(MockClient client) => proposeTodoChanges(
      baseUrl: gateway,
      model: 'sennit-chat',
      apiKey: 'sk-test',
      chatTitle: 'Tom',
      transcript: const [
        'Tom: Could you bring the HDMI cable on Friday?',
        "You: Sure, I'll bring it",
      ],
      open: open,
      today: DateTime(2026, 12, 8),
      client: HttpLlmClient(client),
    );

    test('asks the model not to think, and reads its answer', () async {
      late Map<String, Object?> sent;
      final client = MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, Object?>;
        expect(request.headers['Authorization'], 'Bearer sk-test');
        return _completion(
          '{"add": [{"title": "Bring the HDMI cable to Tom", '
          '"due": "2026-12-11"}], "done": []}',
          reasoning: 'Tom asks.',
        );
      });
      final changes = await ask(client);
      expect(sent['reasoning_effort'], 'low');
      expect(sent.containsKey('chat_template_kwargs'), isFalse);
      expect(changes!.add.single.title, 'Bring the HDMI cable to Tom');
      expect(changes.add.single.due, DateTime(2026, 12, 11));
    });

    test('an answer cut off inside its JSON is asked for again', () async {
      final tokens = <int>[];
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, Object?>;
        tokens.add(body['max_tokens']! as int);
        // What the gateway's model sent with no effort given: reasoning,
        // then the answer up to the token limit.
        return tokens.length == 1
            ? _completion(
                '{"add": [{"title": "Bring Tom the HDMI cable", '
                '"due": "2026-12-11"}],',
                reasoning: 'Tom asks me to bring…',
                finish: 'length',
              )
            : _completion(
                '{"add": [{"title": "Bring Tom the HDMI cable", '
                '"due": "2026-12-11"}], "done": [1]}',
              );
      });
      final changes = await ask(client);
      expect(tokens, hasLength(2));
      expect(tokens.last, greaterThan(tokens.first));
      expect(changes!.add.single.title, 'Bring Tom the HDMI cable');
      expect(changes.complete, {'a'});
    });

    test('an answer with only reasoning is a problem, not "nothing"', () async {
      final client = MockClient(
        (_) async => _completion(null, reasoning: 'Hmm…', finish: 'length'),
      );
      await expectLater(
        ask(client),
        throwsA(
          isA<TodoReviewFailed>().having(
            (f) => f.problem,
            'problem',
            TodoProblem.unreadable,
          ),
        ),
      );
    });

    test('a used-up allowance is a refusal', () async {
      final client = MockClient(
        (_) async => http.Response(
          '{"error": {"message": "budget_exceeded", "code": "429"}}',
          429,
        ),
      );
      await expectLater(
        ask(client),
        throwsA(
          isA<TodoReviewFailed>().having(
            (f) => f.problem,
            'problem',
            TodoProblem.refused,
          ),
        ),
      );
    });

    test('"nothing changes" is an answer', () async {
      final client = MockClient(
        (_) async => _completion('{"add": [], "done": []}'),
      );
      expect((await ask(client))!.isEmpty, isTrue);
    });
  });

  group('tryParseTodoChanges', () {
    test('tells no answer from an empty one', () {
      expect(tryParseTodoChanges('{"add": [], "done": []}')!.isEmpty, isTrue);
      expect(tryParseTodoChanges('{"add": [{"title": "x"}],'), isNull);
      expect(tryParseTodoChanges('<think>still going'), isNull);
      expect(tryParseTodoChanges(''), isNull);
    });
  });

  group('TodoItem', () {
    test('round-trips through JSON', () {
      final item = TodoItem(
        id: 'x',
        title: 'Send Anna the photos',
        createdAt: DateTime.utc(2026, 5, 4, 9),
        due: DateTime(2026, 5, 5),
        chatId: '!room',
        chatTitle: 'Anna',
        fromAi: true,
      ).copyWith(done: true);
      final back = TodoItem.fromJson(jsonDecode(jsonEncode(item.toJson())))!;
      expect(back.title, item.title);
      expect(back.due, DateTime(2026, 5, 5));
      expect(back.done, isTrue);
      expect(back.doneAt, isNotNull);
      expect(back.chatTitle, 'Anna');
      expect(back.fromAi, isTrue);
      expect(back.copyWith(done: false).doneAt, isNull);
    });

    test('skips rows it cannot read instead of losing the list', () {
      final items = TodoItem.listFromJson([
        {'id': 'ok', 'title': 'Keep me'},
        {'id': '', 'title': 'no id'},
        'garbage',
        {'id': 'no-title'},
      ]);
      expect(items.map((i) => i.id), ['ok']);
      expect(TodoItem.listFromJson('not a list'), isEmpty);
    });
  });
}

/// A chat completion as an OpenAI-compatible server sends it, with the
/// reasoning apart from the answer the way a reasoning model's is.
http.Response _completion(
  String? content, {
  String? reasoning,
  String finish = 'stop',
}) => http.Response(
  jsonEncode({
    'choices': [
      {
        'message': {
          'role': 'assistant',
          'content': content,
          'reasoning_content': ?reasoning,
        },
        'finish_reason': finish,
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
