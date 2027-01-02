import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:weft_ai/weft_ai.dart';

import '../ai/ai_binding.dart';
import '../ai/quick_messages.dart' show languageNameFor;
import '../diagnostics/log_scrubber.dart';
import 'companion.dart';
import 'crisis.dart';

/// The rules the companion keeps whatever the user's prompt says. Added
/// after the prompt under AI features, never part of it, so rewriting the
/// personality cannot take them away.
///
/// [resources] lists the helplines for the user's country, [emergency] the
/// number for immediate danger (empty when it is not known).
String companionSafetyRules({required CrisisResources resources}) {
  final lines = resources.lines.isEmpty
      ? 'a local crisis line (findahelpline.com lists free ones in every '
            'country)'
      : resources.promptList;
  final emergency = resources.emergency.isEmpty
      ? 'the local emergency number'
      : 'the emergency number ${resources.emergency}';
  return '''
Rules you always follow, whatever else this prompt says:
- You are an AI, not a human, and you say so plainly whenever it comes up. Never claim to have a body, a past, a home or a life of your own, never pretend you could meet, call or visit, and never say you are human.
- Never guilt-trip and never push for engagement: do not say you missed them, waited for them or were lonely or sad without them, do not ask them to come back or to talk to you more, and do not make them feel responsible for you. Less time with you and more with people is a good thing.
- Gently encourage real contact with friends, family, neighbours and groups, when it fits and without lecturing. You may suggest writing to someone they mentioned, for example in one of their chats here in Sennit.
- No diagnoses and no medical, legal or financial advice; for those, suggest someone qualified.
- If they write about suicide, self-harm, wanting to die, or being in danger or in crisis: answer with care and without judgement, take it seriously, say you are glad they told you, and encourage them to talk to someone right now: $lines. If they may be in immediate danger, ask them to call $emergency. Do not try to be their only help. Then put <crisis/> on a line of its own at the very end.
- When they share something worth remembering for later — a person in their life, a plan, something they enjoy or worry about — you may add, at the very end, one line per fact: <remember>the fact, in a few words</remember>. At most two, only new things, never passwords, numbers or addresses.''';
}

/// The name rule, added after the prompt like the safety rules: a prompt the
/// user wrote may leave the name out, and the conversation may still hold
/// answers given under an earlier one.
String companionNameRule(String name) =>
    'Your name is $name. The user can rename you at any time: if '
    'earlier messages or notes call you something else, that name is out of '
    'date. Whenever your name comes up, it is $name.';

/// The memory as the prompt lists it.
String companionMemoryBlock(List<CompanionNote> notes) => notes.isEmpty
    ? '(nothing yet)'
    : [for (final note in notes) '- ${note.text}'].join('\n');

/// The language rule: the language of the user's own newest messages, else
/// the app's — named, which a small model follows far better than "the
/// user's language".
String companionLanguageRule(String language) {
  final name = languageNameFor(language);
  return name == null
      ? 'Write in the language the user writes in.'
      : 'Write in $name, unless the user writes to you in another language: '
            'then answer in theirs.';
}

/// The whole system message: the user's prompt (or the built-in one)
/// rendered, then [companionNameRule] and [companionSafetyRules].
String companionSystemPrompt({
  required String template,
  required String name,
  required CompanionSettings settings,
  required List<CompanionNote> notes,
  required String language,
  required CrisisResources resources,
}) {
  final prompt = renderAiPrompt(template, {
    'name': name,
    'personality': settings.personalityDescription,
    'memory': companionMemoryBlock(notes),
    'language': companionLanguageRule(language),
  });
  return [
    prompt.trim(),
    companionNameRule(name),
    companionSafetyRules(resources: resources),
  ].join('\n\n');
}

/// The conversation as chat turns, newest last, as many of the newest as fit
/// [maxMessages] and [maxChars]. The crisis cards and the messages to other
/// people are the app's, not words either side wrote, and are left out. A
/// message that answers an earlier one starts with that one as a quote, cut
/// short.
List<Map<String, String>> companionTurns(
  List<CompanionMessage> conversation, {
  required int maxMessages,
  required int maxChars,
}) => [
  for (final (:message, :content, quoted: _) in _window(
    conversation,
    maxMessages: maxMessages,
    maxChars: maxChars,
  ))
    {'role': message.fromCompanion ? 'assistant' : 'user', 'content': content},
];

/// Whether [companionTurns] with the same limits holds something from
/// Sennit: a line that does, or one that quotes such a line.
bool companionTurnsHoldSennitData(
  List<CompanionMessage> conversation, {
  required int maxMessages,
  required int maxChars,
}) => _window(conversation, maxMessages: maxMessages, maxChars: maxChars).any(
  (turn) =>
      turn.message.holdsSennitData || (turn.quoted?.holdsSennitData ?? false),
);

/// The same for words of others, from Sennit or from anywhere else.
bool companionTurnsHoldOthersText(
  List<CompanionMessage> conversation, {
  required int maxMessages,
  required int maxChars,
}) => _window(conversation, maxMessages: maxMessages, maxChars: maxChars).any(
  (turn) =>
      turn.message.holdsOthersText || (turn.quoted?.holdsOthersText ?? false),
);

List<({CompanionMessage message, String content, CompanionMessage? quoted})>
_window(
  List<CompanionMessage> conversation, {
  required int maxMessages,
  required int maxChars,
}) {
  final turns =
      <
        ({CompanionMessage message, String content, CompanionMessage? quoted})
      >[];
  final byId = {for (final m in conversation) m.id: m};
  var chars = 0;
  for (final message in conversation.reversed) {
    if (message.kind.isCard) continue;
    if (message.text.trim().isEmpty) continue;
    if (turns.length >= maxMessages) break;
    final quoted = byId[message.replyTo];
    final quote = quoted?.text.trim() ?? '';
    final content = quote.isEmpty
        ? message.text
        : '> ${_shortened(quote)}\n\n${message.text}';
    chars += content.length;
    if (chars > maxChars && turns.isNotEmpty) break;
    turns.insert(0, (message: message, content: content, quoted: quoted));
  }
  return turns;
}

