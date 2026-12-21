import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/services/ai/reply_needed.dart';
import 'package:weft_ai/weft_ai.dart';

void main() {
  const transcript = [
    'You: are we still on for the weekend?',
    'Sam: yes!',
    'Sam: can you bring the tent on Saturday?',
  ];

  http.Response completion(String content) => http.Response(
    jsonEncode({
      'choices': [
        {
          'message': {'content': content},
          'finish_reason': 'stop',
        },
      ],
    }),
    200,
    headers: {'content-type': 'application/json'},
  );

  group('parseReplyVerdict', () {
    test('reads the JSON asked for', () {
      expect(
        parseReplyVerdict('{"reply": true, "reason": "asked about Saturday."}'),
        const ReplyVerdict(needsReply: true, reason: 'asked about Saturday'),
      );
      expect(
        parseReplyVerdict('{"reply": false}'),
        const ReplyVerdict(needsReply: false),
      );
    });

    test('reads it out of a fence or after reasoning', () {
      expect(
        parseReplyVerdict(
          '<think>it is a thank-you</think>\n```json\n{"reply": "no"}\n```',
        ),
        const ReplyVerdict(needsReply: false),
      );
    });

    test('takes a bare yes or no', () {
      expect(parseReplyVerdict('Yes.'), const ReplyVerdict(needsReply: true));
      expect(parseReplyVerdict('no'), const ReplyVerdict(needsReply: false));
    });

    test('anything else is no answer', () {
      expect(parseReplyVerdict(''), isNull);
      expect(parseReplyVerdict('Sure, here is a reply: see you!'), isNull);
      expect(parseReplyVerdict('{"replies": ["ok"]}'), isNull);
    });

    test('a long reason is cut', () {
      final verdict = parseReplyVerdict(
        jsonEncode({'reply': true, 'reason': 'x' * 200}),
      );
      expect(verdict!.reason!.length, kReplyCheckReasonChars);
    });

    test('survives being stored', () {
      const verdict = ReplyVerdict(needsReply: true, reason: 'a question');
      expect(ReplyVerdict.fromJson(verdict.toJson()), verdict);
      expect(ReplyVerdict.fromJson({'reason': 'x'}), isNull);
    });
  });

  group('replyNeededRequest', () {
    test('is the chat as turns, ending on their message', () {
      final prompt = replyNeededRequest(transcript: transcript, language: 'de');
      final roles = [for (final m in prompt.messages) m['role']];
      expect(roles, ['system', 'user']);
      // The user's message they are answering is not lost.
      expect(
        prompt.messages.first['content'],
        contains('are we still on for the weekend?'),
      );
      expect(prompt.messages.first['content'], contains('German'));
      expect(prompt.messages.last['content'], contains('tent on Saturday'));
      expect(prompt.messages.last['content'], contains('JSON'));
    });
  });

  group('checkReplyNeeded', () {
    test('sends a small request and reads the verdict', () async {
      late Map<String, Object?> sent;
      final client = MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return completion('{"reply": true, "reason": "wants the tent"}');
      });
      final verdict = await checkReplyNeeded(
        baseUrl: 'http://llm.local/v1/',
        model: 'qwen',
        transcript: [
          for (var i = 0; i < 20; i++) 'Sam: line $i',
          ...transcript,
        ],
        language: 'en',
        client: HttpLlmClient(client),
      );
      expect(
        verdict,
        const ReplyVerdict(needsReply: true, reason: 'wants the tent'),
      );
      expect(sent['max_tokens'], lessThanOrEqualTo(60));
      final text = jsonEncode(sent['messages']);
      // Only the last few lines go.
      expect(text, isNot(contains('line 0')));
      expect(text, contains('tent on Saturday'));
    });

    test('an error status is no answer', () async {
      final verdict = await checkReplyNeeded(
        baseUrl: 'http://llm.local/v1',
        model: 'qwen',
        transcript: transcript,
        language: 'en',
        client: HttpLlmClient(
          MockClient((_) async => http.Response('nope', 500)),
        ),
      );
      expect(verdict, isNull);
    });

    test(
      'a hosted model is asked for low effort, whatever its budget',
      () async {
        late Map<String, Object?> sent;
        final verdict = await checkReplyNeeded(
          baseUrl: 'https://api.openai.com/v1',
          model: 'sennit-chat',
          transcript: transcript,
          language: 'en',
          thinking: false,
          client: HttpLlmClient(
            MockClient((request) async {
              sent = jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {
                        'content':
                            '{"reply": true, "reason": "wants the tent"}',
                      },
                      'finish_reason': 'stop',
                    },
                  ],
                }),
                200,
              );
            }),
          ),
        );
        expect(sent['reasoning_effort'], 'low');
        expect(verdict?.needsReply, isTrue);
      },
    );

    test('a timeout is no answer', () async {
      final verdict = await checkReplyNeeded(
        baseUrl: 'http://llm.local/v1',
        model: 'qwen',
        transcript: transcript,
        language: 'en',
        timeout: const Duration(milliseconds: 10),
        client: HttpLlmClient(
          MockClient((_) => Completer<http.Response>().future),
        ),
      );
      expect(verdict, isNull);
    });

    test('no model, no request', () async {
      var calls = 0;
      final verdict = await checkReplyNeeded(
        baseUrl: '',
        model: 'qwen',
        transcript: transcript,
        language: 'en',
        client: HttpLlmClient(
          MockClient((_) async {
            calls++;
            return completion('yes');
          }),
        ),
      );
      expect(verdict, isNull);
      expect(calls, 0);
    });
  });
}
