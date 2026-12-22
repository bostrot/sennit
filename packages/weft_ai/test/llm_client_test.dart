import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_ai/weft_ai.dart';

LlmRequest _request({int maxTokens = 64, int? retryMaxTokens}) => LlmRequest(
  url: Uri.parse('http://llm.local/v1/chat/completions'),
  headers: const {'Content-Type': 'application/json'},
  body: const {
    'model': 'm',
    'messages': [
      {'role': 'user', 'content': 'hi'},
    ],
  },
  maxTokens: maxTokens,
  retryMaxTokens: retryMaxTokens,
  timeout: const Duration(seconds: 5),
);

String _completion(String content, {String finish = 'stop'}) => jsonEncode({
  'choices': [
    {
      'message': {'content': content},
      'finish_reason': finish,
    },
  ],
});

void main() {
  group('HttpLlmClient', () {
    test('sends the request as requestCompletion does', () async {
      final sent = <Map<String, Object?>>[];
      final llm = HttpLlmClient(
        MockClient((request) async {
          sent.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response(_completion('hello'), 200);
        }),
      );
      final answer = await llm.complete(_request());
      expect(answer.ok, isTrue);
      expect(answer.content, 'hello');
      expect(sent.single['max_tokens'], 64);
      expect(sent.single['model'], 'm');
    });

    test('asks once more with more room after a cut-off answer', () async {
      final tokens = <Object?>[];
      final llm = HttpLlmClient(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, Object?>;
          tokens.add(body['max_tokens']);
          return tokens.length == 1
              ? http.Response(_completion('', finish: 'length'), 200)
              : http.Response(_completion('done'), 200);
        }),
      );
      final answer = await llm.complete(
        _request(maxTokens: 16, retryMaxTokens: 64),
      );
      expect(tokens, [16, 64]);
      expect(answer.content, 'done');
    });

    test('streams, reading a one-piece answer once', () async {
      final seen = <String>[];
      final llm = HttpLlmClient(
        MockClient((_) async => http.Response(_completion('whole'), 200)),
      );
      final answer = await llm.stream(_request(), onContent: seen.add);
      expect(answer.content, 'whole');
      expect(seen, ['whole']);
    });

    test('a probe reports the status only', () async {
      final llm = HttpLlmClient(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, Object?>;
          expect(body['max_tokens'], 64);
          return http.Response('not json', 401);
        }),
      );
      expect(await llm.probe(_request()), 401);
    });

    test('limits are detected through the same client', () async {
      final llm = HttpLlmClient(
        MockClient((request) async {
          if (request.url.path.endsWith('/models')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'm', 'context_length': 32768},
                ],
              }),
              200,
            );
          }
          return http.Response('', 404);
        }),
      );
      final limits = await llm.detectLimits(
        baseUrl: 'http://llm.local/v1',
        model: 'm',
      );
      expect(limits?.contextTokens, 32768);
    });
  });

  group('FakeLlmClient', () {
    test('answers in order, then repeats the last, and records', () async {
      final llm = FakeLlmClient(
        replies: const [FakeLlmReply.text('one'), FakeLlmReply.text('two')],
      );
      expect((await llm.complete(_request())).content, 'one');
      expect((await llm.complete(_request())).content, 'two');
      expect((await llm.complete(_request())).content, 'two');
      expect(llm.requests, hasLength(3));
    });

    test('fails the way the real client does', () async {
      expect(
        (await FakeLlmClient(
          replies: const [FakeLlmReply.status(503)],
        ).complete(_request())).status,
        503,
      );
      await expectLater(
        FakeLlmClient(
          replies: const [FakeLlmReply.timeout()],
        ).complete(_request()),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(
        FakeLlmClient(
          replies: const [FakeLlmReply.aborted()],
        ).complete(_request()),
        throwsA(isA<http.RequestAbortedException>()),
      );
      await expectLater(
        FakeLlmClient(
          replies: const [FakeLlmReply.unreachable()],
        ).complete(_request()),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('streams the scripted answer and closes', () async {
      final llm = FakeLlmClient.answering('hi');
      final seen = <String>[];
      await llm.stream(_request(), onContent: seen.add);
      expect(seen, ['hi']);
      llm.close();
      expect(llm.closed, isTrue);
    });
  });
}
