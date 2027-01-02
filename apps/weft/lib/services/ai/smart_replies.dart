import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:weft_ai/weft_ai.dart';

import 'ai_binding.dart';
import 'carries_address.dart';
import 'person_memory.dart' show AiMemory, memoryPromptBlock;
import 'reply_prompt.dart';
import '../diagnostics/log_scrubber.dart';

/// Asks the configured LLM for one or two short answers to a conversation.
///
/// OpenAI-compatible chat completions, which is what every self-hostable
/// server speaks — Ollama, llama.cpp, LocalAI, vLLM — as well as the hosted
/// ones. Returns at most two suggestions; an empty list on any failure,
/// because a notification is not the place for an error message.
///
/// A thinking model is asked not to think ([noThinkingOptions]): two
/// eight-word answers need no reasoning, and a Qwen behind litellm spent five
/// to twelve seconds on it — past the old eight-second limit half the time.
///
/// Of [memory] only what belongs to this chat is sent, see
/// [AiMemory.ofThisChatOnly]: what one person wrote, or was written, must not
/// turn up in a suggestion for another.
///
/// A timeout is rethrown rather than swallowed, so the notification service
/// can count it as late; see [smartReplyTimeout] for how long it waits.
Future<List<String>> suggestSmartReplies({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String chatTitle,
  required List<String> transcript,
  bool? group,
  String? calendar,
  AiMemory? memory,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
  String? promptTemplate,
  Future<void>? cancel,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || transcript.isEmpty) {
    return const [];
  }
  final limits = budget ?? LlmBudget.resolve(base);
  final url = Uri.parse('$base/chat/completions');
  final prompt = smartReplyRequest(
    transcript: transcript,
    group: group,
    calendar: calendar,
    memory: memoryPromptBlock(
      memory?.ofThisChatOnly,
      baseUrl: base,
      budget: limits,
      feature: AiFeature.smartReplies,
    ),
    maxChars: limits.forFeature(AiFeature.smartReplies).transcriptChars,
    template: promptTemplate,
  );
  final owned = client == null;
  final llm = client ?? openLlmClient();
  try {
    final answer = await llm.complete(
      LlmRequest(
        url: url,
        headers: {
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
        },
        body: {'model': model, 'temperature': 0.7, 'messages': prompt.messages},
        plainMessages: prompt.plain,
        // No retry after a cut-off answer: the time is better spent on the
        // next message's chips. The token budget stays a thinking model's in
        // case the server ignores the switch; one that heeds it stops at the
        // twenty-odd tokens of the answer. A hosted model is asked too, even
        // with no room for thinking in its budget: one that reasons by default
        // — Sennit AI's — would spend the 120 tokens on it and write no chip.
        maxTokens: limits.forFeature(AiFeature.smartReplies).maxTokens,
        optional: limits.thinking || limits.hosted
            ? noThinkingOptions(base)
            : const {},
        timeout: timeout ?? smartReplyTimeout(base),
        cancel: cancel,
        what: 'smart replies',
      ),
    );
    if (!answer.ok) {
      debugPrint('weft: smart replies: $url answered ${answer.status}');
      return const [];
    }
    final content = answer.content;
    if (content == null) {
      debugPrint('weft: smart replies: no content in the completion');
      return const [];
    }
    final replies = parseSmartReplies(content);
    if (replies.isEmpty) {
      debugPrint(
        'weft: smart replies: nothing usable (${describeForLog(content)})',
      );
    }
    return replies;
  } on TimeoutException {
    debugPrint('weft: smart replies: $url took longer than allowed');
    rethrow;
  } on Object catch (error) {
    debugPrint('weft: smart replies against $url failed: $error');
    return const [];
  } finally {
    if (owned) llm.close();
  }
}

