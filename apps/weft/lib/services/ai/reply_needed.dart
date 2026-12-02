import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, immutable;
import 'package:http/http.dart' as http;

import 'conversation_context.dart' show fitTranscript;
import 'llm_request.dart';
import 'quick_messages.dart' show languageNameFor;
import 'reply_prompt.dart';

/// How many messages of the chat the reply check is shown: the other
/// person's last few and the user's message before them. A question four
/// lines up is still the one waiting; the afternoon before it is not.
const int kReplyCheckMessages = 6;

/// The character budget for those lines — a couple of hundred tokens, so the
/// check costs a fraction of a reply chip.
const int kReplyCheckChars = 1200;

/// The answer is a word and a few more for the reason.
const int _maxTokens = 60;

/// The longest reason kept, in characters. It is a notification's second line.
const int kReplyCheckReasonChars = 80;

/// What the model said about a message waiting for an answer.
@immutable
class ReplyVerdict {
  const ReplyVerdict({required this.needsReply, this.reason});

  /// Whether the message asks something of the user — a question, a request,
  /// a plan waiting on them — rather than closing the conversation.
  final bool needsReply;

  /// Why, in a few words in the app's language, for the reminder; null when
  /// the model gave none.
  final String? reason;

  Map<String, Object?> toJson() => {
    'reply': needsReply,
    if (reason != null) 'reason': reason,
  };

  static ReplyVerdict? fromJson(Object? json) {
    if (json is! Map) return null;
    final reply = json['reply'];
    if (reply is! bool) return null;
    final reason = json['reason'];
    return ReplyVerdict(
      needsReply: reply,
      reason: reason is String && reason.trim().isNotEmpty
          ? reason.trim()
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReplyVerdict &&
      other.needsReply == needsReply &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(needsReply, reason);

  @override
  String toString() => 'ReplyVerdict($needsReply, $reason)';
}

/// The reply check's prompt: [transcript] as the chat turns every reply
/// feature sends ([replyPrompt]), and a question about it instead of a reply.
///
/// [language] is the app's, as an ISO 639-1 code: the reason is shown to the
/// user in the reminder, not sent to the other person.
ReplyPrompt replyNeededRequest({
  required List<String> transcript,
  required String language,
  bool? group,
}) {
  final name = languageNameFor(language) ?? 'English';
  // The turns start with the other person, so the user's message they are
  // answering would be dropped — and it is what "yes!" says yes to.
  final before = <String>[];
  for (final line in transcript) {
    if (!line.startsWith('$kOwnSpeaker: ')) break;
    before.add(line.substring(kOwnSpeaker.length + 2));
  }
  final earlier = before.isEmpty
      ? ''
      : '\n\nBefore the chat below, the user wrote:\n${before.join('\n')}';
  return replyPrompt(
    system:
        'You decide whether the user still owes the other person an answer '
        'in this chat. The other person\'s messages are the user turns; the '
        'user\'s own messages are your turns. Their latest message needs a '
        'reply when it asks a question, asks for something, makes a plan or '
        'an offer that waits on the user, or shares news a friend would '
        'answer. It needs none when it only acknowledges or closes the '
        'conversation — "ok", "thanks", "👍", "see you", "good night" — or '
        'is a plain notice nobody answers.\n\n'
        'Output ONLY a JSON object, no markdown: {"reply": true or false, '
        '"reason": "at most eight words in $name saying what they want from '
        'the user, without quoting them"}.'
        '$earlier',
    transcript: transcript,
    group: group,
    maxChars: kReplyCheckChars,
    reminder:
        'do not write a reply. Answer only whether their latest message '
        'needs one, as the JSON object.',
  );
}

/// Reads the model's answer: the JSON object asked for, or — from a model
/// that ignored the format — a bare yes or no. Null when it is neither.
ReplyVerdict? parseReplyVerdict(String content) {
  var text = content.trim();
  // A thinking model's reasoning, and a fence around the JSON.
  text = text.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start >= 0 && end > start) {
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      if (decoded is Map) {
        final raw = decoded['reply'] ?? decoded['needs_reply'];
        final reply = switch (raw) {
          final bool b => b,
          'true' || 'yes' => true,
          'false' || 'no' => false,
          _ => null,
        };
        if (reply != null) {
          final reason = decoded['reason'];
          return ReplyVerdict(
            needsReply: reply,
            reason: reason is String ? _tidyReason(reason) : null,
          );
        }
      }
    } on FormatException {
      // Not JSON after all; the word below may still say.
    }
  }
  final word = RegExp(
    r'^\W*(yes|no|true|false)\b',
    caseSensitive: false,
  ).firstMatch(text)?.group(1)?.toLowerCase();
  return switch (word) {
    'yes' || 'true' => const ReplyVerdict(needsReply: true),
    'no' || 'false' => const ReplyVerdict(needsReply: false),
    _ => null,
  };
}

String? _tidyReason(String reason) {
  var text = reason.replaceAll(RegExp(r'\s+'), ' ').trim();
  text = text.replaceAll(RegExp(r'^["“„]+|["”“]+$'), '').trim();
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  if (text.isEmpty) return null;
  if (text.length > kReplyCheckReasonChars) {
    text = '${text.substring(0, kReplyCheckReasonChars - 1).trimRight()}…';
  }
  return text;
}

/// Asks [baseUrl] whether the newest message in [transcript] needs a reply.
///
/// One small completion: the last [kReplyCheckMessages] lines, at most
/// [kReplyCheckChars] of them, and [_maxTokens] of answer, with the thinking
/// switched off. Null on anything but a readable answer — an error status, a
/// timeout, a refusal, an answer in no shape — so the caller reminds as it
/// would without a model.
Future<ReplyVerdict?> checkReplyNeeded({
  required String baseUrl,
  required String model,
  String? apiKey,
  required List<String> transcript,
  required String language,
  bool? group,
  bool thinking = true,
  http.Client? client,
  Duration? timeout,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || transcript.isEmpty) return null;
  final lines = transcript.length > kReplyCheckMessages
      ? transcript.sublist(transcript.length - kReplyCheckMessages)
      : transcript;
  final prompt = replyNeededRequest(
    transcript: fitTranscript(lines, kReplyCheckChars),
    language: language,
    group: group,
  );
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
      body: {'model': model, 'temperature': 0, 'messages': prompt.messages},
      plainMessages: prompt.plain,
      maxTokens: _maxTokens,
      optional: thinking ? noThinkingOptions(base) : const {},
      timeout: timeout ?? llmResponseTimeout(base, LlmTask.replyCheck),
      what: 'reply check',
    );
    if (!answer.ok) {
      debugPrint('weft: reply check: $url answered ${answer.status}');
      return null;
    }
    final verdict = parseReplyVerdict(answer.content ?? '');
    if (verdict == null) {
      debugPrint(
        'weft: reply check: nothing usable in ${jsonEncode(answer.content)}',
      );
    }
    return verdict;
  } on TimeoutException {
    debugPrint('weft: reply check: $url took longer than allowed');
    return null;
  } on Object catch (error) {
    debugPrint('weft: reply check against $url failed: $error');
    return null;
  } finally {
    if (owned) httpClient.close();
  }
}
