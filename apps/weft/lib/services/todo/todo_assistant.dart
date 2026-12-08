import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../ai/ai_prompts.dart';
import '../ai/llm_budget.dart';
import '../ai/llm_request.dart';
import '../ai/person_memory.dart' show AiMemory, memoryPromptBlock;
import 'todo_item.dart';

/// How many new entries one conversation may add at once.
///
/// Three, because a real message rarely asks for more and a model that
/// returns ten has misread a shopping list as a to-do list — the cap keeps one
/// bad answer from burying the entries the user actually cares about.
const int kTodoMaxAddsPerAnswer = 3;

/// The longest title the list accepts from the model.
const int kTodoMaxTitleLength = 120;

/// An entry the assistant wants on the list.
@immutable
class TodoProposal {
  const TodoProposal({required this.title, this.due});

  final String title;
  final DateTime? due;
}

/// What the assistant wants changed after reading a conversation.
@immutable
class TodoChanges {
  const TodoChanges({this.add = const [], this.complete = const {}});

  static const none = TodoChanges();

  final List<TodoProposal> add;

  /// Ids of open entries the conversation says are finished.
  final Set<String> complete;

  bool get isEmpty => add.isEmpty && complete.isEmpty;
}

/// Why a review of a conversation left the list as it was, when it was not
/// because nothing changed.
enum TodoProblem {
  /// The AI could not be reached, or did not answer in time.
  unreachable,

  /// It answered with an error: a refused key, a used-up allowance, a request
  /// it would not take.
  refused,

  /// It answered, but not with anything the list can be updated from — an
  /// empty answer, or one cut off before its JSON closed.
  unreadable,
}

/// A review that could not be done, and why. [detail] is for the log only.
class TodoReviewFailed implements Exception {
  const TodoReviewFailed(this.problem, this.detail);

  final TodoProblem problem;
  final String detail;

  @override
  String toString() => 'TodoReviewFailed(${problem.name}: $detail)';
}

/// [proposeTodoChanges]'s shape, so a test can supply a model that answers
/// instantly.
typedef TodoProposer =
    Future<TodoChanges?> Function({
      required String baseUrl,
      required String model,
      String? apiKey,
      required String chatTitle,
      required List<String> transcript,
      required List<TodoItem> open,
      required DateTime today,
      LlmBudget? budget,
      AiMemory? memory,
      String? promptTemplate,
    });

