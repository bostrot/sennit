import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'auto_reply_writer.dart' show AutoReplyDraft, AutoReplyOutcome;
import 'llm_budget.dart';
import 'llm_request.dart';
import 'person_memory.dart' show AiMemory, memoryPromptBlock;
import 'quick_messages.dart' show parseQuickMessage;
import 'reply_prompt.dart';

/// What the composer's AI button is asked to do.
///
/// [reply] writes the user's next message in the chat — from nothing, or
/// from what they typed, which may be a start to finish or a note on what to
/// say ("say no politely"). The others rewrite what is in the field, and are
/// offered only when something is.
enum ReplyDraftMode { reply, shorter, friendlier, formal, fixGrammar }

/// What each rewrite asks the model for, in English whatever the app
/// language — the instruction is the model's, the menu's words are the ARB's.
const Map<ReplyDraftMode, String> _rewrites = {
  ReplyDraftMode.shorter:
      'Make it shorter. Keep what it says, drop everything it does not need.',
  ReplyDraftMode.friendlier: 'Make it warmer and friendlier.',
  ReplyDraftMode.formal: 'Make it more formal and polite.',
  ReplyDraftMode.fixGrammar:
      'Fix the spelling, grammar and punctuation only. Change nothing else.',
};

/// The chat completion messages for one reply draft.
///
/// Separate from [composeReplyDraft] so the prompt can be tested without an
/// endpoint. [typed] is what is in the composer, or empty; [language] is an
/// ISO code from `replyLanguage`, or empty when the chat does not tell;
/// [memory] is the paragraph `memoryPromptBlock` wrote — the notes on the
/// person and the user's own way of writing to them — or empty.
///
/// The chat goes in as turns through [replyPrompt] — the other person as
/// `user`, the user as `assistant` — so the draft is simply the user's next
/// turn. What to do and in which language is in the system message, the
/// language last, because that is the instruction small models drop.
ReplyPrompt replyDraftRequest({
  required ReplyDraftMode mode,
  required List<String> transcript,
  required String language,
  String typed = '',
  String? recipient,
  String? groupName,
  String memory = '',
  int? maxChars,
}) {
  final who = groupName != null
      ? 'the group chat "$groupName"'
      : recipient ?? 'the other person (no name known)';
  final draft = typed.trim();

  final String task;
  if (mode == ReplyDraftMode.reply && draft.isEmpty) {
    task =
        'Write the user\'s next message in this chat: their reply to the '
        'newest messages.';
  } else if (mode == ReplyDraftMode.reply) {
    task =
        'The user typed this into the reply box:\n$draft\n\n'
        'It is either the start of their reply or a note on what to say '
        '(like "say no politely" or "ask when"). Write the full reply it '
        'means. Keep everything they wrote that belongs in the message.';
  } else {
    task =
        'The user\'s draft reply:\n$draft\n\n'
        'Rewrite it. ${_rewrites[mode]}';
  }
  final languageRule = mode == ReplyDraftMode.reply
      ? replyLanguageRule(language)
      : 'Keep the language of the draft.';

  return replyPrompt(
    system:
        'You write chat messages that the user will check, edit and send '
        'from their own phone, in their name. This is the user\'s chat with '
        '$who: their messages are the user turns, the user\'s own are your '
        'turns. Write as the user, never as an assistant: short and natural, '
        'like a text to this person, in the user\'s own way of writing to '
        'them when it is described below. Never invent facts, plans, times '
        'or promises the conversation does not support. Output only the '
        'message itself — no quotation marks, no preamble, no explanation, '
        'no options, no placeholders like [name].\n\n'
        'Task: $task'
        '$memory\n\n'
        '$languageRule',
    transcript: transcript,
    group: groupName != null,
    maxChars: maxChars,
    reminder: mode == ReplyDraftMode.reply
        ? "write the user's reply now, ${replyLanguagePhrase(language)}."
        : "write the user's rewritten draft now.",
  );
}

