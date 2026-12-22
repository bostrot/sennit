import 'package:flutter_test/flutter_test.dart';
import 'package:weft_ai/weft_ai.dart';

/// Settings kept in a map, as the app's store keeps them.
class _MapSettings implements AiPromptSettings {
  final Map<String, String> values = {};

  @override
  String? getString(String key) => values[key];

  @override
  void setString(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}

void main() {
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
      final settings = _MapSettings();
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
      final settings = _MapSettings();
      // As another build, or another device, might have stored it.
      settings.setString(AiPrompt.replyDraft.setting, 'Just answer.');
      expect(storedAiPrompt(settings, AiPrompt.replyDraft), 'Just answer.');
      expect(aiPromptOverride(settings, AiPrompt.replyDraft), isNull);
      expect(aiPromptOverrides(settings), isEmpty);
    });
  });
}
