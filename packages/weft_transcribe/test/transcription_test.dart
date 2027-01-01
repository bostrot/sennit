import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

void main() {
  final request = TranscriptionRequest(
    audio: Uint8List.fromList(List.filled(64, 7)),
    filename: 'voice.ogg',
  );

  group('OpenAI-compatible provider', () {
    test('posts multipart audio and parses verbose_json', () async {
      late http.BaseRequest captured;
      final client = MockClient((r) async {
        captured = r;
        return http.Response(
          jsonEncode({
            'text': ' are we still on for Thursday ',
            'language': 'english',
            'duration': 8.4,
          }),
          200,
        );
      });

      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        apiKey: 'secret',
        httpClient: client,
      );

      final transcript = await provider.transcribe(request);

      expect(captured.url.path, '/v1/audio/transcriptions');
      expect(captured.headers['authorization'], 'Bearer secret');
      expect(transcript.text, 'are we still on for Thursday');
      expect(transcript.language, 'english');
      expect(transcript.durationMs, 8400);
      expect(transcript.provider, 'openai-compatible');
    });

    test('tolerates a base URL with a trailing slash', () async {
      late Uri url;
      final client = MockClient((r) async {
        url = r.url;
        return http.Response(jsonEncode({'text': 'ok'}), 200);
      });

      await OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1/'),
        httpClient: client,
      ).transcribe(request);

      expect(url.path, '/v1/audio/transcriptions');
    });

    test('passes a language hint when given, and omits it otherwise', () async {
      var body = '';
      final client = MockClient((r) async {
        body = await _bodyOf(r);
        return http.Response(jsonEncode({'text': 'ok'}), 200);
      });

      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        httpClient: client,
      );

      await provider.transcribe(request);
      expect(
        body,
        isNot(contains('name="language"')),
        reason: 'no hint should mean auto-detect',
      );

      await provider.transcribe(
        TranscriptionRequest(
          audio: request.audio,
          filename: request.filename,
          languageHint: 'de',
        ),
      );
      expect(body, contains('name="language"'));
    });

    test('accepts a plain-text response from a simpler server', () async {
      final client = MockClient(
        (_) async => http.Response(jsonEncode('just the words'), 200),
      );

      final transcript = await OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        httpClient: client,
      ).transcribe(request);

      expect(transcript.text, 'just the words');
    });

    group('failures', () {
      Future<TranscriptionException> failWith(int status) async {
        final client = MockClient((_) async => http.Response('nope', status));
        try {
          await OpenAiCompatibleTranscriptionProvider(
            baseUrl: Uri.parse('http://localhost:9000/v1'),
            httpClient: client,
          ).transcribe(request);
          fail('expected a TranscriptionException for $status');
        } on TranscriptionException catch (e) {
          return e;
        }
      }

      test('a rejected key is not retryable', () async {
        final error = await failWith(401);
        expect(
          error.retryable,
          isFalse,
          reason: 'retrying a bad key just burns quota',
        );
        expect(error.message, contains('API key'));
      });

      test('a wrong URL says so plainly', () async {
        expect((await failWith(404)).message, contains('base URL'));
      });

      test('rate limits and server errors are retryable', () async {
        expect((await failWith(429)).retryable, isTrue);
        expect((await failWith(503)).retryable, isTrue);
      });

      test('an unreachable endpoint is retryable', () async {
        final client = MockClient((_) async => throw const _NetworkDown());
        try {
          await OpenAiCompatibleTranscriptionProvider(
            baseUrl: Uri.parse('http://localhost:9000/v1'),
            httpClient: client,
          ).transcribe(request);
          fail('expected a TranscriptionException');
        } on TranscriptionException catch (e) {
          expect(e.retryable, isTrue);
        }
      });

      test('a malformed body is reported, not cast-crashed', () async {
        final client = MockClient(
          (_) async => http.Response(jsonEncode({'nope': 1}), 200),
        );
        expect(
          () => OpenAiCompatibleTranscriptionProvider(
            baseUrl: Uri.parse('http://localhost:9000/v1'),
            httpClient: client,
          ).transcribe(request),
          throwsA(isA<TranscriptionException>()),
        );
      });
    });
  });

  group('OpenAI itself', () {
    /// Answers like OpenAI: the plain format, with the languages it heard.
    http.Response heard(List<String> codes) => http.Response(
      jsonEncode({
        'text': ' Bis Donnerstag ',
        'languages': [
          for (final code in codes) {'code': code},
        ],
        'usage': {'type': 'duration', 'seconds': 3},
      }),
      200,
    );

    /// The multipart fields of each request, by name.
    Map<String, String> fieldsOf(String body) => {
      for (final m in RegExp(
        r'name="([^"]+)"\r\n\r\n([^\r]*)\r\n',
      ).allMatches(body))
        m.group(1)!: m.group(2)!,
    };

    Future<(Transcript, List<Map<String, String>>)> ask(
      http.Response Function(Map<String, String> fields) answer, {
      String url = 'https://api.openai.com/v1',
      String model = '',
      String? language,
      int times = 1,
    }) async {
      final asked = <Map<String, String>>[];
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse(url),
        model: model,
        httpClient: MockClient((r) async {
          asked.add(fieldsOf(await _bodyOf(r)));
          return answer(asked.last);
        }),
      );
      late Transcript transcript;
      for (var i = 0; i < times; i++) {
        transcript = await provider.transcribe(
          TranscriptionRequest(
            audio: Uint8List(8),
            filename: 'voice.ogg',
            languageHint: language,
          ),
        );
      }
      return (transcript, asked);
    }

    test('no model named: gpt-transcribe, in the format it speaks', () async {
      final (transcript, asked) = await ask((_) => heard(['de', 'en']));
      expect(asked.single['model'], 'gpt-transcribe');
      expect(asked.single['response_format'], 'json');
      expect(asked.single, isNot(contains('language')));
      expect(transcript.text, 'Bis Donnerstag');
      expect(transcript.language, 'de');
    });

    test('no language heard is no language, not an error', () async {
      final (transcript, _) = await ask((_) => heard([]));
      expect(transcript.language, isNull);
    });

    test('the language goes out as the list gpt-transcribe takes', () async {
      final (transcript, asked) = await ask(
        (_) => heard(['de']),
        language: 'de',
      );
      expect(asked.single['languages[]'], 'de');
      expect(asked.single, isNot(contains('language')));
      expect(transcript.language, 'de');
    });

    test('a saved whisper-1 is used for as long as OpenAI has it', () async {
      final (transcript, asked) = await ask(
        (_) => http.Response(
          jsonEncode({'text': 'hello', 'language': 'english'}),
          200,
        ),
        model: 'whisper-1',
      );
      expect(asked.single['model'], 'whisper-1');
      expect(asked.single['response_format'], 'verbose_json');
      expect(transcript.text, 'hello');
    });

    test('and once it is gone, gpt-transcribe takes over', () async {
      final (transcript, asked) = await ask(
        (fields) => fields['model'] == 'whisper-1'
            ? http.Response(
                jsonEncode({
                  'error': {
                    'message': 'The model `whisper-1` has been deprecated',
                    'code': 'model_not_found',
                  },
                }),
                404,
              )
            : heard(['de']),
        model: 'whisper-1',
        times: 2,
      );
      expect(transcript.text, 'Bis Donnerstag');
      // The refusal is remembered: the second clip is uploaded once.
      expect(
        [for (final fields in asked) fields['model']],
        ['whisper-1', 'gpt-transcribe', 'gpt-transcribe'],
      );
    });

    test('a self-hosted server keeps whisper-1, gone or not', () async {
      final (_, asked) = await ask(
        (_) => http.Response(jsonEncode({'text': 'hello'}), 200),
        url: 'http://localhost:9000/v1',
        language: 'de',
      );
      expect(asked.single['model'], 'whisper-1');
      expect(asked.single['language'], 'de');
      await expectLater(
        ask(
          (_) => http.Response('{"error": {"code": "model_not_found"}}', 404),
          url: 'http://localhost:9000/v1',
        ),
        throwsA(isA<TranscriptionException>()),
      );
    });

    test('only OpenAI is OpenAI', () {
      String of(String url) => defaultTranscriptionModel(Uri.tryParse(url));
      expect(of('https://api.openai.com/v1'), 'gpt-transcribe');
      expect(of('https://eu.api.openai.com/v1'), 'gpt-transcribe');
      expect(of('https://api.openai.com.example.org/v1'), 'whisper-1');
      expect(of('https://openai.example.org/v1'), 'whisper-1');
      expect(of(''), 'whisper-1');
    });
  });

  group('Deepgram provider', () {
    test('Nova-3 where it knows the language, Nova-2 elsewhere', () async {
      Future<String?> modelFor(String? language, {String saved = ''}) async {
        String? asked;
        await buildTranscriptionProvider(
          TranscriptionSettings(
            enabled: true,
            backend: TranscriptionBackend.deepgram,
            model: saved,
          ),
          apiKey: 'k',
          httpClient: MockClient((r) async {
            asked = r.url.queryParameters['model'];
            return http.Response(
              jsonEncode({
                'results': {
                  'channels': [
                    {
                      'alternatives': [
                        {'transcript': 'ok'},
                      ],
                    },
                  ],
                },
              }),
              200,
            );
          }),
        )!.transcribe(
          TranscriptionRequest(
            audio: Uint8List(8),
            filename: 'voice.ogg',
            languageHint: language,
          ),
        );
        return asked;
      }

      expect(await modelFor(null), 'nova-3');
      expect(await modelFor('de-AT'), 'nova-3');
      expect(await modelFor('hi'), 'nova-3');
      expect(await modelFor('eo'), 'nova-2');
      // What older versions saved for an untouched field, and a real choice.
      expect(await modelFor('de', saved: 'whisper-1'), 'nova-3');
      expect(await modelFor('de', saved: 'nova-2-meeting'), 'nova-2-meeting');
    });

    test('posts a raw body and reads the nested transcript', () async {
      late http.BaseRequest captured;
      final client = MockClient((r) async {
        captured = r;
        return http.Response(
          jsonEncode({
            'results': {
              'channels': [
                {
                  'detected_language': 'de',
                  'alternatives': [
                    {'transcript': 'bis Donnerstag', 'confidence': 0.97},
                  ],
                },
              ],
            },
          }),
          200,
        );
      });

      final transcript = await DeepgramTranscriptionProvider(
        apiKey: 'dg-key',
        httpClient: client,
      ).transcribe(request);

      expect(captured.headers['authorization'], 'Token dg-key');
      expect(captured.url.queryParameters['detect_language'], 'true');
      expect(transcript.text, 'bis Donnerstag');
      expect(transcript.language, 'de');
      expect(transcript.confidence, closeTo(0.97, 1e-9));
    });

    test('reports a shape change instead of crashing', () async {
      final client = MockClient(
        (_) async => http.Response(jsonEncode({'results': {}}), 200),
      );

      expect(
        () => DeepgramTranscriptionProvider(
          apiKey: 'k',
          httpClient: client,
        ).transcribe(request),
        throwsA(isA<TranscriptionException>()),
      );
    });
  });

  group('TranscriptionSettings', () {
    test('is unusable until enabled and configured', () {
      const off = TranscriptionSettings();
      expect(off.isUsable, isFalse, reason: 'must be off by default');

      const enabledWithoutUrl = TranscriptionSettings(enabled: true);
      expect(enabledWithoutUrl.isUsable, isFalse);

      const configured = TranscriptionSettings(
        enabled: true,
        baseUrl: 'http://localhost:9000/v1',
      );
      expect(configured.isUsable, isTrue);
    });

    test('excluded networks are never sent, even when enabled', () {
      const settings = TranscriptionSettings(
        enabled: true,
        baseUrl: 'http://localhost:9000/v1',
        excludedNetworks: {'signal'},
      );

      expect(settings.allows('whatsapp'), isTrue);
      expect(settings.allows('signal'), isFalse);
    });

    test('builds the right provider, or none', () {
      expect(buildTranscriptionProvider(const TranscriptionSettings()), isNull);

      final openAi = buildTranscriptionProvider(
        const TranscriptionSettings(
          enabled: true,
          baseUrl: 'http://localhost:9000/v1',
        ),
      );
      expect(openAi, isA<OpenAiCompatibleTranscriptionProvider>());

      final deepgram = buildTranscriptionProvider(
        const TranscriptionSettings(
          enabled: true,
          backend: TranscriptionBackend.deepgram,
        ),
        apiKey: 'dg',
      );
      expect(deepgram, isA<DeepgramTranscriptionProvider>());

      // Deepgram without a key cannot work, so it must not be built.
      expect(
        buildTranscriptionProvider(
          const TranscriptionSettings(
            enabled: true,
            backend: TranscriptionBackend.deepgram,
          ),
        ),
        isNull,
      );
    });

    test('rejects a base URL that is not a URL', () {
      const settings = TranscriptionSettings(
        enabled: true,
        baseUrl: 'not a url',
      );
      expect(settings.isUsable, isFalse);
    });
  });

  // The shape a LiteLLM proxy answers with for an OpenAI-compatible
  // transcription model, as observed live: verbose_json with usage, a
  // language field that says "en" whatever was spoken unless one was asked
  // for, and the proxy's error envelope on failure.
  group('LiteLLM-shaped endpoint', () {
    Map<String, Object?> litellmOk(String text, {String language = 'en'}) => {
      'text': text,
      'usage': {'type': 'duration', 'seconds': 3.56},
      'language': language,
      'duration': 3.56,
      'words': null,
      'segments': [
        {'id': null, 'start': 0.0, 'end': 3.56, 'text': text},
      ],
    };

    for (final base in [
      'https://litellm.example/v1',
      'https://litellm.example/v1/',
      'https://litellm.example',
      'https://litellm.example/',
      'https://litellm.example/v1/audio/transcriptions',
    ]) {
      test('posts to the transcription path for "$base"', () async {
        late Uri url;
        final provider = OpenAiCompatibleTranscriptionProvider(
          baseUrl: Uri.parse(base),
          model: 'cohere-transcribe-2',
          httpClient: MockClient((r) async {
            url = r.url;
            return http.Response(jsonEncode(litellmOk('Hallo')), 200);
          }),
        );
        await provider.transcribe(request);
        expect(url.path, endsWith('/audio/transcriptions'));
        expect(url.path, isNot(contains('//')));
        expect(
          url.path.split('/audio/transcriptions').length,
          2,
          reason: 'the path is added once',
        );
      });
    }

    test('sends the model name and keeps the asked-for language', () async {
      late String body;
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('https://litellm.example/v1'),
        model: 'cohere-transcribe-2',
        httpClient: MockClient((r) async {
          body = await _bodyOf(r);
          return http.Response(
            jsonEncode(litellmOk('Wir treffen uns morgen')),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final transcript = await provider.transcribe(
        TranscriptionRequest(
          audio: Uint8List(8),
          filename: 'voice.ogg',
          languageHint: 'de',
        ),
      );
      expect(body, contains('cohere-transcribe-2'));
      expect(body, contains('name="language"'));
      expect(transcript.text, 'Wir treffen uns morgen');
      // The proxy said "en"; German was asked for and is what was spoken.
      expect(transcript.language, 'de');
      expect(transcript.durationMs, 3560);
    });

    test('an empty model setting falls back instead of sending ""', () async {
      late String body;
      await OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('https://litellm.example/v1'),
        model: '  ',
        httpClient: MockClient((r) async {
          body = await _bodyOf(r);
          return http.Response(jsonEncode(litellmOk('ok')), 200);
        }),
      ).transcribe(request);
      expect(body, contains('whisper-1'));
    });

    test('says what the proxy said when it refuses the model', () async {
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('https://litellm.example/v1'),
        model: 'whisper-1',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'message':
                    "The requested model 'whisper-1' is not available for "
                    'this API key',
                'type': 'key_model_access_denied',
                'code': '403',
              },
            }),
            403,
          ),
        ),
      );
      await expectLater(
        provider.transcribe(request),
        throwsA(
          isA<TranscriptionException>()
              .having((e) => e.message, 'message', contains('whisper-1'))
              .having((e) => e.message, 'message', contains('model name'))
              .having((e) => e.statusCode, 'status', 403),
        ),
      );
    });

    test('a decode failure is retryable and names the cause', () async {
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('https://litellm.example/v1'),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'message':
                    'litellm.InternalServerError: could not open/decode file',
              },
            }),
            500,
          ),
        ),
      );
      await expectLater(
        provider.transcribe(request),
        throwsA(
          isA<TranscriptionException>()
              .having((e) => e.retryable, 'retryable', isTrue)
              .having((e) => e.message, 'message', contains('decode file')),
        ),
      );
    });

    test('falls back to json when verbose_json is refused', () async {
      final formats = <String>[];
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        httpClient: MockClient((r) async {
          final body = await _bodyOf(r);
          final format = RegExp(
            r'name="response_format"\r\n\r\n(\w+)',
          ).firstMatch(body)!.group(1)!;
          formats.add(format);
          if (format == 'verbose_json') {
            return http.Response(
              jsonEncode({'detail': 'Unsupported response_format'}),
              400,
            );
          }
          return http.Response(jsonEncode({'text': 'fine'}), 200);
        }),
      );
      final transcript = await provider.transcribe(request);
      expect(formats, ['verbose_json', 'json']);
      expect(transcript.text, 'fine');
    });

    test('accepts a plain-text answer', () async {
      final provider = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        httpClient: MockClient(
          (_) async => http.Response('  just words  ', 200),
        ),
      );
      expect((await provider.transcribe(request)).text, 'just words');
    });
  });

  group('audioFilenameFor', () {
    test('keeps a name with an audio extension', () {
      expect(
        audioFilenameFor('Voice message.ogg', 'audio/ogg'),
        'Voice message.ogg',
      );
      expect(audioFilenameFor('note.m4a', 'audio/mp4'), 'note.m4a');
      expect(audioFilenameFor('clip.amr', 'audio/amr'), 'clip.amr');
    });

    test('adds the extension of the type when the name has none', () {
      // Bridged voice notes often arrive named like this.
      expect(
        audioFilenameFor('Voice message', 'audio/ogg; codecs=opus'),
        'Voice message.ogg',
      );
      expect(audioFilenameFor('', 'audio/mp4'), 'voice.m4a');
      expect(audioFilenameFor('audio', 'audio/amr'), 'audio.amr');
      expect(audioFilenameFor('voice', 'audio/aac'), 'voice.aac');
    });

    test('replaces an extension servers do not know', () {
      expect(audioFilenameFor('voice.oga', 'audio/ogg'), 'voice.ogg');
      expect(audioFilenameFor('voice.bin', 'audio/x-m4a'), 'voice.m4a');
    });

    test('an unknown type falls back to ogg', () {
      expect(audioFilenameFor('x', 'application/octet-stream'), 'x.ogg');
    });

    test('the multipart filename carries the fixed extension', () async {
      late String body;
      await OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('http://localhost:9000/v1'),
        httpClient: MockClient((r) async {
          body = await _bodyOf(r);
          return http.Response(jsonEncode({'text': 'ok'}), 200);
        }),
      ).transcribe(
        TranscriptionRequest(
          audio: Uint8List(8),
          filename: 'Voice message',
          mimeType: 'audio/ogg; codecs=opus',
        ),
      );
      expect(body, contains('filename="Voice message.ogg"'));
    });
  });

  group('serverErrorMessage', () {
    test('reads the shapes servers use', () {
      List<int> b(Object o) => utf8.encode(jsonEncode(o));
      expect(
        serverErrorMessage(
          b({
            'error': {'message': 'bad key'},
          }),
        ),
        'bad key',
      );
      expect(serverErrorMessage(b({'error': 'nope'})), 'nope');
      expect(serverErrorMessage(b({'detail': 'missing file'})), 'missing file');
      expect(serverErrorMessage(utf8.encode('plain failure')), 'plain failure');
      expect(serverErrorMessage(utf8.encode('<html>502</html>')), isNull);
      expect(serverErrorMessage(const []), isNull);
      expect(serverErrorMessage(utf8.encode('x' * 500))!.length, 200);
    });
  });
}

/// Reads a multipart body back out for assertions.
///
/// MockClient finalises the request before handing it to the handler, so what
/// arrives is a plain [http.Request] carrying the encoded multipart bytes —
/// not the [http.MultipartRequest] that was sent.
Future<String> _bodyOf(http.BaseRequest request) async {
  if (request is http.Request) {
    return utf8.decode(request.bodyBytes, allowMalformed: true);
  }
  return '';
}

class _NetworkDown implements Exception {
  const _NetworkDown();
}
