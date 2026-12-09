import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

class _Fake implements TranscriptionProvider {
  _Fake(this.id);

  @override
  final String id;

  final List<String?> languages = [];
  bool disposed = false;

  @override
  String get displayName => id;

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) async {
    languages.add(request.languageHint);
    return Transcript(text: 'from $id', provider: id);
  }

  @override
  void dispose() => disposed = true;
}

TranscriptionRequest _clip([String? language]) => TranscriptionRequest(
  audio: Uint8List(0),
  filename: 'voice.ogg',
  languageHint: language,
);

void main() {
  const nano = {'de', 'en', 'fr'};

  group('LanguageRoutingProvider', () {
    late _Fake cohere;
    late _Fake whisper;

    setUp(() {
      cohere = _Fake('local-cohere');
      whisper = _Fake('local-whisper');
    });

    test('a language the primary model knows stays with it', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
        fallback: whisper,
      );
      final transcript = await router.transcribe(_clip('de'));
      expect(transcript.provider, 'local-cohere');
      expect(cohere.languages, ['de']);
      expect(whisper.languages, isEmpty);
    });

    test('a region suffix does not hide the language', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
        fallback: whisper,
      );
      expect(router.providerFor('de-AT'), same(cohere));
      expect(router.providerFor('EN_gb'), same(cohere));
    });

    test('no language, or auto, lets the primary model detect it', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
      );
      expect(router.providerFor(null), same(cohere));
      expect(router.providerFor('auto'), same(cohere));
      expect((await router.transcribe(_clip())).provider, 'local-cohere');
    });

    test('Hindi goes to Whisper when Whisper is installed', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
        fallback: whisper,
      );
      final transcript = await router.transcribe(_clip('hi'));
      expect(transcript.provider, 'local-whisper');
      expect(whisper.languages, ['hi']);
      expect(cohere.languages, isEmpty);
    });

    test('Hindi without Whisper is refused, naming the language', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
      );
      await expectLater(
        router.transcribe(_clip('hi-IN')),
        throwsA(
          isA<UnsupportedTranscriptionLanguage>().having(
            (e) => e.language,
            'language',
            'hi',
          ),
        ),
      );
      expect(cohere.languages, isEmpty);
    });

    test('the language from Settings applies when a clip has none', () async {
      final router = LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
        fallback: whisper,
        defaultLanguage: 'ru',
      );
      await router.transcribe(_clip());
      expect(whisper.languages, ['ru']);

      // A per-message choice ("re-transcribe in…") wins over Settings.
      await router.transcribe(_clip('fr'));
      expect(cohere.languages, ['fr']);
    });

    test('disposes both models', () {
      LanguageRoutingProvider(
        primary: cohere,
        primaryLanguages: nano,
        fallback: whisper,
      ).dispose();
      expect(cohere.disposed, isTrue);
      expect(whisper.disposed, isTrue);
    });
  });
}
