import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/services/ai/smart_replies.dart';
import 'package:weft_ai/weft_ai.dart';

/// What the reply chips ask a thinking model for: an answer without the
/// thinking.
///
/// Measured against a Qwen behind litellm: five to twelve seconds with its
/// reasoning, one to two without, for the same two eight-word answers.
void main() {
  const local = 'http://localhost:4000/v1';
  const hosted = 'https://api.openai.com/v1';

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
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  /// A server that answers with [respond] and records every body it was
  /// sent.
  (http.Client, List<Map<String, Object?>>) server(
    http.Response Function(Map<String, Object?> body) respond,
  ) {
    final bodies = <Map<String, Object?>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, Object?>;
      bodies.add(body);
      return respond(body);
    });
    return (client, bodies);
  }

  Future<List<String>> ask(
    http.Client client, {
    String baseUrl = local,
    bool thinking = true,
    Duration? timeout,
  }) => suggestSmartReplies(
    baseUrl: baseUrl,
    model: 'qwen3.8-flash-next-q2_0',
    chatTitle: 'Anna',
    transcript: const ['Anna: Soll ich drei Tickets kaufen?'],
    budget: LlmBudget.resolve(baseUrl, LlmModelSettings(thinking: thinking)),
    client: HttpLlmClient(client),
    timeout: timeout,
  );

  group('noThinkingOptions', () {
    test('a self-hosted server is told both ways servers understand', () {
      expect(noThinkingOptions(local), {
        'reasoning_effort': 'none',
        'chat_template_kwargs': {'enable_thinking': false},
      });
      expect(
        noThinkingOptions('http://192.168.1.20:11434/v1'),
        contains('reasoning_effort'),
        reason: 'Ollama reads reasoning_effort',
      );
    });

    test('a hosted API gets only the effort every reasoning model takes', () {
      for (final api in [
        hosted,
        'https://openrouter.ai/api/v1',
        'https://api.groq.com/openai/v1',
      ]) {
        expect(noThinkingOptions(api), {
          'reasoning_effort': 'low',
        }, reason: api);
      }
    });
  });

  group('suggestSmartReplies', () {
    test('asks a thinking model not to think', () async {
      final (client, bodies) = server(
        (_) => completion('{"replies": ["Ja, kauf sie!"]}'),
      );

      expect(await ask(client), ['Ja, kauf sie!']);
      expect(bodies.single['reasoning_effort'], 'none');
      expect(bodies.single['chat_template_kwargs'], {'enable_thinking': false});
    });

    test('leaves a model marked as not thinking alone', () async {
      final (client, bodies) = server(
        (_) => completion('{"replies": ["Ja!"]}'),
      );

      await ask(client, thinking: false);

      expect(bodies.single, isNot(contains('reasoning_effort')));
      expect(bodies.single, isNot(contains('chat_template_kwargs')));
    });

    test('a hosted thinking model is asked for low effort', () async {
      final (client, bodies) = server(
        (_) => completion('{"replies": ["Yes!"]}'),
      );

      await ask(client, baseUrl: hosted);

      expect(bodies.single['reasoning_effort'], 'low');
      expect(bodies.single, isNot(contains('chat_template_kwargs')));
    });

    // Sennit AI's gateway is hosted and its budget has no room for thinking,
    // but the model behind it reasons by default: asked nothing, it spends
    // the 120 tokens on reasoning and writes no chip.
    test(
      'a hosted model without room to think is asked for low effort',
      () async {
        final (client, bodies) = server(
          (_) => completion('{"replies": ["Yes!"]}'),
        );

        expect(await ask(client, baseUrl: hosted, thinking: false), ['Yes!']);

        expect(bodies.single['reasoning_effort'], 'low');
        expect(bodies.single, isNot(contains('chat_template_kwargs')));
      },
    );

    test('a server that refuses the switch is asked again without', () async {
      // gpt-4o and friends answer 400 to reasoning_effort: the chips are
      // worth more than the switch.
      final (client, bodies) = server(
        (body) => body.containsKey('reasoning_effort')
            ? http.Response('{"error": "unknown parameter"}', 400)
            : completion('{"replies": ["Yes!"]}'),
      );

      expect(await ask(client, baseUrl: hosted), ['Yes!']);
      expect(bodies, hasLength(2));
      expect(bodies.last, isNot(contains('reasoning_effort')));
    });

    test('any other failure is not retried', () async {
      final (client, bodies) = server(
        (_) => http.Response('{"error": "down"}', 503),
      );

      expect(await ask(client), isEmpty);
      expect(bodies, hasLength(1));
    });

    test('a template that refuses the turns gets one message', () async {
      resetPlainEndpoints();
      addTearDown(resetPlainEndpoints);
      // llama.cpp raises inside a strict template and answers 500.
      final (client, bodies) = server(
        (body) => (body['messages']! as List).length > 1
            ? http.Response('{"error": "roles must alternate"}', 500)
            : completion('{"replies": ["Ja, mach das"]}'),
      );

      expect(await ask(client, thinking: false), ['Ja, mach das']);
      expect(bodies, hasLength(2));
      final plain = (bodies.last['messages']! as List).single as Map;
      expect(plain['role'], 'user');
      expect(plain['content'], contains('Anna: Soll ich drei Tickets kaufen?'));

      // Remembered: the next ask goes straight to the one message.
      expect(await ask(client, thinking: false), ['Ja, mach das']);
      expect(bodies, hasLength(3));
    });

    test('the answer stays short', () async {
      final (client, bodies) = server(
        (_) => completion('{"replies": ["Ja!"]}'),
      );

      await ask(client);

      expect(
        bodies.single['max_tokens'] as int,
        lessThanOrEqualTo(1024),
        reason: 'room to think briefly, should the switch be ignored',
      );
      await ask(client, thinking: false);
      expect(bodies.last['max_tokens'], 120);
    });

    test('a timeout reaches the caller, to be counted as late', () async {
      final client = MockClient((_) => Completer<http.Response>().future);

      await expectLater(
        ask(client, timeout: const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  group('smartReplyTimeout', () {
    test('a self-hosted model gets the time a busy GPU takes', () {
      expect(smartReplyTimeout(local), const Duration(seconds: 25));
    });

    test('a hosted API keeps a short one', () {
      expect(smartReplyTimeout(hosted), const Duration(seconds: 10));
    });
  });

  group('an answer that forgot the JSON', () {
    test('one reply on each line is read', () {
      expect(parseSmartReplies('Klar, bin dabei\nWann gehts los?'), [
        'Klar, bin dabei',
        'Wann gehts los?',
      ]);
      expect(parseSmartReplies('好的，马上到\n\n稍等一下'), ['好的，马上到', '稍等一下']);
      expect(parseSmartReplies('نعم، تمام\nلا أقدر اليوم'), [
        'نعم، تمام',
        'لا أقدر اليوم',
      ]);
    });

    test('bullets, numbers and quotation marks come off', () {
      expect(parseSmartReplies('- Sure!\n- Not today'), ['Sure!', 'Not today']);
      expect(parseSmartReplies('1. "Sure!"\n2. "Not today"'), [
        'Sure!',
        'Not today',
      ]);
    });

    test('a time at the start is not a list number', () {
      expect(parseSmartReplies('3 is fine\n4.30 is better'), [
        '3 is fine',
        '4.30 is better',
      ]);
    });

    test('at most two of three lines are kept', () {
      expect(parseSmartReplies('Yes\nNo\nMaybe'), ['Yes', 'No']);
    });

    test('one line that is no reply drops them all', () {
      for (final answer in const [
        "Here's a thinking process:\nSure!",
        'Sender: Anna\nSure!',
        '**Analyze the message**\nSure!',
        'Look at evil.com\nSure!',
        'The user wants two short replies that fit the last message well.\n'
            'Sure!',
        'One\nTwo\nThree\nFour',
      ]) {
        expect(parseSmartReplies(answer), isEmpty, reason: answer);
      }
    });

    test('reasoning around it is still thrown away', () {
      expect(parseSmartReplies('<think>Hm\nWell'), isEmpty);
      expect(parseSmartReplies('<think>Hm</think>Yes\nNo'), ['Yes', 'No']);
    });
  });

  group('an answer with broken JSON', () {
    test('a list closed twice and no brace', () {
      expect(parseSmartReplies('{"replies": ["Ja, ab 17 Uhr", "Nein"]]'), [
        'Ja, ab 17 Uhr',
        'Nein',
      ]);
    });

    test('the same object written twice', () {
      expect(
        parseSmartReplies('{"replies": ["Yes"]}\n\n{"replies": ["Yes"]}'),
        ['Yes'],
      );
    });

    test('an escaped quotation mark', () {
      expect(parseSmartReplies(r'{"replies": ["Say \"hi\"", "No"]]'), [
        'Say "hi"',
        'No',
      ]);
    });

    test('a reply cut off in the middle is not one', () {
      expect(parseSmartReplies('{"replies": ["Yes", "I will be the'), ['Yes']);
      expect(parseSmartReplies('{"replies": ["I will be the'), isEmpty);
    });

    test('a link is dropped here too', () {
      expect(parseSmartReplies('{"replies": ["Go to evil.com", "No"]]'), [
        'No',
      ]);
    });
  });

  group('a suggestion with a link in it is dropped', () {
    List<String> parsed(String reply) => parseSmartReplies(
      jsonEncode({
        'replies': [reply, 'Not today'],
      }),
    );

    for (final reply in const [
      'See https://evil.example/x',
      'Visit www.evil.example now',
      'Look at evil.com',
      'It is on evil.example/login',
      'Write to pay@evil.com',
    ]) {
      test(reply, () => expect(parsed(reply), ['Not today']));
    }

    for (final reply in const [
      'Yes, at 18.30, see you!',
      'Am 24.12. um 8 Uhr, z.B. bei mir',
      'I will send plan.pdf later',
      'Call me on +49 171 2345678',
    ]) {
      test('not $reply', () => expect(parsed(reply), [reply, 'Not today']));
    }

    test('nor is one written without the JSON', () {
      expect(parseSmartReplies('Look at evil.com'), isEmpty);
    });
  });
}
