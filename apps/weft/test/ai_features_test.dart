/// The AI features list: every feature's switch and what it defaults to, and
/// the prompts the user may rewrite.
///
/// Two claims. The first is about defaults: a switch nobody touched is on the
/// moment the AI it needs is set up — and only then for a feature that needs
/// pictures or a long read — while a choice the user made stands. The second
/// is about edited prompts: one that lost what its feature fills in or reads
/// the answer by is never saved and never sent, and the built-in one runs
/// instead.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_features.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_features_screen.dart';
import 'package:weft/features/settings/ai_prompt_screen.dart';
import 'package:weft/services/ai/ai_prompts.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/ai/auto_reply_writer.dart';
import 'package:weft/services/ai/llm_budget.dart';
import 'package:weft/services/ai/reply_draft.dart';
import 'package:weft/services/ai/smart_replies.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

const _server = 'http://llm.local/v1';

WeftStores _withServer({int? contextTokens}) {
  final stores = WeftStores.inMemory();
  stores.settings
    ..setString(WeftSettings.aiSource, 'server')
    ..setString(WeftSettings.llmBaseUrl, _server)
    ..setString(WeftSettings.llmModel, 'qwen');
  if (contextTokens != null) {
    storeLlmModelSettings(
      stores.settings,
      baseUrl: _server,
      model: 'qwen',
      value: LlmModelSettings(contextTokens: contextTokens),
    );
  }
  return stores;
}

