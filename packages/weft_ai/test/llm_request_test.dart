import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/weft_ai.dart';

const _ollama = 'http://localhost:11434/v1';

void main() {
  group('budgetThinkingOptions', () {
    test('asks a hosted model with no room to think for low effort', () {
      expect(
        budgetThinkingOptions('https://api.openai.com/v1', thinking: false),
        {'reasoning_effort': 'low'},
      );
    });

    test('leaves a model with room to think alone', () {
      expect(
        budgetThinkingOptions('https://api.openai.com/v1', thinking: true),
        isEmpty,
      );
      expect(
        budgetThinkingOptions('http://llm.local/v1', thinking: true),
        isEmpty,
      );
    });

    test('leaves a self-hosted model marked as not thinking alone', () {
      expect(
        budgetThinkingOptions('http://llm.local/v1', thinking: false),
        isEmpty,
      );
    });
  });

  group('isHostedLlm', () {
    final cases = {
      'https://api.openai.com/v1': true,
      'https://API.OpenAI.com/v1/': true,
      'https://my-team.openai.azure.com/openai/v1': true,
      'https://openrouter.ai/api/v1': true,
      'https://api.groq.com/openai/v1': true,
      'https://generativelanguage.googleapis.com/v1beta/openai': true,
      'http://localhost:11434/v1': false,
      'http://127.0.0.1:1234/v1': false,
      'http://192.168.1.20:8080/v1': false,
      'http://ollama.local:11434/v1': false,
      'https://llm.example.org/v1': false,
      // A lookalike is somebody's own server, not OpenAI's.
      'https://api.openai.com.example.org/v1': false,
      'https://notapi.openai.com.evil/v1': false,
      '': false,
      'not a url': false,
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      test('"$key" → $value', () => expect(isHostedLlm(key), value));
    }
  });

  group('llmResponseTimeout', () {
    const hosted = 'https://api.openai.com/v1';
    const local = 'http://localhost:11434/v1';

    test('a hosted API keeps the limits each feature always had', () {
      expect(
        llmResponseTimeout(hosted, LlmTask.quickMessage),
        const Duration(seconds: 60),
      );
      expect(
        llmResponseTimeout(hosted, LlmTask.autoReply),
        const Duration(seconds: 60),
      );
      expect(
        llmResponseTimeout(hosted, LlmTask.todo),
        const Duration(seconds: 20),
      );
      expect(
        llmResponseTimeout(hosted, LlmTask.eventTitle),
        const Duration(seconds: 8),
      );
      expect(
        llmResponseTimeout(hosted, LlmTask.probe),
        const Duration(seconds: 12),
      );
    });

    test('a self-hosted model is given minutes', () {
      expect(
        llmResponseTimeout(local, LlmTask.quickMessage),
        const Duration(minutes: 10),
      );
      expect(
        llmResponseTimeout(local, LlmTask.autoReply),
        const Duration(minutes: 10),
      );
      expect(
        llmResponseTimeout(local, LlmTask.todo),
        const Duration(minutes: 10),
      );
      expect(
        llmResponseTimeout(local, LlmTask.eventTitle),
        const Duration(minutes: 2),
      );
      expect(
        llmResponseTimeout(local, LlmTask.probe),
        const Duration(minutes: 3),
      );
    });

    test(
      'every task waits longer on a self-hosted model than a hosted one',
      () {
        for (final task in LlmTask.values) {
          expect(
            llmResponseTimeout(local, task),
            greaterThan(llmResponseTimeout(hosted, task)),
            reason: '$task',
          );
        }
      },
    );
  });

  group('requestCompletion', () {
    http.Client answering(
      List<({String? content, String finish})> answers,
      List<int> asked,
    ) {
      var i = 0;
      return MockClient((request) async {
        asked.add((jsonDecode(request.body) as Map)['max_tokens'] as int);
        final a = answers[i++ % answers.length];
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': a.content},
                'finish_reason': a.finish,
              },
            ],
          }),
          200,
        );
      });
    }

    Future<LlmAnswer> ask(http.Client client, {int retry = 4096}) =>
        requestCompletion(
          client,
          Uri.parse('$_ollama/chat/completions'),
          headers: const {},
          body: const {'model': 'm', 'messages': []},
          maxTokens: 512,
          retryMaxTokens: retry,
          answered: (content) => content.contains('DONE'),
          timeout: const Duration(seconds: 1),
        );

    test('cut off before an answer: asked once more, with more room', () async {
      final asked = <int>[];
      final answer = await ask(
        answering([
          (content: '<think>hmm', finish: 'length'),
          (content: 'DONE', finish: 'stop'),
        ], asked),
      );
      expect(asked, [512, 4096]);
      expect(answer.content, 'DONE');
      expect(answer.cutOff, isFalse);
    });

    test('cut off twice: the second answer, marked cut off', () async {
      final asked = <int>[];
      final answer = await ask(
        answering([(content: null, finish: 'length')], asked),
      );
      expect(asked, [512, 4096]);
      expect(answer.cutOff, isTrue);
    });

    test('an answer that is there is not asked for again', () async {
      final asked = <int>[];
      await ask(answering([(content: 'DONE, and', finish: 'length')], asked));
      expect(asked, [512]);
    });

    test('no more room to give: no second request', () async {
      final asked = <int>[];
      final answer = await ask(
        answering([(content: null, finish: 'length')], asked),
        retry: 512,
      );
      expect(asked, [512]);
      expect(answer.cutOff, isTrue);
    });
  });

  group('tool calls', () {
    Future<LlmAnswer> ask(int status, Object body, {bool tools = true}) =>
        requestCompletion(
          MockClient((_) async => http.Response(jsonEncode(body), status)),
          Uri.parse('https://llm.example.org/v1/chat/completions'),
          headers: const {},
          body: {
            'model': 'm',
            'messages': const <Object>[],
            if (tools) 'tools': const <Object>[],
          },
          maxTokens: 100,
          retryMaxTokens: 100,
          answered: (content) => content.isNotEmpty,
          timeout: const Duration(seconds: 5),
          what: 'test',
        );

    Map<String, Object?> message(Object? calls) => {
      'choices': [
        {
          'message': {'content': null, 'tool_calls': calls},
          'finish_reason': 'tool_calls',
        },
      ],
    };

    test('are read, with arguments as text or as an object', () async {
      final answer = await ask(
        200,
        message([
          {
            'id': 'a',
            'type': 'function',
            'function': {'name': 'one', 'arguments': '{"q":1}'},
          },
          {
            'function': {
              'name': 'two',
              'arguments': {'q': 2},
            },
          },
          {'function': 'broken'},
          'broken',
        ]),
      );
      expect(answer.toolCalls.map((c) => c.name), ['one', 'two']);
      expect(answer.toolCalls.map((c) => c.arguments), ['{"q":1}', '{"q":2}']);
      expect(answer.toolCalls.first.id, 'a');
      expect(answer.toolCalls.last.id, isNotEmpty);
    });

    test('a refusal that names tools is told from any other', () async {
      const error = {'error': 'registry/model does not support tools'};
      expect((await ask(400, error)).toolsRefused, isTrue);
      expect((await ask(400, error, tools: false)).toolsRefused, isFalse);
      expect((await ask(429, error)).toolsRefused, isFalse);
      expect((await ask(400, {'error': 'nope'})).toolsRefused, isFalse);
    });
  });
}
