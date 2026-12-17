/// Voice messages transcribed on arrival, for the AI features, and by a tap —
/// through every kind of transcription source — and the gates around them:
/// the "automatically" switch, transcription being set up at all, and the
/// networks kept away from it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/transcription_service.dart';
import 'package:weft/services/ai/conversation_context.dart';
import 'package:weft/services/ai/voice_transcripts.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

/// A transcription source that answers from a function and counts calls.
class _FakeProvider implements TranscriptionProvider {
  _FakeProvider(this.answer);

  final Future<Transcript> Function(TranscriptionRequest request) answer;
  final List<TranscriptionRequest> requests = [];

  @override
  String get id => 'local-whisper';

  @override
  String get displayName => id;

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) {
    requests.add(request);
    return answer(request);
  }

  @override
  void dispose() {}
}

WeftMessage _voice(
  String id, {
  ChatNetwork network = ChatNetwork.telegram,
  bool own = false,
  DateTime? at,
  String? transcript,
}) => WeftMessage(
  eventId: id,
  roomId: '!room:example.org',
  network: network,
  senderId: own ? '@me:example.org' : '@ana:example.org',
  senderName: own ? 'Me' : 'Ana',
  timestamp: at ?? DateTime.now(),
  kind: MessageKind.voice,
  isOwn: own,
  body: 'Voice message',
  transcript: transcript,
);

WeftMessage _text(String id, String body, {DateTime? at}) => WeftMessage(
  eventId: id,
  roomId: '!room:example.org',
  network: ChatNetwork.telegram,
  senderId: '@ana:example.org',
  senderName: 'Ana',
  timestamp: at ?? DateTime.now(),
  kind: MessageKind.text,
  isOwn: false,
  body: body,
);

