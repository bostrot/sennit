/// Pictures read for the AI features: a poster with a date becomes a
/// calendar suggestion, a photo becomes words in the reply prompts, and a
/// model that cannot see is never sent one.
///
/// The picture goes to the configured AI and nowhere else; without a model
/// that sees, the text on it is read on the device, and without that either
/// it stays a `[photo]`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/image_reader_providers.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/agenda/agenda_service.dart';
import 'package:weft/services/ai/conversation_context.dart';
import 'package:weft/services/ai/event_title.dart';
import 'package:weft/services/ai/image_reading.dart';
import 'package:weft/services/ai/llm_budget.dart';
import 'package:weft/services/ai/llm_limits.dart';

const _server = 'http://nas.local:4000/v1';

final _picture = Uint8List.fromList(List.filled(64, 7));

WeftMessage _photo({String id = r'$poster', DateTime? at, String body = ''}) =>
    WeftMessage(
      eventId: id,
      roomId: '!r:x',
      network: ChatNetwork.matrix,
      senderId: '@lea:x',
      senderName: 'Lea',
      timestamp: at ?? DateTime.now().subtract(const Duration(hours: 2)),
      kind: MessageKind.image,
      isOwn: false,
      body: body,
      attachmentName: 'IMG_2041.jpg',
      encrypted: true,
    );

