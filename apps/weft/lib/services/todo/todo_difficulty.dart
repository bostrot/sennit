import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ai/ai_prompts.dart';
import '../ai/llm_budget.dart';
import '../ai/llm_request.dart';
import 'todo_item.dart';

/// The answer room a rating gets: `{"difficulty": 3}` and nothing else.
const int _kDifficultyMaxTokens = 40;

/// Asks the user's model how much work the to-do [title] is, 1 to 5.
///
/// For entries typed by hand while AI is on; the assistant rates the ones it
/// writes in the same answer that adds them. Only the title goes out — no
/// chat, no memory. Null when there is nothing to ask, or when the model
/// could not be reached or gave no usable number: the entry then simply
/// keeps the default, and the user can still set it by hand.
Future<int?> estimateTodoDifficulty({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String title,
  LlmBudget? budget,
  String? promptTemplate,
  http.Client? client,
  Duration? timeout,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final text = title.trim();
  if (base.isEmpty || model.trim().isEmpty || text.isEmpty) return null;
  final limits = budget ?? LlmBudget.resolve(base);
  final url = Uri.parse('$base/chat/completions');
  final owned = client == null;
  final httpClient = client ?? llmHttpClient();
  try {
    final answer = await requestCompletion(
      httpClient,
      url,
      headers: {
        'Content-Type': 'application/json',
        if (apiKey != null && apiKey.isNotEmpty)
          'Authorization': 'Bearer $apiKey',
      },
      body: {
        'model': model,
        'temperature': 0,
        'messages': [
          {
            'role': 'system',
            'content': renderAiPrompt(
              promptTemplate ?? AiPrompt.todoDifficulty.defaultTemplate,
              const {},
            ),
          },
          {'role': 'user', 'content': 'To-do: Send Anna the photos'},
          {'role': 'assistant', 'content': '{"difficulty": 1}'},
          {'role': 'user', 'content': 'To-do: $text'},
        ],
      },
      maxTokens: _kDifficultyMaxTokens,
      retryMaxTokens: limits.forFeature(AiFeature.todo).maxTokens,
      answered: (content) => parseTodoDifficulty(content) != null,
      optional: budgetThinkingOptions(base, thinking: limits.thinking),
      timeout: timeout ?? llmResponseTimeout(base, LlmTask.todo),
      what: 'to-do difficulty',
    );
    if (!answer.ok) return null;
    final content = answer.content;
    return content == null ? null : parseTodoDifficulty(content);
  } on Object {
    return null;
  } finally {
    if (owned) httpClient.close();
  }
}

/// The difficulty in the model's answer, or null when there is none.
///
/// Takes `{"difficulty": 3}`, and a bare number for the models that leave
/// the object out.
int? parseTodoDifficulty(String content) {
  final text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start >= 0 && end > start) {
    try {
      final json = jsonDecode(text.substring(start, end + 1));
      if (json is Map) return todoDifficultyFrom(json['difficulty']);
    } on FormatException {
      // Not JSON after all; try the bare number below.
    }
  }
  return todoDifficultyFrom(text);
}