void main() {
  late WeftStores stores;

  setUp(() {
    stores = WeftStores.inMemory();
  });

  tearDown(() => stores.dispose());

  Future<ProviderContainer> containerWith(
    TranscriptionProvider? provider, {
    bool auto = false,
    String audioName = 'Voice message',
    String mimeType = 'audio/ogg; codecs=opus',
  }) async {
    stores.settings.setBool(WeftSettings.transcriptionAutoRun, value: auto);
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        storesBootstrapProvider.overrideWith((ref) async => stores),
        transcriptionProviderProvider.overrideWith((ref) async => provider),
        voiceAudioProvider.overrideWithValue(
          (message) async => (
            bytes: Uint8List.fromList(List.filled(32, 1)),
            name: audioName,
            mimeType: mimeType,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(storesBootstrapProvider.future);
    return container;
  }

  Future<Transcript> says(String text, {String provider = 'local-whisper'}) =>
      Future.value(Transcript(text: text, provider: provider));

  group('sources', () {
    test('a LiteLLM-style server gets the clip with a usable filename and '
        'its words reach the AI context', () async {
      late String body;
      final server = OpenAiCompatibleTranscriptionProvider(
        baseUrl: Uri.parse('https://litellm.example'),
        model: 'cohere-transcribe-2',
        httpClient: MockClient((request) async {
          body = utf8.decode(request.bodyBytes, allowMalformed: true);
          return http.Response(
            jsonEncode({
              'text': 'Wir treffen uns morgen um 8 Uhr am Bahnhof.',
              'usage': {'type': 'duration', 'seconds': 3.5},
              'language': 'en',
              'duration': 3.5,
            }),
            200,
          );
        }),
      );
      final container = await containerWith(server, auto: true);
      final service = container.read(transcriptionServiceProvider);
      final voice = _voice(r'$v1');

      await service.onArrival(voice);

      expect(body, contains('filename="Voice message.ogg"'));
      expect(body, contains('cohere-transcribe-2'));
      final lines = transcriptLinesFor(
        withTranscripts([voice], service.textOf),
      );
      expect(lines.single, 'Ana: Wir treffen uns morgen um 8 Uhr am Bahnhof.');
    });

    test('an on-device model is used the same way', () async {
      final local = _FakeProvider((_) => says('running late'));
      final container = await containerWith(local, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice(r'$v1'));

      expect(local.requests, hasLength(1));
      expect(service.textOf(_voice(r'$v1')), 'running late');
    });
  });

  group('on arrival', () {
    test('transcribes and stores the transcript when switched on', () async {
      final provider = _FakeProvider((_) => says('see you at eight'));
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice(r'$v1'));

      expect(
        stores.transcripts.byEvent(r'$v1', '!room:example.org')?.text,
        'see you at eight',
      );
    });

    test('does nothing while "automatically" is off', () async {
      final provider = _FakeProvider((_) => says('x'));
      final container = await containerWith(provider);
      await container.read(transcriptionServiceProvider).onArrival(_voice('a'));
      expect(provider.requests, isEmpty);
    });

    test('skips own messages and history from the first sync', () async {
      final provider = _FakeProvider((_) => says('x'));
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice('own', own: true));
      await service.onArrival(
        _voice(
          'old',
          at: DateTime.now().subtract(
            kAutoTranscribeWindow + const Duration(minutes: 1),
          ),
        ),
      );

      expect(provider.requests, isEmpty);
    });

    test(
      'a failure is kept for the bubble and not retried by itself',
      () async {
        final provider = _FakeProvider(
          (_) => Future.error(
            const TranscriptionException(
              'The transcription endpoint refused the request',
            ),
          ),
        );
        final container = await containerWith(provider, auto: true);
        final service = container.read(transcriptionServiceProvider);
        final voice = _voice(r'$v1');

        await service.onArrival(voice);
        await service.onArrival(voice);

        expect(provider.requests, hasLength(1));
        expect(service.failure(r'$v1')?.message, contains('refused'));
        expect(service.isTranscribing(r'$v1'), isFalse);
      },
    );

    test('a language no on-device model knows is kept as such', () async {
      // Cohere Nano picked, no Whisper installed, a Hindi voice message.
      final router = LanguageRoutingProvider(
        primary: _FakeProvider((_) => says('never')),
        primaryLanguages: const {'de', 'en'},
        defaultLanguage: 'hi',
      );
      final container = await containerWith(router, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice(r'$v1'));

      final failure = service.failure(r'$v1');
      expect(failure?.unsupportedLanguage, 'hi');
      expect(failure?.retryable, isFalse);
    });

    test('a retry by tap clears the failure', () async {
      var fail = true;
      final provider = _FakeProvider(
        (_) => fail
            ? Future.error(const TranscriptionException('offline'))
            : says('it worked'),
      );
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);
      final voice = _voice(r'$v1');

      await service.onArrival(voice);
      expect(service.failure(r'$v1'), isNotNull);

      fail = false;
      final transcript = await service.transcribe(voice);

      expect(transcript.text, 'it worked');
      expect(service.failure(r'$v1'), isNull);
    });

    test('nothing set up to transcribe is kept as such, by tap', () async {
      final container = await containerWith(null);
      final service = container.read(transcriptionServiceProvider);

      await expectLater(
        service.transcribe(_voice(r'$v1')),
        throwsA(isA<TranscriptionNotSetUp>()),
      );

      final failure = service.failure(r'$v1');
      expect(failure?.needsSetup, isTrue);
      expect(failure?.retryable, isFalse);

      service.forgetFailure(r'$v1');
      expect(service.failure(r'$v1'), isNull);
    });

    test('a model that is not downloaded needs setting up too', () async {
      final provider = _FakeProvider(
        (_) => Future.error(
          const TranscriptionNotSetUp('The on-device model is not installed.'),
        ),
      );
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice(r'$v1'));

      final failure = service.failure(r'$v1');
      expect(failure?.needsSetup, isTrue);
      expect(failure?.retryable, isFalse);
    });

    test('other failures do not ask to be set up', () async {
      final provider = _FakeProvider(
        (_) => Future.error(const TranscriptionException('refused')),
      );
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice(r'$v1'));

      expect(service.failure(r'$v1')?.needsSetup, isFalse);
    });
  });

  group('for AI features', () {
    test('transcribes the newest voice note before a prompt', () async {
      final provider = _FakeProvider((_) => says('can you bring the keys'));
      // "Automatically" is off: an AI feature about to answer still hears it.
      final container = await containerWith(provider);
      final service = container.read(transcriptionServiceProvider);
      final conversation = [
        _text(
          't1',
          'hi',
          at: DateTime.now().subtract(const Duration(minutes: 2)),
        ),
        _voice('v1'),
      ];

      final heard = await heardMessages(service, conversation);

      expect(transcriptLinesFor(heard), [
        'Ana: hi',
        'Ana: can you bring the keys',
      ]);
    });

    test(
      'joins a transcription already running instead of sending twice',
      () async {
        final gate = Completer<Transcript>();
        final provider = _FakeProvider((_) => gate.future);
        final container = await containerWith(provider, auto: true);
        final service = container.read(transcriptionServiceProvider);
        final voice = _voice('v1');

        final arriving = service.onArrival(voice);
        await pumpEventQueue();
        final prompt = heardMessages(service, [voice]);
        await pumpEventQueue();
        gate.complete(const Transcript(text: 'on my way', provider: 'x'));
        await arriving;

        expect(transcriptLinesFor(await prompt), ['Ana: on my way']);
        expect(provider.requests, hasLength(1));
      },
    );

    test('waits at most the given time, then goes on without it', () async {
      final gate = Completer<Transcript>();
      final provider = _FakeProvider((_) => gate.future);
      final container = await containerWith(provider);
      final service = container.read(transcriptionServiceProvider);

      final heard = await heardMessages(service, [
        _voice('v1'),
      ], wait: const Duration(milliseconds: 20));

      expect(transcriptLinesFor(heard), ['Ana: [voice message]']);
      gate.complete(const Transcript(text: 'late words', provider: 'x'));
      await pumpEventQueue();
      expect(service.textOf(_voice('v1')), 'late words');
    });

    test('sends nothing while transcription is off', () async {
      final container = await containerWith(null);
      final service = container.read(transcriptionServiceProvider);

      final heard = await heardMessages(service, [_voice('v1')]);

      expect(transcriptLinesFor(heard), ['Ana: [voice message]']);
    });

    test(
      'a stored transcript is attached without transcribing again',
      () async {
        stores.transcripts.save(
          const StoredTranscript(
            eventId: 'v1',
            roomId: '!room:example.org',
            text: 'from last week',
            provider: 'openai-compatible',
          ),
        );
        final provider = _FakeProvider((_) => says('should not be asked'));
        final container = await containerWith(provider);
        final service = container.read(transcriptionServiceProvider);

        final heard = await heardMessages(service, [_voice('v1')]);

        expect(transcriptLinesFor(heard), ['Ana: from last week']);
        expect(provider.requests, isEmpty);
      },
    );

    test('only the newest voice notes are transcribed for a prompt', () async {
      final provider = _FakeProvider((r) => says('words'));
      final container = await containerWith(provider);
      final service = container.read(transcriptionServiceProvider);
      final now = DateTime.now();
      final conversation = [
        for (var i = 0; i < 5; i++)
          _voice('v$i', at: now.subtract(Duration(minutes: 10 - i))),
      ];

      await service.transcribeRecent(conversation);

      expect(provider.requests, hasLength(kAiVoicesPerPrompt));
    });
  });

  group('excluded networks', () {
    test('are never transcribed: on arrival, for AI or by tap', () async {
      setTranscriptionExcludedNetworks(stores.settings, {'whatsapp'});
      final provider = _FakeProvider((_) => says('private'));
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);
      final voice = _voice('v1', network: ChatNetwork.whatsapp);

      await service.onArrival(voice);
      final heard = await heardMessages(service, [voice]);

      expect(provider.requests, isEmpty);
      expect(transcriptLinesFor(heard), ['Ana: [voice message]']);
      expect(service.excludes(voice), isTrue);
      await expectLater(
        service.transcribe(voice),
        throwsA(isA<TranscriptionException>()),
      );
      expect(provider.requests, isEmpty);
    });

    test('other networks still are', () async {
      setTranscriptionExcludedNetworks(stores.settings, {'whatsapp'});
      final provider = _FakeProvider((_) => says('fine'));
      final container = await containerWith(provider, auto: true);
      final service = container.read(transcriptionServiceProvider);

      await service.onArrival(_voice('v1'));

      expect(provider.requests, hasLength(1));
    });

    test('are stored as a list and read back', () {
      setTranscriptionExcludedNetworks(stores.settings, {'signal', 'whatsapp'});
      expect(transcriptionExcludedNetworks(stores.settings), {
        'signal',
        'whatsapp',
      });
      setTranscriptionExcludedNetworks(stores.settings, {});
      expect(transcriptionExcludedNetworks(stores.settings), isEmpty);
      expect(
        stores.settings.getString(WeftSettings.transcriptionExcludedNetworks),
        isNull,
      );
    });
  });

  test('a provider replaced mid-request does not break the request', () async {
    // Settings changes rebuild the provider; the shared client must survive.
    final gate = Completer<http.Response>();
    final shared = MockClient((_) => gate.future);
    final first = OpenAiCompatibleTranscriptionProvider(
      baseUrl: Uri.parse('https://litellm.example/v1'),
      httpClient: shared,
    );
    final running = first.transcribe(
      TranscriptionRequest(audio: Uint8List(4), filename: 'voice.ogg'),
    );
    first.dispose();
    gate.complete(http.Response(jsonEncode({'text': 'still here'}), 200));
    expect((await running).text, 'still here');
  });
}