String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A chat completion answering [content].
http.Response _completion(String content) => http.Response(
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

class _FakeRecognizer implements ImageTextRecognizer {
  _FakeRecognizer(this.text);

  final String? text;
  int calls = 0;

  @override
  Future<String?> recognize(Uint8List bytes) async {
    calls++;
    return text;
  }
}

ImageReader _reader({
  VisionEndpoint? vision,
  ImageTextRecognizer? recognizer,
  http.Client? client,
  List<WeftMessage>? fetched,
}) => ImageReader(
  vision: () => vision,
  bytesOf: (message) async {
    fetched?.add(message);
    return _picture;
  },
  shrink: (bytes) async => (bytes: bytes, mimeType: 'image/jpeg'),
  recognizer: recognizer,
  client: client,
);

void main() {
  final concert = DateTime.now().add(const Duration(days: 10));
  final posterAnswer = jsonEncode({
    'text':
        'A concert poster. Jazz im Park, ${_ymd(concert)}, 19:30, Stadtpark',
    'event': {
      'title': 'Jazz im Park',
      'date': _ymd(concert),
      'time': '19:30',
      'place': 'Stadtpark',
      'minutes': 120,
    },
  });

  group('the answer', () {
    test('a poster gives its event: date, time, title and place', () {
      final reading = parseImageReading('```json\n$posterAnswer\n```')!;
      expect(reading.source, ImageReadingSource.vision);
      expect(reading.text, contains('Jazz im Park'));
      final event = reading.event!;
      expect(event.title, 'Jazz im Park');
      expect(
        event.start,
        DateTime(concert.year, concert.month, concert.day, 19, 30),
      );
      expect(event.hasTime, isTrue);
      expect(event.place, 'Stadtpark');
      expect(event.minutes, 120);
    });

    test('a date that is not one drops the event, not the text', () {
      final reading = parseImageReading(
        jsonEncode({
          'text': 'A cat on a sofa',
          'event': {'title': 'Party', 'date': '2026-02-31'},
        }),
      )!;
      expect(reading.text, 'A cat on a sofa');
      expect(reading.event, isNull);
    });

    test('anything but JSON is no reading', () {
      expect(parseImageReading('I think this is a cat.'), isNull);
    });

    test('the picture is dated by the day it was sent', () {
      expect(
        imageReadingInstruction(DateTime(2026, 12, 6, 15)),
        contains('2026-12-06 (Sunday)'),
      );
    });
  });

  group('with a model that sees', () {
    test(
      'the picture goes, scaled down, to the configured model only',
      () async {
        final requests = <http.Request>[];
        final reader = _reader(
          vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: 'own-key'),
          client: MockClient((request) async {
            requests.add(request);
            return _completion(posterAnswer);
          }),
        );

        final reading = await reader.read(_photo());

        expect(reading?.event?.title, 'Jazz im Park');
        expect(requests, hasLength(1));
        final request = requests.single;
        expect(request.url.toString(), '$_server/chat/completions');
        expect(request.headers['Authorization'], 'Bearer own-key');
        final body = jsonDecode(request.body) as Map<String, Object?>;
        expect(body['model'], 'qwen4-vl');
        final content =
            ((body['messages']! as List).single as Map)['content'] as List;
        final image = content.whereType<Map>().firstWhere(
          (part) => part['type'] == 'image_url',
        );
        expect(
          (image['image_url'] as Map)['url'],
          'data:image/jpeg;base64,${base64Encode(_picture)}',
        );

        // Read once: every feature after the first is given the same answer.
        await reader.read(_photo());
        expect(requests, hasLength(1));
      },
    );

    test('a reply prompt reads what is in the picture', () async {
      final reader = _reader(
        vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: null),
        client: MockClient((_) async => _completion(posterAnswer)),
      );
      final photo = _photo();
      await reader.readRecent([photo]);

      final lines = transcriptLinesFor([photo], seen: reader.textOf);
      expect(lines.single, startsWith('Lea: [photo | in the picture: '));
      expect(lines.single, contains('Jazz im Park'));
      expect(transcriptLinesFor([photo]).single, 'Lea: [photo]');

      final recent = recentConversationTranscript([photo], seen: reader.textOf);
      expect(recent.single, contains('Stadtpark'));
    });

    test('only the newest pictures are read for one prompt', () async {
      final fetched = <WeftMessage>[];
      final reader = _reader(
        vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: null),
        client: MockClient((_) async => _completion('{"text": "a photo"}')),
        fetched: fetched,
      );
      final now = DateTime.now();
      await reader.readRecent([
        for (var i = 0; i < 5; i++)
          _photo(
            id: '\$p$i',
            at: now.subtract(Duration(minutes: i)),
          ),
      ]);
      expect(fetched.map((m) => m.eventId), [r'$p0', r'$p1']);
    });
  });

  group('without a model that sees', () {
    test('the text is read on the device, and nothing is sent', () async {
      final recognizer = _FakeRecognizer('Flohmarkt\nSamstag 10 Uhr');
      final reader = _reader(
        recognizer: recognizer,
        client: MockClient((_) async => fail('nothing may be sent')),
      );

      final reading = await reader.read(_photo());

      expect(reading?.source, ImageReadingSource.ocr);
      expect(reading?.text, 'Flohmarkt Samstag 10 Uhr');
      expect(reading?.event, isNull);
      expect(recognizer.calls, 1);
    });

    test('a model that fails falls back to the device', () async {
      final recognizer = _FakeRecognizer('Ticket 12B');
      final reader = _reader(
        vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: null),
        recognizer: recognizer,
        client: MockClient((_) async => http.Response('no vision', 400)),
      );
      final reading = await reader.read(_photo());
      expect(reading?.source, ImageReadingSource.ocr);
      expect(reading?.text, 'Ticket 12B');
    });

    test('with neither, the picture is skipped', () async {
      final fetched = <WeftMessage>[];
      final reader = _reader(fetched: fetched);
      expect(reader.available, isFalse);
      expect(await reader.read(_photo()), isNull);
      expect(fetched, isEmpty, reason: 'not even downloaded');
    });
  });

  group('the calendar', () {
    ProviderContainer container(ImageReader reader) {
      final c = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(WeftStores.inMemory()),
          imageReaderProvider.overrideWithValue(reader),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('a poster with an event is a suggestion with its details', () async {
      var requests = 0;
      final agenda = container(
        _reader(
          vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: null),
          client: MockClient((_) async {
            requests++;
            return _completion(posterAnswer);
          }),
        ),
      ).read(agendaServiceProvider);
      final poster = _photo();

      final candidate = await agenda.detect(poster);

      expect(candidate, isNotNull);
      expect(
        candidate!.start,
        DateTime(concert.year, concert.month, concert.day, 19, 30),
      );
      expect(candidate.hasTime, isTrue);
      expect(candidate.title, 'Jazz im Park');
      // The sheet opens with what the model saw, without asking again; it
      // still saves nothing until the user confirms it.
      final details = await agenda.detailsFor(poster, candidate);
      expect(details, (
        title: 'Jazz im Park',
        place: 'Stadtpark',
        minutes: 120,
      ));
      expect(requests, 1);
    });

    test('a picture of something with no date is no suggestion', () async {
      final agenda = container(
        _reader(
          vision: (baseUrl: _server, model: 'qwen4-vl', apiKey: null),
          client: MockClient(
            (_) async => _completion('{"text": "A dog", "event": null}'),
          ),
        ),
      ).read(agendaServiceProvider);
      expect(await agenda.detect(_photo()), isNull);
    });

    test('without vision, the text read on the device is dated', () async {
      final day = DateTime.now().add(const Duration(days: 9));
      final recognizer = _FakeRecognizer(
        'Sommerfest\n${day.day}.${day.month}.${day.year} um 18:00 Uhr\n'
        'Stadtpark',
      );
      final agenda = container(
        _reader(
          recognizer: recognizer,
          client: MockClient((_) async => fail('nothing may be sent')),
        ),
      ).read(agendaServiceProvider);

      final candidate = await agenda.detect(_photo());

      expect(candidate, isNotNull);
      expect(candidate!.start, DateTime(day.year, day.month, day.day, 18));
      expect(candidate.hasTime, isTrue);
    });

    test('an old picture is not read for an event', () async {
      final fetched = <WeftMessage>[];
      final agenda = container(
        _reader(recognizer: _FakeRecognizer('x'), fetched: fetched),
      ).read(agendaServiceProvider);
      final old = _photo(
        at: DateTime.now().subtract(
          kAgendaImageWindow + const Duration(days: 1),
        ),
      );
      expect(await agenda.detect(old), isNull);
      expect(fetched, isEmpty);
    });
  });

  group('whether the model sees', () {
    test('the servers that say so are believed', () {
      expect(
        parseOllamaShow({
          'capabilities': ['completion', 'vision'],
        })?.vision,
        isTrue,
      );
      expect(
        parseLitellmModelInfo({
          'data': [
            {
              'model_name': 'qwen4',
              'model_info': {
                'max_input_tokens': 32768,
                'supports_vision': true,
              },
            },
          ],
        }, 'qwen4')?.vision,
        isTrue,
      );
      expect(
        parseOpenAiModels({
          'data': [
            {
              'id': 'qwen/qwen4',
              'context_length': 32768,
              'architecture': {
                'input_modalities': ['text', 'image'],
              },
            },
          ],
        }, 'qwen/qwen4')?.vision,
        isTrue,
      );
    });

    test('the own server gets pictures only when its model sees', () {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, _server)
        ..setString(WeftSettings.llmModel, 'qwen4');
      expect(visionEndpointOf(stores.settings), isNull);

      storeLlmModelSettings(
        stores.settings,
        baseUrl: _server,
        model: 'qwen4',
        value: const LlmModelSettings(detectedVision: true),
      );
      expect(visionEndpointOf(stores.settings), (
        baseUrl: _server,
        model: 'qwen4',
      ));

      // The user's word over the server's.
      storeLlmModelSettings(
        stores.settings,
        baseUrl: _server,
        model: 'qwen4',
        value: const LlmModelSettings(vision: false, detectedVision: true),
      );
      expect(visionEndpointOf(stores.settings), isNull);
    });
  });
}