/// Asks the user's model what the conversation adds to, or ticks off, the
/// to-do list.
///
/// The same OpenAI-compatible endpoint the reply chips and auto-replies use.
/// The model is shown the conversation and the entries still open *for that
/// conversation*, numbered — small local models copy a number back far more
/// reliably than an id. [memory] — what the user noted and Sennit learned about
/// the chat and its people — goes at the end of the system message, so a
/// title names "Mia's birthday present" rather than "the present".
/// [promptTemplate] is the user's own text for [AiPrompt.todo], when they
/// edited it.
///
/// Null when there is nothing to ask — no endpoint, no conversation. A
/// request that fails throws [TodoReviewFailed], for the agent to log and the
/// list to show quietly; it never surfaces in the chat.
///
/// A model that leaves no room for thinking in its budget — every hosted one,
/// Sennit AI among them — is asked not to think (see [noThinkingOptions]): a
/// reasoning model left to its default spends the whole answer on reasoning
/// and is cut off before the JSON closes.
Future<TodoChanges?> proposeTodoChanges({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String chatTitle,
  required List<String> transcript,
  required List<TodoItem> open,
  required DateTime today,
  LlmBudget? budget,
  AiMemory? memory,
  String? promptTemplate,
  http.Client? client,
  Duration? timeout,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || transcript.isEmpty) return null;
  final limits = budget ?? LlmBudget.resolve(base);
  final room = limits.forFeature(AiFeature.todo);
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
        'temperature': 0.2,
        'messages': [
          {
            'role': 'system',
            'content': renderAiPrompt(
              promptTemplate ?? AiPrompt.todo.defaultTemplate,
              {
                'memory': memoryPromptBlock(
                  memory,
                  baseUrl: base,
                  budget: limits,
                  feature: AiFeature.todo,
                ),
              },
            ),
          },
          // One worked example, for the same reason the reply chips carry
          // one: it pins the format better than any instruction does.
          {
            'role': 'user',
            'content': todoUserPrompt(
              chatTitle: 'Anna',
              transcript: const [
                'Anna: Kannst du morgen die Fotos von Samstag schicken?',
                'You: Klar, mache ich',
                'Anna: Und das Buch hast du ja schon zurückgebracht, danke!',
              ],
              open: const ['Buch an Anna zurückgeben'],
              today: DateTime(2026, 5, 4),
            ),
          },
          {
            'role': 'assistant',
            'content':
                '{"add": [{"title": "Fotos von Samstag an Anna schicken", '
                '"due": "2026-05-05"}], "done": [1]}',
          },
          {
            'role': 'user',
            'content': todoUserPrompt(
              chatTitle: chatTitle,
              transcript: transcript,
              open: [for (final item in open) item.title],
              today: today,
            ),
          },
        ],
      },
      maxTokens: room.maxTokens,
      retryMaxTokens: room.retryMaxTokens,
      // Only a whole object is an answer: one cut off inside its list reads
      // as nothing, and is asked for again with more room.
      answered: (content) => tryParseTodoChanges(content, open: open) != null,
      // A budget with room for thinking is a self-hosted model the user
      // lets think; anything else is asked to answer straight away.
      optional: budgetThinkingOptions(base, thinking: limits.thinking),
      timeout: timeout ?? llmResponseTimeout(base, LlmTask.todo),
      what: 'to-do',
    );
    if (!answer.ok) {
      throw TodoReviewFailed(
        TodoProblem.refused,
        '$url answered ${answer.status}',
      );
    }
    final content = answer.content;
    final changes = content == null
        ? null
        : tryParseTodoChanges(content, open: open);
    if (changes == null) {
      throw TodoReviewFailed(
        TodoProblem.unreadable,
        'no JSON object in the answer (finish ${answer.finishReason}, '
        '${content?.length ?? 0} characters)',
      );
    }
    return changes;
  } on TodoReviewFailed {
    rethrow;
  } on Object catch (error) {
    throw TodoReviewFailed(
      TodoProblem.unreachable,
      '$url: ${error.runtimeType}',
    );
  } finally {
    if (owned) httpClient.close();
  }
}

@visibleForTesting
String todoUserPrompt({
  required String chatTitle,
  required List<String> transcript,
  required List<String> open,
  required DateTime today,
}) {
  final buffer = StringBuffer()
    ..writeln('Today is ${formatTodoDate(today)}.')
    ..writeln('Chat: $chatTitle')
    ..writeln('Open to-dos from this chat:');
  if (open.isEmpty) buffer.writeln('(none)');
  for (var i = 0; i < open.length; i++) {
    buffer.writeln('${i + 1}. ${open[i]}');
  }
  buffer
    ..writeln()
    ..writeln('Conversation (newest message last):')
    ..writeln(transcript.join('\n'))
    ..writeln()
    ..write('JSON:');
  return buffer.toString();
}

/// Reads the model's answer into changes, keeping only what is usable.
///
/// Numbers in `done` are 1-based positions in [open]; anything out of range is
/// dropped. A title already open, in any letter case, is not added twice. An
/// answer that is not JSON at all is [TodoChanges.none] — a list the model
/// filled with its own reasoning is worse than a list it left alone.
TodoChanges parseTodoChanges(
  String content, {
  List<TodoItem> open = const [],
}) => tryParseTodoChanges(content, open: open) ?? TodoChanges.none;