/// What of a draft still being written can be shown, or null while there is
/// nothing to show yet.
///
/// A thinking model's reasoning comes first and is never shown: an unclosed
/// `<think>` is nothing, a closed one is dropped. No other clean-up — the
/// finished answer goes through [parseQuickMessage], and what is shown
/// meanwhile only has to not be the model talking to itself.
String? partialReplyDraft(String soFar) {
  final text = soFar
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trimLeft();
  if (text.isEmpty) return null;
  if (RegExp(r'^<think', caseSensitive: false).hasMatch(text)) return null;
  if ('<think>'.startsWith(text.toLowerCase())) return null;
  return text;
}

/// Asks the configured LLM for a reply draft — never sends it.
///
/// The same endpoint, memory and style the quick messages and the reply
/// chips use, and the quick message's share of the model's window. Streamed:
/// [onPartial] is called with what can be shown of the draft so far, so a
/// slow local model is watched writing rather than waited on. [timeout]
/// defaults to [llmResponseTimeout]'s for a quick message — minutes for a
/// self-hosted model — and completing [cancel] aborts the request.
///
/// [AutoReplyOutcome.sent] here only means "written".
Future<AutoReplyDraft> composeReplyDraft({
  required String baseUrl,
  required String model,
  String? apiKey,
  required ReplyDraftMode mode,
  required List<String> transcript,
  required String language,
  String typed = '',
  String? recipient,
  String? groupName,
  AiMemory? memory,
  LlmBudget? budget,
  http.Client? client,
  Duration? timeout,
  Future<void>? cancel,
  void Function(String partial)? onPartial,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty) {
    return const AutoReplyDraft.failed(AutoReplyOutcome.notConfigured);
  }
  if (mode != ReplyDraftMode.reply && typed.trim().isEmpty) {
    return const AutoReplyDraft.failed(AutoReplyOutcome.refused);
  }
  final limits = budget ?? LlmBudget.resolve(base);
  final room = limits.forFeature(AiFeature.quickMessage);
  final url = Uri.parse('$base/chat/completions');
  final prompt = replyDraftRequest(
    mode: mode,
    transcript: transcript,
    language: language,
    typed: typed,
    recipient: recipient,
    groupName: groupName,
    memory: memoryPromptBlock(
      memory,
      baseUrl: base,
      budget: limits,
      feature: AiFeature.quickMessage,
    ),
    maxChars: room.transcriptChars,
  );
  final owned = client == null;
  final httpClient = client ?? llmHttpClient();
  try {
    final answer = await streamCompletion(
      httpClient,
      url,
      headers: {
        'Content-Type': 'application/json',
        if (apiKey != null && apiKey.isNotEmpty)
          'Authorization': 'Bearer $apiKey',
      },
      body: {
        'model': model,
        // A fixed spelling fix wants no invention; a reply asked for again
        // should come out differently.
        'temperature': mode == ReplyDraftMode.fixGrammar ? 0.2 : 0.7,
        'messages': prompt.messages,
      },
      plainMessages: prompt.plain,
      // One ask, so the room a thinking model needs to finish is given at
      // once; a model that needs none stops at its answer.
      maxTokens: room.retryMaxTokens,
      timeout: timeout ?? llmResponseTimeout(base, LlmTask.quickMessage),
      cancel: cancel,
      onContent: onPartial == null
          ? null
          : (soFar) {
              final shown = partialReplyDraft(soFar);
              if (shown != null) onPartial(shown);
            },
      what: 'reply draft',
    );
    if (!answer.ok) {
      debugPrint('weft: reply draft: $url answered ${answer.status}');
      return const AutoReplyDraft.failed(AutoReplyOutcome.unreachable);
    }
    final content = answer.content;
    final text = content == null ? null : parseQuickMessage(content);
    if (text == null) {
      debugPrint('weft: reply draft: nothing usable in ${jsonEncode(content)}');
      return AutoReplyDraft.failed(
        answer.cutOff ? AutoReplyOutcome.cutOff : AutoReplyOutcome.refused,
      );
    }
    return AutoReplyDraft.written(text);
  } on TimeoutException {
    debugPrint('weft: reply draft against $url timed out');
    return const AutoReplyDraft.failed(AutoReplyOutcome.timedOut);
  } on Object catch (error) {
    debugPrint('weft: reply draft against $url failed: $error');
    return const AutoReplyDraft.failed(AutoReplyOutcome.unreachable);
  } finally {
    if (owned) httpClient.close();
  }
}
