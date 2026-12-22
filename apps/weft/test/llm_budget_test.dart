import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/ai/conversation_context.dart';
import 'package:weft/services/ai/person_memory.dart' show kAiMemoryLocalChars;
import 'package:weft/services/ai/quick_messages.dart'
    show kQuickMessageContextMessages;
import 'package:weft_ai/weft_ai.dart';

const _litellm = 'https://litellm.example.org/v1';
const _ollama = 'http://localhost:11434/v1';
const _openai = 'https://api.openai.com/v1';

void main() {
  group('LlmBudget', () {
    test('the owner\'s litellm: hundreds of messages to learn from', () {
      final budget = LlmBudget.resolve(
        _litellm,
        const LlmModelSettings(
          detectedContextTokens: 172032,
          detectedOutputTokens: 32768,
          detectedFrom: 'litellm',
        ),
      );
      expect(budget.contextTokens, 172032);
      expect(budget.contextDetected, isTrue);
      expect(budget.thinking, isTrue);
      expect(budget.answerTokens, kLlmLocalAnswerTokens);

      final learn = budget.forFeature(AiFeature.learnFacts);
      expect(learn.maxTokens, kLlmLocalAnswerTokens);
      expect(learn.maxMessages, greaterThanOrEqualTo(300));
      // Capped for time, not filled to the window.
      expect(learn.transcriptChars, 32000 * kLlmCharsPerToken);

      // The chips stay short and fast even here.
      final chips = budget.forFeature(AiFeature.smartReplies);
      expect(chips.maxTokens, lessThanOrEqualTo(1024));
      expect(chips.retryMaxTokens, chips.maxTokens);
      expect(chips.transcriptChars, lessThanOrEqualTo(1000 * 3));

      expect(budget.memoryChars, greaterThan(kAiMemoryLocalChars));
    });

    test('nothing detected: an 8k guess, with half of it for the answer', () {
      final budget = LlmBudget.resolve(_ollama);
      expect(budget.contextTokens, kLlmFallbackContextTokens);
      expect(budget.contextDetected, isFalse);
      for (final feature in AiFeature.values) {
        final room = budget.forFeature(feature);
        // Prompt and answer fit in the window together.
        expect(
          room.retryMaxTokens +
              room.transcriptChars ~/ kLlmCharsPerToken +
              kLlmPromptOverheadTokens,
          lessThanOrEqualTo(kLlmFallbackContextTokens + 400),
          reason: '$feature',
        );
      }
      expect(
        budget.forFeature(AiFeature.learnFacts).maxTokens,
        kLlmFallbackContextTokens ~/ 2,
      );
    });

    test('a hosted API asks for short answers and retries with room', () {
      final budget = LlmBudget.resolve(_openai);
      expect(budget.thinking, isFalse);
      final quick = budget.forFeature(AiFeature.quickMessage);
      expect(
        quick.maxTokens,
        LlmBudget.naturalAnswerTokens(AiFeature.quickMessage),
      );
      expect(quick.retryMaxTokens, greaterThan(quick.maxTokens));
      expect(budget.forFeature(AiFeature.eventTitle).maxTokens, 60);
      expect(budget.memoryChars, greaterThanOrEqualTo(1200));
    });

    test('the user\'s numbers win, and a detected limit caps the default', () {
      final typed = LlmBudget.resolve(
        _ollama,
        const LlmModelSettings(
          contextTokens: 32768,
          answerTokens: 2000,
          thinking: false,
          detectedContextTokens: 4096,
          detectedOutputTokens: 1000,
        ),
      );
      expect(typed.contextTokens, 32768);
      expect(typed.answerTokens, 2000);
      expect(typed.thinking, isFalse);
      expect(typed.contextDetected, isFalse);

      final capped = LlmBudget.resolve(
        _ollama,
        const LlmModelSettings(detectedOutputTokens: 1000),
      );
      expect(capped.answerTokens, 1000);
    });

    test('the quick message window matches what its settings screen says', () {
      expect(
        LlmBudget.resolve(
          _ollama,
          const LlmModelSettings(contextTokens: 200000),
        ).forFeature(AiFeature.quickMessage).maxMessages,
        kQuickMessageContextMessages,
      );
    });

    test('settings survive a round trip, and junk reads as nothing', () {
      const settings = LlmModelSettings(
        contextTokens: 200000,
        thinking: true,
        detectedOutputTokens: 32768,
        detectedFrom: 'litellm',
      );
      expect(LlmModelSettings.fromJson(settings.toJson()), settings);
      expect(
        LlmModelSettings.fromJson({'context': -1, 'thinking': 'yes'}),
        LlmModelSettings.none,
      );
      expect(
        LlmModelSettings.keyFor('http://x/v1/', ' m '),
        LlmModelSettings.keyFor('http://x/v1', 'm'),
      );
    });
  });

  test('fitTranscript drops the oldest lines and keeps the newest', () {
    final lines = ['Anna: ${'a' * 50}', 'You: ${'b' * 50}', 'Anna: ok?'];
    expect(fitTranscript(lines, 1000), lines);
    expect(fitTranscript(lines, 70), ['You: ${'b' * 50}', 'Anna: ok?']);
    expect(fitTranscript(lines, 1), ['Anna: ok?']);
  });
}