/// [parseTodoChanges], but null when [content] holds no whole JSON object —
/// reasoning that never ended, an answer cut off inside its list — so the
/// caller can tell "nothing changes" from "no answer".
TodoChanges? tryParseTodoChanges(
  String content, {
  List<TodoItem> open = const [],
}) {
  var text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  if (RegExp(r'^<think>', caseSensitive: false).hasMatch(text)) return null;
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();

  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  final Object? parsed;
  try {
    parsed = jsonDecode(text.substring(start, end + 1));
  } on FormatException {
    return null;
  }
  if (parsed is! Map) return null;

  final known = {for (final item in open) _normalise(item.title)};
  final add = <TodoProposal>[];
  final rawAdd = parsed['add'];
  if (rawAdd is List) {
    for (final entry in rawAdd) {
      // Some models write the bare title rather than an object.
      final title = switch (entry) {
        String() => entry,
        Map() when entry['title'] is String => entry['title'] as String,
        _ => null,
      }?.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (title == null || title.isEmpty) continue;
      if (title.length > kTodoMaxTitleLength) continue;
      if (!known.add(_normalise(title))) continue;
      final due = entry is Map && entry['due'] is String
          ? parseTodoDate(entry['due'] as String)
          : null;
      add.add(TodoProposal(title: title, due: due));
      if (add.length == kTodoMaxAddsPerAnswer) break;
    }
  }

  final complete = <String>{};
  final rawDone = parsed['done'];
  if (rawDone is List) {
    for (final entry in rawDone) {
      final index = switch (entry) {
        int() => entry,
        String() => int.tryParse(entry.trim()),
        _ => null,
      };
      if (index == null || index < 1 || index > open.length) continue;
      complete.add(open[index - 1].id);
    }
  }

  return TodoChanges(add: add, complete: complete);
}

String _normalise(String title) => title.toLowerCase().replaceAll(
  RegExp(r'[^\p{L}\p{N}]+', unicode: true),
  '',
);

/// Whether [text] might add to or finish a to-do — the cheap gate in front of
/// the model.
///
/// Without it every message in every chat would be a completion, which is
/// slow on a local model and a disclosure on a hosted one. The phrases are the
/// ways people ask, promise and report back in the six languages the app
/// ships, matched as substrings of the lower-cased text. A miss costs one
/// to-do the user can still add by hand; a false hit costs one completion that
/// answers "nothing changes".
bool mightConcernTodo(String text) {
  final lower = text.toLowerCase();
  if (lower.trim().isEmpty) return false;
  return _todoCues.any(lower.contains);
}

const _todoCues = [
  // English
  'can you', 'could you', 'would you', 'please', 'pls', 'plz',
  "don't forget", 'dont forget', 'remember to', 'remind', 'need to',
  'have to', 'must ', 'to do', 'todo', 'to-do', "i'll ", 'i will',
  'let me ', 'deadline', 'by tomorrow', 'pick up', 'buy ', 'bring',
  'send me', 'call me', 'done', 'finished', 'sent it', 'took care',
  // German
  'kannst du', 'könntest du', 'würdest du', 'bitte', 'vergiss nicht',
  'denk dran', 'denk daran', 'erinner', 'muss', 'sollst', 'ich mach',
  'ich schick', 'ich kümmer', 'bis morgen', 'kauf', 'bring', 'schick',
  'erledigt', 'fertig', 'gemacht', 'geschickt',
  // Spanish
  'puedes', 'podrías', 'podrias', 'por favor', 'no olvides', 'recuerda',
  'tienes que', 'tengo que', 'compra', 'trae', 'envía', 'envia', 'hecho',
  'listo',
  // French
  'peux-tu', 'pourrais-tu', 'tu peux', "s'il te pla", 'stp', 'svp',
  "n'oublie pas", 'rappelle', 'il faut', 'je dois', 'tu dois', 'achète',
  'achete', 'apporte', 'envoie', "c'est fait", 'terminé',
  // Portuguese
  'pode ', 'podes', 'não esquece', 'nao esquece', 'lembra', 'tem que',
  'tenho que', 'preciso', 'traz', 'manda', 'feito', 'pronto',
  // Chinese
  '能不能', '可以帮', '帮我', '麻烦', '别忘了', '记得', '提醒', '需要', '完成',
  '搞定', '办好',
];
