import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/weft_ai.dart';

const _litellm = 'https://litellm.example.org/v1';
const _ollama = 'http://localhost:11434/v1';
const _openai = 'https://api.openai.com/v1';

/// What the owner's litellm answers on `/v1/model/info`, trimmed to the fields
/// that matter and one neighbour that must not be picked instead.
const _litellmInfo = {
  'data': [
    {
      'model_name': 'qwen3.8-flash-next-q2_0-nothink',
      'model_info': {'max_input_tokens': 1000, 'max_output_tokens': 10},
    },
    {
      'model_name': 'qwen3.8-flash-next-q2_0',
      'litellm_params': {'model': 'openai/qwen3.8-flash-next-q2_0'},
      'model_info': {
        'max_input_tokens': 172032,
        'max_output_tokens': 32768,
        'max_tokens': 16384,
        'input_cost_per_token': 0,
      },
    },
  ],
};

void main() {
  group('detection parsing', () {
    test('litellm /model/info: the window and the answer limit', () {
      expect(
        parseLitellmModelInfo(_litellmInfo, 'qwen3.8-flash-next-q2_0'),
        const LlmLimits(
          contextTokens: 172032,
          outputTokens: 32768,
          from: 'litellm',
        ),
      );
    });

    test('litellm without max_output_tokens falls back to max_tokens', () {
      final limits = parseLitellmModelInfo({
        'data': [
          {
            'model_name': 'llama',
            'model_info': {'max_input_tokens': 8192, 'max_tokens': 2048},
          },
        ],
      }, 'llama');
      expect(limits?.outputTokens, 2048);
    });

    test('litellm naming another model, or nothing, is null', () {
      expect(parseLitellmModelInfo(_litellmInfo, 'gpt-4o'), isNull);
      expect(parseLitellmModelInfo({'detail': 'Not Found'}, 'x'), isNull);
      expect(parseLitellmModelInfo('<html>', 'x'), isNull);
    });

    test('an OpenAI-style /models list with litellm\'s limits', () {
      expect(
        parseOpenAiModels({
          'data': [
            {
              'id': 'qwen3.8-flash-next-q2_0',
              'object': 'model',
              'max_input_tokens': 172032,
              'max_output_tokens': 32768,
            },
          ],
        }, 'qwen3.8-flash-next-q2_0'),
        const LlmLimits(
          contextTokens: 172032,
          outputTokens: 32768,
          from: 'openai',
        ),
      );
    });

    test('vLLM\'s max_model_len and OpenRouter\'s context_length', () {
      expect(
        parseOpenAiModels({
          'data': [
            {'id': 'Qwen/Qwen3-8B', 'max_model_len': 32768},
          ],
        }, 'qwen/qwen3-8b')?.contextTokens,
        32768,
      );
      final router = parseOpenAiModels({
        'data': [
          {
            'id': 'deepseek/deepseek-r1',
            'context_length': 163840,
            'top_provider': {'max_completion_tokens': 65536},
          },
        ],
      }, 'deepseek/deepseek-r1');
      expect(router?.contextTokens, 163840);
      expect(router?.outputTokens, 65536);
    });

    test('OpenAI\'s own list says nothing about limits', () {
      expect(
        parseOpenAiModels({
          'data': [
            {'id': 'gpt-4o', 'object': 'model', 'owned_by': 'openai'},
          ],
        }, 'gpt-4o'),
        isNull,
      );
    });

    test('Ollama: num_ctx when set, the trained length otherwise', () {
      const trained = {
        'model_info': {
          'general.architecture': 'qwen3',
          'qwen3.context_length': 40960,
        },
      };
      expect(parseOllamaShow(trained)?.contextTokens, 40960);
      expect(parseOllamaShow(trained)?.from, 'ollama');
      expect(
        parseOllamaShow({
          ...trained,
          'parameters': 'temperature 0.6\nnum_ctx 16384\ntop_p 0.95',
        })?.contextTokens,
        16384,
      );
      expect(parseOllamaShow({'error': 'model not found'}), isNull);
    });

    test('LM Studio: the loaded window before the most it could load', () {
      final limits = parseLmStudioModel({
        'id': 'qwen3-8b',
        'max_context_length': 131072,
        'loaded_context_length': 32768,
      });
      expect(limits?.contextTokens, 32768);
      expect(limits?.from, 'lmstudio');
    });
  });

  group('detectLlmLimits', () {
    test('asks litellm first, with the key, and reads it', () async {
      final asked = <String>[];
      final limits = await detectLlmLimits(
        baseUrl: _litellm,
        model: 'qwen3.8-flash-next-q2_0',
        apiKey: 'sk-test',
        client: MockClient((request) async {
          asked.add('${request.method} ${request.url.path}');
          expect(request.headers['Authorization'], 'Bearer sk-test');
          if (request.url.path == '/v1/model/info') {
            return http.Response(jsonEncode(_litellmInfo), 200);
          }
          return http.Response('{}', 404);
        }),
      );
      expect(limits?.contextTokens, 172032);
      expect(limits?.outputTokens, 32768);
      expect(asked, ['GET /v1/model/info']);
    });

    test(
      'falls through to Ollama, read-only, and never sends a chat',
      () async {
        final asked = <String>[];
        final limits = await detectLlmLimits(
          baseUrl: _ollama,
          model: 'qwen3:8b',
          client: MockClient((request) async {
            asked.add('${request.method} ${request.url.path}');
            if (request.url.path == '/api/show') {
              expect(jsonDecode(request.body), {'model': 'qwen3:8b'});
              return http.Response(
                jsonEncode({
                  'model_info': {'qwen3.context_length': 40960},
                }),
                200,
              );
            }
            return http.Response('404 page not found', 404);
          }),
        );
        expect(limits, const LlmLimits(contextTokens: 40960, from: 'ollama'));
        expect(asked.where((a) => a.contains('chat/completions')), isEmpty);
        expect(asked.last, 'POST /api/show');
      },
    );

    test('a server that says nothing, or is down, is null', () async {
      expect(
        await detectLlmLimits(
          baseUrl: _openai,
          model: 'gpt-4o',
          client: MockClient((_) async => http.Response('{"data": []}', 200)),
        ),
        isNull,
      );
      expect(
        await detectLlmLimits(
          baseUrl: _ollama,
          model: 'x',
          client: MockClient((_) async => throw http.ClientException('down')),
        ),
        isNull,
      );
    });
  });
}