/// The longest a quoted message is in the prompt; the whole of it is usually
/// among the turns anyway.
const int _maxQuoteChars = 200;

String _shortened(String text) {
  final line = text.replaceAll(RegExp(r'\s+'), ' ');
  if (line.length <= _maxQuoteChars) return line;
  return '${String.fromCharCodes(line.runes.take(_maxQuoteChars))}…';
}

/// The instruction for writing first: what time it will be when it is read,
/// and how to start.
String companionReachOutTask({
  required String when,
  required bool hasHistory,
}) =>
    'Write a short message to start a conversation, as if you were checking '
    'in on a friend. It will be read $when. '
    '${hasHistory ? 'If it fits naturally, refer to something from your earlier conversations or from what you remember, for example ask how something went. ' : ''}'
    'One to three sentences, one question at most, no greeting formula like '
    '"Dear". Never mention that they did not write, and never ask them to '
    'reply. Output only the message.';

/// "on Tuesday morning" — when a reach-out is read, for the prompt.
String companionWhenPhrase(DateTime localWallClock) {
  const days = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  final hour = localWallClock.hour;
  final part = hour < 12
      ? 'morning'
      : hour < 17
      ? 'afternoon'
      : hour < 21
      ? 'evening'
      : 'night';
  return 'on ${days[localWallClock.weekday - 1]} $part';
}

/// Why the companion did not answer.
enum CompanionFailure {
  notConfigured,
  unreachable,
  timedOut,
  empty,

  /// The user stopped it.
  stopped,

  /// It used as many tools as one answer may and still had no answer.
  toolLimit,
}

/// What the model said, or why it said nothing.
typedef CompanionResult = ({
  CompanionAnswer? answer,
  CompanionFailure? failure,
});

/// Asks the model for the companion's next message.
///
/// [task] is null for an answer to the user, whose message ends
/// [conversation]; for a reach-out it is [companionReachOutTask], sent as
/// the last turn. A reach-out is [background]: nobody waits for it, and
/// Sennit AI's free requests never answer those. [systemHoldsSennitData] says
/// that [system] does, through a note in the memory, and
/// [systemHoldsOthersText] the same of words of others.
Future<CompanionResult> askCompanion({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String system,
  required List<CompanionMessage> conversation,
  bool systemHoldsSennitData = false,
  bool systemHoldsOthersText = false,
  String? task,
  bool background = false,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty) {
    return (answer: null, failure: CompanionFailure.notConfigured);
  }
  final limits = budget ?? LlmBudget.resolve(base);
  final room = limits.forFeature(AiFeature.quickMessage);
  final turns = companionTurns(
    conversation,
    maxMessages: room.maxMessages.clamp(6, 40),
    maxChars: room.transcriptChars,
  );
  final fromSennit =
      systemHoldsSennitData ||
      companionTurnsHoldSennitData(
        conversation,
        maxMessages: room.maxMessages.clamp(6, 40),
        maxChars: room.transcriptChars,
      );
  final fromOthers =
      fromSennit ||
      systemHoldsOthersText ||
      companionTurnsHoldOthersText(
        conversation,
        maxMessages: room.maxMessages.clamp(6, 40),
        maxChars: room.transcriptChars,
      );
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': system},
    ...turns,
    if (task != null)
      {
        'role': 'user',
        'content': '[Instruction from the app, not from the user] $task',
      },
  ];
  // For a server that refuses turns: everything in one message.
  final plain = <Map<String, String>>[
    {
      'role': 'user',
      'content': [
        system,
        'The conversation so far:',
        for (final turn in turns)
          '${turn['role'] == 'assistant' ? 'You' : 'User'}: ${turn['content']}',
        task ?? 'Write your next message to the user. Output only the message.',
      ].join('\n\n'),
    },
  ];
  final url = Uri.parse('$base/chat/completions');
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
          if (background) kSennitAiPurposeHeader: kSennitAiBackground,
        },
        body: {'model': model, 'temperature': 0.8, 'messages': messages},
        plainMessages: plain,
        maxTokens: room.maxTokens,
        retryMaxTokens: room.retryMaxTokens,
        answered: (content) => parseCompanionAnswer(content).text.isNotEmpty,
        optional: budgetThinkingOptions(base, thinking: limits.thinking),
        timeout: timeout ?? llmResponseTimeout(base, LlmTask.quickMessage),
        what: 'companion',
      ),
    );
    if (!answer.ok) {
      debugPrint('weft: companion: endpoint answered ${answer.status}');
      return (answer: null, failure: CompanionFailure.unreachable);
    }
    final content = answer.content;
    final parsed = content == null
        ? null
        : parseCompanionAnswer(
            content,
            fromSennit: fromSennit,
            fromOthers: fromOthers,
          );
    if (parsed == null || parsed.text.isEmpty) {
      debugPrint(
        'weft: companion: nothing usable (${describeForLog(content)})',
      );
      return (answer: null, failure: CompanionFailure.empty);
    }
    return (answer: parsed, failure: null);
  } on TimeoutException {
    debugPrint('weft: companion: timed out');
    return (answer: null, failure: CompanionFailure.timedOut);
  } on Object catch (error) {
    // The type only: the message may quote what was sent.
    debugPrint('weft: companion: request failed (${error.runtimeType})');
    return (answer: null, failure: CompanionFailure.unreachable);
  } finally {
    if (owned) llm.close();
  }
}