/// The chat completion messages for the reply chips: the chat as turns
/// through [replyPrompt], the answer the user's next turn — as JSON.
///
/// No worked example any more: as a turn it would read as part of the chat,
/// and the one there was, in German, pulled small models into German on
/// every chat. [group] is null when the caller does not know; [replyPrompt]
/// then counts the speakers.
ReplyPrompt smartReplyRequest({
  required List<String> transcript,
  bool? group,
  String? calendar,
  String memory = '',
  int? maxChars,
  String? template,
}) {
  final language = replyLanguage(transcript, fallback: '');
  return replyPrompt(
    system: renderAiPrompt(template ?? AiPrompt.smartReplies.defaultTemplate, {
      'calendar': calendarPromptBlock(calendar),
      'memory': memory,
      'language': replyLanguageRule(language),
    }),
    transcript: transcript,
    group: group,
    maxChars: maxChars,
    reminder:
        "suggest the user's replies now, ${replyLanguagePhrase(language)}, as "
        'the JSON object.',
  );
}

/// How long the chips for one message may take at [baseUrl].
///
/// The notification no longer waits for them — it is posted at once and
/// updated when they come — so this is only how long they are still worth
/// adding. A hosted API that has not answered two short lines in ten seconds
/// is not going to; a self-hosted model gets the time a cold start or a busy
/// GPU takes, while the notification is likely still being read.
///
/// The model on the phone gets a minute: the first chips after a while load
/// it from storage, and a phone reads a prompt slower than any server.
Duration smartReplyTimeout(String baseUrl) => isHostedLlm(baseUrl)
    ? const Duration(seconds: 10)
    : isOnDeviceLlm(baseUrl)
    ? const Duration(seconds: 60)
    : const Duration(seconds: 25);

/// The calendar paragraph both AI prompts end their system message with, or
/// nothing when there is no calendar to tell.
///
/// One wording for both features for the reason `transcriptLinesFor` is
/// shared: the same endpoint should not be told about the same week in two
/// different ways. "Never mention what" is there because the section carries
/// no titles to mention — a model that is not told so invents "I have a
/// meeting".
String calendarPromptBlock(String? calendar) {
  if (calendar == null || calendar.trim().isEmpty) return '';
  return '\n\nThe user\'s calendar, for when the conversation is about time:\n'
      '$calendar\n'
      'When someone asks whether the user is free, answer from this calendar. '
      'When the time they ask about is busy, say so and offer a free time '
      'instead. Never say what the user is busy with, and never promise a '
      'time the calendar shows as busy.';
}

/// Pulls at most two usable suggestions out of whatever the model said.
///
/// The happy path is the JSON object the prompt demands; the fallbacks cover
/// a model that wraps it in a code fence, leaves its brackets unbalanced, or
/// ignores the format and writes the replies as two or three plain lines.
List<String> parseSmartReplies(String content) {
  var text = content.trim();
  // Thinking models narrate before they answer. The tagged form is easy;
  // an unclosed <think> means the reasoning ran to the end and there is no
  // answer in there at all.
  text = text
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  if (RegExp(r'^<think>', caseSensitive: false).hasMatch(text)) {
    return const [];
  }
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();

  // JSON or nothing. The old line-scraping fallback turned a model's prompt
  // analysis into chips — 'Sender: Joanne (Signal)' on a real notification —
  // and no suggestion beats a nonsensical one every time.
  List<String> candidates = const [];
  final objStart = text.indexOf('{');
  final objEnd = text.lastIndexOf('}');
  if (objStart >= 0 && objEnd > objStart) {
    try {
      final parsed = jsonDecode(text.substring(objStart, objEnd + 1));
      if (parsed is Map && parsed['replies'] is List) {
        candidates = (parsed['replies'] as List).whereType<String>().toList();
      }
    } on FormatException {
      // Try the bare-array spelling below.
    }
  }
  if (candidates.isEmpty) {
    final arrayStart = text.indexOf('[');
    final arrayEnd = text.lastIndexOf(']');
    if (arrayStart >= 0 && arrayEnd > arrayStart) {
      try {
        final parsed = jsonDecode(text.substring(arrayStart, arrayEnd + 1));
        if (parsed is List) candidates = parsed.whereType<String>().toList();
      } on FormatException {
        // Not JSON: no chips.
      }
    }
  }

  // The right key and a list that never closes properly — `["Ja", "Nein"]]`
  // with the brace forgotten, or the same object written twice: the strings
  // at its start are still the replies.
  if (candidates.isEmpty) candidates = _repliesInBrokenJson(text);

  // Plain lines and nothing else: the model wrote the user's next turn, or
  // one reply per line, and only forgot the JSON around it. Not the old
  // scraping — reasoning comes as more lines or as long ones, and here every
  // line has to read as a reply, or none of them is one.
  if (candidates.isEmpty && !text.contains('{') && !text.contains('[')) {
    final lines = [
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty) _unquote(_unlisted(line)),
    ];
    if (lines.length <= _maxPlainLines && lines.every(_looksLikeReply)) {
      candidates = lines;
    }
  }

  return [
    for (final reply in candidates)
      if (_looksLikeReply(reply.trim())) reply.trim(),
  ].take(2).toList(growable: false);
}

