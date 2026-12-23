import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft/services/companion/crisis.dart';
import 'package:weft_ai/weft_ai.dart';

import 'support/companion_fixtures.dart';

/// Answers every request with [content] and keeps the last one.
class _Model implements LlmClient {
  _Model(this.content);

  final String content;
  LlmRequest? last;

  @override
  Future<LlmAnswer> complete(LlmRequest request) async {
    last = request;
    return LlmAnswer(status: 200, content: content, finishReason: 'stop');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The companion goes by the name the user picked, whenever they pick it.
void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  CompanionService service(AppL10n l10n, {SlowModel? model}) {
    final s = companionService(
      stores,
      l10n: l10n,
      write: (model ?? SlowModel()).write,
    );
    addTearDown(s.dispose);
    return s;
  }

  for (final locale in AppL10n.supportedLocales) {
    group('in $locale', () {
      final l10n = lookupAppL10n(locale);

      test('the default name', () async {
        final s = service(l10n);
        await s.switched();
        expect(
          s.snapshot.conversation.single.text,
          l10n.companionIntro(l10n.companionDefaultName),
        );
      });

      test('a name picked before the first chat', () async {
        final s = service(l10n);
        await s.updateSettings(const CompanionSettings(name: 'Bob'));
        await s.switched();
        expect(s.snapshot.conversation.single.text, l10n.companionIntro('Bob'));
        expect(s.name, 'Bob');
      });

      test('a name picked after the introduction', () async {
        final s = service(l10n);
        await s.switched();
        await s.updateSettings(const CompanionSettings(name: 'Bob'));
        final intro = s.snapshot.conversation.single;
        expect(intro.text, l10n.companionIntro('Bob'));
        // And back to the default.
        await s.updateSettings(const CompanionSettings());
        expect(
          s.snapshot.conversation.single.text,
          l10n.companionIntro(l10n.companionDefaultName),
        );
      });
    });
  }

  final de = lookupAppL10n(const Locale('de'));

  CompanionMessage line(
    String id,
    String text, {
    bool ai = false,
    CompanionMessageKind kind = CompanionMessageKind.text,
  }) => CompanionMessage(
    id: id,
    fromCompanion: ai,
    text: text,
    at: DateTime.utc(2026, 12, 20, 9),
    kind: kind,
  );

  test('a chat stored under the old name is put right, and only its '
      'introduction', () async {
    final written = [
      line('u1', 'Hallo Mika'),
      line('a1', 'Hallo, ich bin Mika.', ai: true),
      // Word for word the introduction, but typed by the user.
      line('u2', de.companionIntro('Mika')),
      // And repeated by the model.
      line('a2', de.companionIntro('Mika'), ai: true),
    ];
    stores.settings
      ..setJson(
        kCompanionSettingsKey,
        const CompanionSettings(name: 'Bob').toJson(),
      )
      ..setJson(kCompanionConversationKey, {
        'messages': [
          line(
            'i',
            de.companionIntro('Mika'),
            ai: true,
            kind: CompanionMessageKind.intro,
          ).toJson(),
          for (final m in written) m.toJson(),
        ],
      });
    final model = SlowModel();
    final s = service(de, model: model);
    expect(s.snapshot.conversation.first.text, de.companionIntro('Bob'));
    expect(s.snapshot.conversation.skip(1), written);

    // The model reads the introduction under the new name too.
    unawaited(s.send('Wie heißt du?'));
    await pumpEventQueue();
    expect(model.conversations.single.first.text, de.companionIntro('Bob'));
  });

  test('the prompt names it, also when the user wrote their own prompt', () {
    String system(String template) => companionSystemPrompt(
      template: template,
      name: 'Bob',
      settings: const CompanionSettings(name: 'Bob'),
      notes: const [],
      language: 'de',
      resources: kCrisisFallback,
    );
    expect(
      system(AiPrompt.companion.defaultTemplate),
      startsWith('You are Bob,'),
    );
    for (final template in [
      AiPrompt.companion.defaultTemplate,
      'You are Mika. {{memory}}',
    ]) {
      expect(system(template), contains('Your name is Bob.'));
      expect(system(template), contains('that name is out of date'));
    }
  });

  test('a message prepared under the old name is not delivered', () async {
    final notices = SilentNotices();
    final model = SlowModel();
    final s = companionService(
      stores,
      l10n: de,
      write: model.write,
      notices: notices,
      reachOut: true,
    );
    addTearDown(s.dispose);
    await withClock(
      Clock.fixed(DateTime.utc(2026, 12, 20, 10)),
      () => s.switched(),
    );
    await withClock(Clock.fixed(DateTime.utc(2026, 12, 22, 10)), () async {
      final planned = s.plan();
      expect(model.asked, hasLength(1));
      await s.updateSettings(const CompanionSettings(name: 'Bob'));
      model.asked.single.complete(companionSaid('Mika hier, wie geht’s?'));
      await planned;
      expect(s.prepared, isNull);
      expect(notices.scheduled, isEmpty);
    });
  });

  test('an answer keeps every character the model wrote', () async {
    const text =
        'Egal ob groß oder klein, ich höre zu – "ok"? 你好 नमस्ते مرحبًا 👩‍👩‍👧';
    final result = await askCompanion(
      baseUrl: 'http://localhost:11434/v1',
      model: 'm',
      system: 's',
      conversation: [line('u', 'Hi')],
      client: _Model(text),
    );
    expect(result.answer!.text, text);
  });
}
