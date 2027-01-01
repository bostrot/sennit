import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/models/model_catalog.dart';
import 'package:weft/services/transcription/on_device_speech.dart';
import 'package:weft/services/transcription/transcription_languages.dart';

void main() {
  const nano = ModelCatalog.cohereNano;
  const small = ModelCatalog.whisperSmall;
  const base = ModelCatalog.whisperBase;

  OnDeviceSpeechPlan? plan(
    String? selected,
    Set<ModelSpec> installed, {
    bool runtime = true,
  }) => onDeviceSpeechPlan(
    selectedId: selected,
    installedIds: {for (final spec in installed) spec.id},
    cohereRuntimeAvailable: runtime,
  );

  group('onDeviceSpeechPlan', () {
    test('nothing picked, or picked but not installed, is no plan', () {
      expect(plan(null, {nano}), isNull);
      expect(plan('', {nano}), isNull);
      expect(plan(nano.id, {small}), isNull);
      expect(plan('whisper-tiny-gone', {small}), isNull);
    });

    test('a search model is never a speech plan', () {
      expect(plan(ModelCatalog.miniLm.id, {ModelCatalog.miniLm}), isNull);
    });

    test('Whisper picked: Whisper alone, it knows every language', () {
      final p = plan(base.id, {base, nano})!;
      expect(p.primary, same(base));
      expect(p.fallback, isNull);
    });

    test('Nano picked: Nano first, the best installed Whisper behind it', () {
      expect(plan(nano.id, {nano})!.fallback, isNull);
      expect(plan(nano.id, {nano, base})!.fallback, same(base));
      final p = plan(nano.id, {nano, base, small})!;
      expect(p.primary, same(nano));
      expect(p.fallback, same(small));
    });

    test('Nano picked on a build without its runtime: Whisper stands in', () {
      final p = plan(nano.id, {nano, base}, runtime: false)!;
      expect(p.primary, same(base));
      expect(p.fallback, isNull);
      expect(plan(nano.id, {nano}, runtime: false), isNull);
    });
  });

  group('the voice models on offer', () {
    ModelSpec suggested(List<String> languages, {bool runtime = true}) =>
        recommendedSpeechModel(
          languages: languages,
          cohereRuntimeAvailable: runtime,
        );

    List<ModelSpec> offered({
      ModelSpec recommended = nano,
      Set<ModelSpec> has = const {},
      bool runtime = true,
    }) => offeredSpeechModels(
      recommended: recommended,
      inUse: has.contains,
      cohereRuntimeAvailable: runtime,
    );

    test('Nano is suggested where it knows every language spoken', () {
      expect(suggested(['de', 'en']), same(nano));
      expect(suggested(['hi']), same(small));
      // The app in English on a phone in Turkish.
      expect(suggested(['en', 'tr']), same(small));
      expect(suggested(['de'], runtime: false), same(small));
    });

    test('the suggested one leads, and Whisper Base is not offered', () {
      expect(offered(), [nano, small]);
      expect(offered(recommended: small), [small, nano]);
      expect(offered(recommended: small, runtime: false), [small]);
    });

    test('whoever has Whisper Base keeps it', () {
      expect(offered(has: {base}), [nano, small, base]);
      expect(ModelCatalog.byId(base.id), same(base));
      expect(plan(base.id, {base, nano, small})!.primary, same(base));
    });
  });

  group('Cohere Nano languages', () {
    test('the 14 it was trained on, and not Hindi', () {
      expect(nano.languages, hasLength(14));
      for (final code in ['de', 'en', 'ar', 'zh', 'es', 'ja']) {
        expect(nano.supportsLanguage(code), isTrue, reason: code);
      }
      for (final code in ['hi', 'ru', 'tr']) {
        expect(nano.supportsLanguage(code), isFalse, reason: code);
      }
      expect(nano.supportsLanguage(null), isTrue);
      expect(small.supportsLanguage('hi'), isTrue);
    });

    test('every language Nano knows can be picked in Settings', () {
      expect(kTranscriptionLanguages.keys, containsAll(nano.languages!));
      expect(kTranscriptionLanguages, contains('hi'));
    });

    test('the download is pinned to a revision and a digest', () {
      final file = nano.files.single;
      expect('${nano.urlOf(file)}', contains('/resolve/e6ea048e'));
      expect(file.sha256, hasLength(64));
      expect(file.sizeBytes, 338856000);
      expect(ModelCatalog.all, contains(nano));
      expect(ModelCatalog.byId(nano.id), same(nano));
    });
  });
}
