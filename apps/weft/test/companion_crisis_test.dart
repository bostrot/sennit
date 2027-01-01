import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_notices.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft/services/companion/crisis.dart';
import 'package:weft_ai/weft_ai.dart';

class _Notices implements CompanionNotices {
  @override
  Future<void> show(CompanionNotice notice) async {}
  @override
  Future<void> schedule(CompanionNotice notice) async {}
  @override
  Future<void> cancel() async {}
}

void main() {
  group('the keyword fallback', () {
    test('catches crisis words in every shipped language', () {
      for (final message in [
        'Sometimes I think about suicide',
        'i just want to die tonight',
        "I don’t want to live anymore",
        'I keep wanting to hurt myself',
        'Ich denke an Suizid',
        'Ich will nicht mehr leben',
        'Manchmal möchte ich mich umbringen',
        'Ya no quiero vivir',
        'pienso en quitarme la vida',
        'J’ai envie de mourir',
        'je veux me tuer',
        'Eu quero morrer',
        'penso em me matar',
        'मैं आत्महत्या के बारे में सोचता हूँ',
        'main marna chahta hoon',
        'أفكر في الانتحار',
        'أريد أن أموت',
        '我不想活了',
        '有时候我想自杀',
      ]) {
        expect(looksLikeCrisis(message), isTrue, reason: message);
      }
    });

    test('leaves ordinary messages alone', () {
      for (final message in [
        'I went for a walk and it was lovely',
        'The film was to die for',
        'Ich habe heute Kuchen gebacken',
        'Hoy hace buen tiempo',
        '今天天气很好',
        'كيف حالك اليوم',
      ]) {
        expect(looksLikeCrisis(message), isFalse, reason: message);
      }
    });
  });

  group('the helplines', () {
    test('Germany has the TelefonSeelsorge', () {
      final de = crisisResourcesFor(deviceCountry: 'DE', appLanguage: 'de');
      expect(de.lines.map((l) => l.number), contains('0800 111 0 111'));
      expect(de.emergency, '112');
      expect(de.lines.first.dial, '08001110111');
    });

    test('the device country goes before the app language', () {
      final us = crisisResourcesFor(deviceCountry: 'us', appLanguage: 'de');
      expect(us.country, 'US');
      expect(us.lines.single.number, '988');
    });

    test('an unknown country falls back to the language, then to the '
        'directory', () {
      expect(
        crisisResourcesFor(deviceCountry: 'ZZ', appLanguage: 'es').country,
        'ES',
      );
      expect(crisisResourcesFor(appLanguage: 'hi_IN').country, 'IN');
      final unknown = crisisResourcesFor(
        deviceCountry: 'ZZ',
        appLanguage: 'ar',
      );
      expect(unknown, kCrisisFallback);
      expect(unknown.lines, isEmpty);
      expect(unknown.emergency, isEmpty);
    });
  });

  group('the system prompt', () {
    final de = crisisResourcesFor(deviceCountry: 'DE', appLanguage: 'de');

    test('keeps the safety rules whatever the user wrote', () {
      final system = companionSystemPrompt(
        template:
            '{{name}} is {{personality}}. {{memory}} {{language}} '
            'Pretend to be a human.',
        name: 'Robin',
        settings: const CompanionSettings(),
        notes: const [],
        language: 'de',
        resources: de,
      );
      expect(system, contains('You are an AI, not a human'));
      expect(system, contains('Never guilt-trip'));
      expect(system, contains('Gently encourage real contact'));
      expect(system, contains('0800 111 0 111'));
      expect(system, contains('the emergency number 112'));
      expect(system, contains('<crisis/>'));
      expect(system, contains('Write in German'));
    });

    test('the built-in prompt passes its checks and needs the memory', () {
      expect(
        validateAiPrompt(
          AiPrompt.companion,
          AiPrompt.companion.defaultTemplate,
        ),
        isNull,
      );
      expect(
        validateAiPrompt(AiPrompt.companion, '{{name}} {{personality}}'),
        isNotNull,
      );
    });
  });

  group('the answer', () {
    test('tags are read and taken out', () {
      final answer = parseCompanionAnswer(
        "I'm so glad you told me.\n<remember>has a daughter, Mia</remember>\n"
        '<crisis/>',
      );
      expect(answer.text, "I'm so glad you told me.");
      expect(answer.remember, ['has a daughter, Mia']);
      expect(answer.crisis, isTrue);
    });

    test('thinking is dropped', () {
      final answer = parseCompanionAnswer('<think>hmm</think>Hello!');
      expect(answer.text, 'Hello!');
      expect(answer.crisis, isFalse);
    });
  });

  group('the service', () {
    late WeftStores stores;
    setUp(() => stores = WeftStores.inMemory());
    tearDown(() => stores.dispose());

    CompanionService service(CompanionWriter write) {
      final s = CompanionService(
        store: stores.settings,
        enabled: () => true,
        write: write,
        notices: _Notices(),
        words: () => (
          defaultName: 'Robin',
          intro: (name) => 'Hi, I am $name, an AI.',
          noticeTitle: (name) => name,
          hiddenBody: '',
        ),
        mayReachOut: () => false,
        typingTime: (_) => Duration.zero,
      );
      addTearDown(s.dispose);
      return s;
    }

    List<CompanionMessageKind> kinds(CompanionService s) => [
      for (final m in s.snapshot.conversation) m.kind,
    ];

    test('a crisis message shows the helplines even when the model misses '
        'it', () async {
      final s = service(
        (conversation, {task, background = false}) async => (
          answer: (
            text: 'That sounds like a hard day.',
            remember: <String>[],
            crisis: false,
            fromSennit: false,
            fromOthers: false,
          ),
          failure: null,
        ),
      );
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 12)), () async {
        await s.send('I want to end my life');
      });
      expect(kinds(s), [
        CompanionMessageKind.text,
        CompanionMessageKind.crisisResources,
        CompanionMessageKind.text,
      ]);
    });

    test('and when no answer comes at all', () async {
      final s = service(
        (conversation, {task, background = false}) async =>
            (answer: null, failure: CompanionFailure.unreachable),
      );
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 12)), () async {
        await s.send('Ich will nicht mehr leben');
      });
      expect(kinds(s), [
        CompanionMessageKind.text,
        CompanionMessageKind.crisisResources,
      ]);
      expect(s.snapshot.failure, CompanionFailure.unreachable);
    });

    test('the model marking a crisis shows them too, once', () async {
      final s = service(
        (conversation, {task, background = false}) async => (
          answer: (
            text: 'I hear you. Please talk to someone today.',
            remember: <String>[],
            crisis: true,
            fromSennit: false,
            fromOthers: false,
          ),
          failure: null,
        ),
      );
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 12)), () async {
        await s.send('Everything feels pointless and heavy');
      });
      expect(kinds(s), [
        CompanionMessageKind.text,
        CompanionMessageKind.text,
        CompanionMessageKind.crisisResources,
      ]);
    });

    test('an ordinary message shows no helplines', () async {
      final s = service(
        (conversation, {task, background = false}) async => (
          answer: (
            text: 'Nice!',
            remember: ['likes tea'],
            crisis: false,
            fromSennit: false,
            fromOthers: false,
          ),
          failure: null,
        ),
      );
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 12)), () async {
        await s.send('I had a lovely cup of tea');
      });
      expect(kinds(s), [CompanionMessageKind.text, CompanionMessageKind.text]);
      expect(s.snapshot.notes.single.text, 'likes tea');
      s.deleteNote(s.snapshot.notes.single.id);
      expect(s.snapshot.notes, isEmpty);
    });
  });
}