/// The most lines an answer without JSON may have and still be read as
/// replies: the two asked for, and the third a model sometimes adds.
const int _maxPlainLines = 3;

/// The strings that open the "replies" list of an object that is not valid
/// JSON, or none.
List<String> _repliesInBrokenJson(String text) {
  final list = RegExp(r'"replies"\s*:\s*\[').firstMatch(text);
  if (list == null) return const [];
  final item = RegExp(r'\s*("(?:[^"\\]|\\.)*")\s*([,\]])');
  final replies = <String>[];
  var at = list.end;
  while (true) {
    final match = item.matchAsPrefix(text, at);
    if (match == null) return replies;
    try {
      replies.add(jsonDecode(match[1]!) as String);
    } on FormatException {
      return replies;
    }
    if (match[2] == ']') return replies;
    at = match.end;
  }
}

/// [line] without the bullet or number a list puts in front of it.
String _unlisted(String line) =>
    line.trim().replaceFirst(RegExp(r'^(?:[-*•]|[1-3][.)])\s+'), '');

/// [text] without one pair of quotation marks around all of it.
String _unquote(String text) {
  final t = text.trim();
  if (t.length < 2) return t;
  const pairs = {'"': '"', '“': '”', '„': '“', '«': '»'};
  final closing = pairs[t[0]];
  if (closing == null || !t.endsWith(closing)) return t;
  return t.substring(1, t.length - 1).trim();
}

/// Whether [line] reads as something a person would send — and not a heading
/// out of a model's untagged reasoning ("Here's a thinking process:",
/// "**Analyze User Input:**"), which is what ended up on the notification as
/// a chip.
bool _looksLikeReply(String line) {
  if (line.isEmpty || line.length > 60) return false;
  if (line.endsWith(':')) return false;
  if (line.contains('**') || line.startsWith('#')) return false;
  // A label prefix — 'Sender: …', 'User name: …' — is the model describing
  // the conversation, not answering it.
  if (RegExp(r'^[A-Za-z][A-Za-z ]{1,20}:\s').hasMatch(line)) return false;
  // Template débris: placeholder ellipses and angle brackets are the format
  // being parroted, not a reply. A reply has letters in it.
  if (line.contains('<') || line.contains('>')) return false;
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(line)) return false;
  // A link somebody in the chat told the model to pass on would go out under
  // the user's name with one tap.
  if (carriesAddress(line)) return false;
  return true;
}

/// Asks the endpoint for a trivial completion, purely to prove the wiring.
///
/// Returns null on success and the failure spelled out otherwise — the test
/// button's whole vocabulary.
Future<String?> probeLlm({
  required String baseUrl,
  required String model,
  String? apiKey,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty) return 'No base URL';
  if (model.trim().isEmpty) return 'No model name';
  final client = openLlmClient();
  try {
    final status = await client.probe(
      LlmRequest(
        url: Uri.parse('$base/chat/completions'),
        headers: {
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
        },
        body: {
          'model': model,
          'messages': [
            {'role': 'user', 'content': 'Reply with the word OK.'},
          ],
        },
        maxTokens: 8,
        timeout: llmResponseTimeout(base, LlmTask.probe),
      ),
    );
    if (status != 200) {
      return 'The server answered $status';
    }
    return null;
  } on Object catch (error) {
    return 'Could not reach the server: $error';
  } finally {
    client.close();
  }
}