void main() {
  final en = lookupAppL10n(const Locale('en'));

  group('defaults', () {
    test('without an AI every feature is off', () {
      final settings = WeftStores.inMemory().settings;
      final abilities = AiAbilities.of(settings, sennitAiEnabled: false);
      expect(abilities, const AiAbilities());
      for (final feature in AiFeatureSwitch.values) {
        expect(
          aiFeatureOn(settings, feature, abilities),
          isFalse,
          reason: feature.name,
        );
      }
    });

    test('once a server is connected every chat feature is on', () {
      final settings = _withServer().settings;
      final abilities = AiAbilities.of(settings, sennitAiEnabled: false);
      expect(abilities.chat, isTrue);
      // The fallback window is enough to learn from.
      expect(abilities.longContext, isTrue);
      for (final feature in AiFeatureSwitch.values) {
        // The companion stays off until the user turns it on.
        final expected =
            feature.defaultOn &&
            switch (feature.need) {
              AiNeed.chat || AiNeed.longContext => true,
              AiNeed.vision || AiNeed.search || AiNeed.voice => false,
            };
        expect(
          aiFeatureOn(settings, feature, abilities),
          expected,
          reason: feature.name,
        );
      }
    });

    test('the companion is off until the user turns it on', () {
      final settings = _withServer().settings;
      final abilities = AiAbilities.of(settings, sennitAiEnabled: false);
      expect(AiFeatureSwitch.companion.defaultOn, isFalse);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.companion, abilities),
        isFalse,
      );
      AiFeatureSwitch.companion.write(settings, on: true);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.companion, abilities),
        isTrue,
      );
    });

    test('a model that reads little starts with learning off', () {
      final settings = _withServer(contextTokens: 4096).settings;
      final abilities = AiAbilities.of(settings, sennitAiEnabled: false);
      expect(abilities.chat, isTrue);
      expect(abilities.longContext, isFalse);
      // It can still run: a small window is a hint, not a wall.
      expect(abilities.canRun(AiNeed.longContext), isTrue);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.memoryLearning, abilities),
        isFalse,
      );
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.personMemory, abilities),
        isTrue,
      );
      // Turned on by hand, it stays on.
      AiFeatureSwitch.memoryLearning.write(settings, on: true);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.memoryLearning, abilities),
        isTrue,
      );
    });

    test('pictures need a model that sees, search and voice their own', () {
      final settings = WeftStores.inMemory().settings;
      const seeing = AiAbilities(chat: true, vision: true, longContext: true);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.imageDescriptions, seeing),
        isTrue,
      );
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.smartSearch, seeing),
        isFalse,
      );
      expect(seeing.canRun(AiNeed.search), isFalse);

      settings.setBool(WeftSettings.embeddingEnabled, value: true);
      final withSearch = AiAbilities.of(settings, sennitAiEnabled: false);
      expect(withSearch.search, isTrue);
      expect(
        aiFeatureOn(settings, AiFeatureSwitch.smartSearch, withSearch),
        isTrue,
      );
    });

    test('a choice the user made stands', () {
      final settings = _withServer().settings;
      settings.setBool(WeftSettings.notifySmartReplies, value: false);
      AiFeatureSwitch.autoReply.write(settings, on: false);
      expect(aiFeatureOn(settings, AiFeatureSwitch.replySuggestions), isFalse);
      expect(aiFeatureOn(settings, AiFeatureSwitch.autoReply), isFalse);
      expect(aiFeatureOn(settings, AiFeatureSwitch.translation), isTrue);

      // And without an AI, a feature turned on stays on, for when one comes.
      final bare = WeftStores.inMemory().settings;
      bare.setBool(WeftSettings.personMemoryInAi, value: true);
      expect(aiFeatureOn(bare, AiFeatureSwitch.personMemory), isTrue);
    });

    test('the reminder check is the reminders\' own switch', () {
      final settings = _withServer().settings;
      expect(AiFeatureSwitch.replyCheck.choiceIn(settings), isNull);
      expect(aiFeatureOn(settings, AiFeatureSwitch.replyCheck), isTrue);

      settings.setJson(
        WeftSettings.notifyReplyReminders,
        ReplyReminderSettings(enabled: true).toJson(),
      );
      AiFeatureSwitch.replyCheck.write(settings, on: false);
      final stored = ReplyReminderSettings.fromJson(
        settings.getJson(WeftSettings.notifyReplyReminders),
      );
      expect(stored.askAi, isFalse);
      // Nothing else of the reminders changed.
      expect(stored.enabled, isTrue);
      expect(aiFeatureOn(settings, AiFeatureSwitch.replyCheck), isFalse);
    });

    test('memory settings store only the switch that changed', () {
      final settings = _withServer().settings;
      final now = PersonMemorySettings.fromStore(settings);
      expect(now.useInAi, isTrue);
      expect(now.autoLearn, isTrue);

      now.copyWith(encryptedChats: true).writeTo(settings);
      expect(settings.getString(WeftSettings.personMemoryInAi), isNull);
      expect(settings.getString(WeftSettings.personMemoryAutoLearn), isNull);
      expect(settings.getBool(WeftSettings.personMemoryEncryptedChats), isTrue);

      now.copyWith(useInAi: false).writeTo(settings);
      expect(PersonMemorySettings.fromStore(settings).useInAi, isFalse);
    });
  });

  group('prompts', () {
    test('every built-in prompt passes its own checks', () {
      for (final prompt in AiPrompt.values) {
        expect(
          validateAiPrompt(prompt, prompt.defaultTemplate),
          isNull,
          reason: prompt.id,
        );
      }
    });

    test('the checks name what is missing', () {
      const p = AiPrompt.autoReply;
      final base = p.defaultTemplate;
      expect(
        validateAiPrompt(p, '  '),
        const AiPromptProblem(AiPromptProblemKind.empty),
      );
      expect(
        validateAiPrompt(p, 'x' * (kAiPromptMaxChars + 1)),
        const AiPromptProblem(AiPromptProblemKind.tooLong),
      );
      expect(
        validateAiPrompt(p, base.replaceAll('{{memory}}', '')),
        const AiPromptProblem(
          AiPromptProblemKind.missingPlaceholder,
          '{{memory}}',
        ),
      );
      expect(
        validateAiPrompt(p, '$base {{memroy}}'),
        const AiPromptProblem(
          AiPromptProblemKind.unknownPlaceholder,
          '{{memroy}}',
        ),
      );
      expect(
        validateAiPrompt(p, base.replaceAll('<no-reply/>', 'nothing')),
        const AiPromptProblem(AiPromptProblemKind.missingFormat, '<no-reply/>'),
      );
      // An optional placeholder may go.
      expect(validateAiPrompt(p, base.replaceAll('{{chat}}', 'it')), isNull);
    });

    test('a value is put in as it is, never read as a placeholder', () {
      expect(
        renderAiPrompt('a {{memory}} b {{language}}', {
          'memory': 'notes say {{language}}',
          'language': 'German',
        }),
        'a notes say {{language}} b German',
      );
      expect(renderAiPrompt('{{ who }}!', {'who': 'Lea'}), 'Lea!');
    });

    test('saving checks, stores and resets', () {
      final settings = WeftStores.inMemory().settings;
      const p = AiPrompt.smartReplies;

      final broken = p.defaultTemplate.replaceAll('"replies"', '"answers"');
      expect(
        saveAiPrompt(settings, p, broken),
        const AiPromptProblem(AiPromptProblemKind.missingFormat, '"replies"'),
      );
      expect(storedAiPrompt(settings, p), isNull);

      final mine = 'Be brief. ${p.defaultTemplate}';
      expect(saveAiPrompt(settings, p, mine), isNull);
      expect(storedAiPrompt(settings, p), mine);
      expect(aiPromptOverride(settings, p), mine);
      expect(aiPromptOverrides(settings), {p: mine});

      // The built-in text saved is no edit at all.
      expect(saveAiPrompt(settings, p, p.defaultTemplate), isNull);
      expect(storedAiPrompt(settings, p), isNull);

      expect(saveAiPrompt(settings, p, mine), isNull);
      resetAiPrompt(settings, p);
      expect(storedAiPrompt(settings, p), isNull);
    });

    test('an unusable stored prompt falls back to the built-in one', () {
      final settings = WeftStores.inMemory().settings;
      // As another build, or another device, might have stored it.
      settings.setString(AiPrompt.replyDraft.setting, 'Just answer.');
      expect(storedAiPrompt(settings, AiPrompt.replyDraft), 'Just answer.');
      expect(aiPromptOverride(settings, AiPrompt.replyDraft), isNull);
      expect(aiPromptOverrides(settings), isEmpty);
    });

    test('the built-in prompt sends what it always did', () {
      final transcript = ['Lea: Hast du am Freitag Zeit?'];
      final built = smartReplyRequest(transcript: transcript, memory: 'M');
      final same = smartReplyRequest(
        transcript: transcript,
        memory: 'M',
        template: AiPrompt.smartReplies.defaultTemplate,
      );
      expect(built.messages, same.messages);
      final system = built.messages.first['content']!;
      expect(system, startsWith('You suggest short replies'));
      expect(system, contains('M\n\n'));
      expect(system, isNot(contains('{{')));
    });

    test('an edited prompt reaches the model, filled in', () {
      final draft = replyDraftRequest(
        mode: ReplyDraftMode.reply,
        transcript: const ['Lea: Kommst du?'],
        language: 'de',
        memory: '\n\nLea is my sister.',
        template: 'Write tersely to {{who}}. {{task}}{{memory}} {{language}}',
        recipient: 'Lea',
      );
      final system = draft.messages.first['content']!;
      expect(system, startsWith('Write tersely to Lea. Write the user'));
      expect(system, contains('Lea is my sister.'));
      expect(system, isNot(contains('{{')));

      final auto = autoReplyRequest(
        instruction: 'Say I am away.',
        chatTitle: 'Lea',
        transcript: const ['Lea: Hi'],
        template:
            'Custom. {{instruction}}{{calendar}}{{memory}} {{language}} '
            '<reply></reply> <no-reply/>',
      );
      expect(
        auto.messages.first['content'],
        startsWith('Custom. Say I am away.'),
      );
    });

    test('the endpoint carries the usable edits to the features', () {
      final endpoint = AutoReplyEndpoint.resolve(
        baseUrl: _server,
        model: 'qwen',
        prompts: {AiPrompt.autoReply: 'x'},
      );
      expect(endpoint!.prompts[AiPrompt.autoReply], 'x');
      expect(endpoint.prompts[AiPrompt.replyCheck], isNull);
      expect(kAutoReplyOpen, '<reply>');
    });
  });

  group('screens', () {
    const tall = Size(500, 3200);

    testWidgets('every feature is listed, on once an AI is connected', (
      tester,
    ) async {
      final stores = _withServer();
      await pumpWeft(
        tester,
        const AiFeaturesScreen(),
        size: tall,
        stores: stores,
      );
      for (final feature in AiFeatureSwitch.values) {
        final tile = find.byKey(ValueKey('ai-feature-${feature.name}'));
        expect(tile, findsOneWidget, reason: feature.name);
        final toggle = tester.widget<Switch>(
          find.descendant(of: tile, matching: find.byType(Switch)),
        );
        final runs =
            feature.need == AiNeed.chat || feature.need == AiNeed.longContext;
        expect(toggle.value, runs && feature.defaultOn, reason: feature.name);
        expect(toggle.onChanged != null, runs, reason: feature.name);
      }
      // What cannot run says why.
      expect(find.text(en.aiFeatureHintVision), findsOneWidget);
      expect(find.text(en.aiFeatureHintSearch), findsOneWidget);
      expect(find.text(en.aiFeatureHintVoice), findsOneWidget);

      // A switch flipped is a choice stored.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('ai-feature-translation')),
          matching: find.byType(Switch),
        ),
      );
      await tester.pumpAndSettle();
      expect(AiFeatureSwitch.translation.choiceIn(stores.settings), isFalse);

      // Every prompt has its editor.
      for (final prompt in AiPrompt.values) {
        expect(
          find.byKey(ValueKey('ai-prompt-${prompt.id}')),
          findsOneWidget,
          reason: prompt.id,
        );
      }
    });

    testWidgets('the editor refuses a broken prompt and resets', (
      tester,
    ) async {
      final stores = _withServer();
      await pumpWeft(
        tester,
        const AiPromptScreen(feature: AiFeatureSwitch.autoReply),
        size: tall,
        stores: stores,
      );
      const p = AiPrompt.autoReply;
      expect(find.text(p.defaultTemplate), findsWidgets);

      FilledButton save() => tester.widget<FilledButton>(
        find.byKey(const ValueKey('ai-prompt-save')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('ai-prompt-field')),
        p.defaultTemplate.replaceAll('{{instruction}}', ''),
      );
      await tester.pump();
      expect(
        find.text(en.aiPromptErrorMissingPlaceholder('{{instruction}}')),
        findsOneWidget,
      );
      expect(save().onPressed, isNull);

      final mine = 'Short. ${p.defaultTemplate}';
      await tester.enterText(
        find.byKey(const ValueKey('ai-prompt-field')),
        mine,
      );
      await tester.pump();
      expect(save().onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('ai-prompt-save')));
      await tester.pump();
      expect(storedAiPrompt(stores.settings, p), mine);

      await tester.tap(find.byKey(const ValueKey('ai-prompt-reset')));
      await tester.pump();
      expect(storedAiPrompt(stores.settings, p), isNull);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('ai-prompt-field')),
      );
      expect(field.controller!.text, p.defaultTemplate);
    });

    testWidgets('a stored prompt that cannot be used says so', (tester) async {
      final stores = _withServer();
      stores.settings.setString(AiPrompt.noteSummary.setting, 'Shorten it.');
      await pumpWeft(
        tester,
        const AiFeaturesScreen(),
        size: tall,
        stores: stores,
      );
      expect(find.text(en.aiPromptStatusBroken), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai-prompt-note_summary')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-prompt-broken')), findsOneWidget);
      expect(
        find.textContaining(en.aiPromptErrorMissingFormat('"memory"')),
        findsWidgets,
      );
    });
  });
}
