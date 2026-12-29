import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';

import 'ai_binding.dart';
import 'conversation_context.dart' show kAiContextMessages;
import '../diagnostics/log_scrubber.dart';
import 'person_memory.dart' show AiMemory, memoryPromptBlock;
import 'reply_prompt.dart' show kOwnSpeaker, messagePlaceholder, otherSpeaker;

/// How many messages of the conversation the title model is shown, the one
/// with the date included.
///
/// Under [kAiContextMessages], which is the most any AI feature may send: a
/// title needs the plan, not the afternoon. Sixteen lines is the exchange a
/// date is usually settled in — "we should try Luigi's" six messages before
/// "friday at 7?" — which is the whole reason to send more than one message.
const int kEventTitleContextMessages = 16;

/// How many of those may come *after* the message with the date. "Perfect,
/// I'll book a table at Luigi's" is often where the place is named.
const int kEventTitleFollowingMessages = 4;

/// The character budget for the transcript, a few hundred tokens: small
/// enough for a phone-sized local model to read inside the timeout.
const int kEventTitleContextChars = 2400;

/// The longest a single line may be before it is cut, so one pasted article
/// cannot spend the whole budget.
const int _lineChars = 300;

/// What marks the message the chip is under in the transcript.
const String kEventTitleMarker = '>>';

/// The conversation around [trigger] as the title prompt reads it: one
/// `Name: text` line per message, oldest first, with [trigger]'s line marked
/// [kEventTitleMarker].
///
/// Both sides, because a plan is made by both: "Luigi's?" from the user and
/// "yes! friday at 7?" from Sam is one appointment, and the half with the date
/// rarely has the rest. `You` for the user, as in `transcriptLinesFor`, so the
/// endpoint reads the same speaker the other prompts use.
///
/// Centred on [trigger] rather than on the newest message: a chip on last
/// week's message is about last week's conversation. A thread reply is read
/// with its own thread, and a room message with the room — thread replies
/// there are other conversations. The message [trigger] replies to is kept
/// even when it is older than the window, since it is what "yes, let's do
/// that" means.
///
/// Only what a person said: no redacted messages, bridge notices, auto-replies
/// or attachments without words. Edits are already applied to the body, so
/// their old versions never appear; the quoted reply fallback some clients
/// prepend is dropped, since the target is its own line.
///
/// A picture as [trigger] — a poster whose text was read on the device — is
/// its line with what [seen] made of it.
List<String> eventTitleTranscript(
  WeftMessage trigger,
  Iterable<WeftMessage> conversation, {
  int maxMessages = kEventTitleContextMessages,
  int maxFollowing = kEventTitleFollowingMessages,
  int maxChars = kEventTitleContextChars,
  String? Function(WeftMessage m)? seen,
}) {
  assert(maxMessages > 0 && maxMessages <= kAiContextMessages);
  final root = trigger.threadRootId;
  bool sameConversation(WeftMessage m) => root != null
      ? m.threadRootId == root || m.eventId == root
      : m.threadRootId == null;

  final byId = <String, WeftMessage>{};
  for (final m in conversation) {
    if (m.eventId == trigger.eventId) continue;
    if (sameConversation(m) && messageWords(m) != null) {
      byId.putIfAbsent(m.eventId, () => m);
    }
  }
  final ordered = [...byId.values, trigger]..sort(_chronological);
  final at = ordered.indexOf(trigger);
  final following = ordered
      .skip(at + 1)
      .take(maxFollowing.clamp(0, maxMessages - 1))
      .toList();
  final preceding = ordered
      .sublist(0, at)
      .reversed
      .take(maxMessages - 1 - following.length)
      .toList()
      .reversed
      .toList();

  // The message being answered, when it fell outside the window.
  String? replied;
  final targetId = trigger.replyToEventId?.trim();
  if (targetId != null && !preceding.any((m) => m.eventId == targetId)) {
    final target = conversation
        .where((m) => m.eventId == targetId && messageWords(m) != null)
        .firstOrNull;
    final preview = trigger.replyPreview;
    if (target != null) {
      replied = _line(target, _lineChars);
    } else if (preview != null &&
        !preview.isStub &&
        !preview.redacted &&
        preview.body.trim().isNotEmpty) {
      replied = _format(
        preview.senderName ?? '',
        preview.body,
        _lineChars,
        own: false,
      );
    }
    if (replied != null) {
      replied = '(replied to) $replied';
      if (preceding.length + following.length + 1 >= maxMessages &&
          preceding.isNotEmpty) {
        preceding.removeAt(0);
      }
    }
  }

  final before = [for (final m in preceding) _line(m, _lineChars)];
  final picture =
      trigger.kind == MessageKind.image && seen?.call(trigger) != null
      ? messagePlaceholder(trigger, seen: seen)
      : null;
  final marked =
      '$kEventTitleMarker ${picture == null ? _line(trigger, _lineChars * 2) : _format(trigger.senderName, picture, _lineChars * 2, own: trigger.isOwn)}';
  final after = [for (final m in following) _line(m, _lineChars)];

  // Over budget: the lines farthest back go first, then the last ones after.
  int length() => [
    ...before,
    marked,
    ...after,
    ?replied,
  ].fold(0, (n, l) => n + l.length + 1);
  while (length() > maxChars && (before.isNotEmpty || after.isNotEmpty)) {
    if (before.isNotEmpty) {
      before.removeAt(0);
    } else {
      after.removeLast();
    }
  }
  return [?replied, ...before, marked, ...after];
}

/// The newest of [conversation] as a prompt reads it: one `Name: text` line
/// per message, oldest first, with no message marked.
///
/// [eventTitleTranscript] without a trigger, for a feature that writes the
/// *next* message rather than naming an earlier one — the room's latest
/// exchange, thread replies left out as they are there. The same filter and
/// the same line shape, so every prompt reads one kind of transcript, and the
/// same budget rule: lines farthest back go first.
///
/// With a [dayMarker], a line it writes goes before the first message of
/// each day, so a prompt that must date what is said — "tomorrow" in a
/// message from last week — can. It counts toward [maxChars].
///
/// With [placeholders], a message without words — a photo, a voice note, a
/// poll — is a short placeholder line ([messagePlaceholder]) instead of left
/// out: a reply prompt needs to know that "nice!" answered a photo.
///
/// A picture [seen] has read is a line with what is in it, with
/// [placeholders] or without: then it is something said after all.
List<String> recentConversationTranscript(
  Iterable<WeftMessage> conversation, {
  int maxMessages = kEventTitleContextMessages,
  int maxChars = kEventTitleContextChars,
  String Function(DateTime day)? dayMarker,
  bool placeholders = false,
  String? Function(WeftMessage m)? seen,
}) {
  // Not bound by `kAiContextMessages`: learning from a chat reads hundreds
  // of messages when the model's window has room for them.
  assert(maxMessages > 0);
  String? words(WeftMessage m) =>
      messageWords(m) ??
      (placeholders || (seen?.call(m) != null)
          ? messagePlaceholder(m, seen: seen)
          : null);
  final byId = <String, WeftMessage>{};
  for (final m in conversation) {
    if (m.threadRootId == null && words(m) != null) {
      byId.putIfAbsent(m.eventId, () => m);
    }
  }
  final ordered = byId.values.toList()..sort(_chronological);
  final kept = ordered.skip(
    ordered.length > maxMessages ? ordered.length - maxMessages : 0,
  );
  final lines = [
    for (final m in kept)
      _format(m.senderName, words(m)!, _lineChars, own: m.isOwn),
  ];
  if (dayMarker == null) {
    var length = lines.fold(0, (n, l) => n + l.length + 1);
    while (length > maxChars && lines.length > 1) {
      length -= lines.removeAt(0).length + 1;
    }
    return lines;
  }

  final days = [
    for (final m in kept)
      if (m.timestamp.toLocal() case final at)
        DateTime(at.year, at.month, at.day),
  ];
  List<String> dated(int from) => [
    for (var i = from; i < lines.length; i++) ...[
      if (i == from || days[i] != days[i - 1]) dayMarker(days[i]),
      lines[i],
    ],
  ];
  var from = 0;
  var result = dated(from);
  while (from < lines.length - 1 &&
      result.fold(0, (n, l) => n + l.length + 1) > maxChars) {
    result = dated(++from);
  }
  return result;
}

int _chronological(WeftMessage a, WeftMessage b) {
  final byTime = a.timestamp.compareTo(b.timestamp);
  return byTime != 0 ? byTime : a.eventId.compareTo(b.eventId);
}

/// What [m] says in words, or null when it is nothing a person said — a
/// redaction, a bridge notice, an auto-reply, a photo without a caption.
String? messageWords(WeftMessage m) {
  if (m.redacted || m.isBridgeNotice || m.isNetworkNotice || m.isAutoReply) {
    return null;
  }
  final String raw;
  switch (m.kind) {
    case MessageKind.text:
      raw = m.body;
    case MessageKind.voice || MessageKind.audio:
      raw = m.transcript ?? '';
    default:
      return null;
  }
  var text = raw;
  // The spec's reply fallback: "> <@sam:x> quoted" lines, then a blank one.
  if (m.replyToEventId != null) {
    text = text.replaceFirst(RegExp(r'^(?:>[^\n]*\n)+\n?'), '');
  }
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.isEmpty ? null : text;
}

String _line(WeftMessage m, int limit) =>
    _format(m.senderName, messageWords(m) ?? m.body, limit, own: m.isOwn);

/// How many characters [m] takes in [recentConversationTranscript], its line
/// break included, or 0 when it is not in it. A voice note nobody has
/// transcribed yet counts as the longest it could be.
int transcriptLength(WeftMessage m) {
  final words =
      messageWords(m) ??
      (m.kind == MessageKind.voice && !m.redacted ? 'x' * _lineChars : null);
  if (words == null || m.threadRootId != null) return 0;
  return _format(m.senderName, words, _lineChars, own: m.isOwn).length + 1;
}

String _format(String sender, String text, int limit, {required bool own}) {
  final name = own ? kOwnSpeaker : otherSpeaker(sender);
  var words = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (words.length > limit) words = '${words.substring(0, limit - 1)}…';
  return '$name: $words';
}

/// Asks the configured LLM what to call the appointment a conversation is
/// about.
///
/// [transcript] is [eventTitleTranscript]'s output. The same
/// OpenAI-compatible chat completions call as [suggestSmartReplies], for the
/// same reason. [memory] is what the user noted and Sennit learned about the
/// chat and its people — which is how "Lea" becomes "Lea (sister)" or a
/// nickname the user uses. Returns null on any failure: the caller already has
/// a rule-made title, and a calendar entry is not the place for an error.
Future<String?> suggestEventTitle({
  required String baseUrl,
  required String model,
  String? apiKey,
  required List<String> transcript,
  LlmBudget? budget,
  AiMemory? memory,
  LlmClient? client,
  Duration? timeout,
}) async => (await suggestEventDetails(
  baseUrl: baseUrl,
  model: model,
  apiKey: apiKey,
  transcript: transcript,
  budget: budget,
  memory: memory,
  client: client,
  timeout: timeout,
))?.title;

/// What the model makes of a planned event: its [EventDetails.title], and
/// where and for how long when the chat says so.
typedef EventDetails = ({String title, String? place, int? minutes});

/// [suggestEventTitle], with the place and the length the chat names. The
/// same single request — asking for two more optional keys costs a few
/// tokens, a second round trip would cost seconds.
Future<EventDetails?> suggestEventDetails({
  required String baseUrl,
  required String model,
  String? apiKey,
  required List<String> transcript,
  LlmBudget? budget,
  AiMemory? memory,
  LlmClient? client,
  Duration? timeout,
  String? promptTemplate,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || transcript.isEmpty) {
    return null;
  }
  final limits = budget ?? LlmBudget.resolve(base);
  final room = limits.forFeature(AiFeature.eventTitle);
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
        },
        body: {
          'model': model,
          'temperature': 0.2,
          'messages': [
            {
              'role': 'system',
              'content': renderAiPrompt(
                promptTemplate ?? AiPrompt.calendarEvent.defaultTemplate,
                {
                  'memory': memoryPromptBlock(
                    memory,
                    baseUrl: base,
                    budget: limits,
                    feature: AiFeature.eventTitle,
                  ),
                },
              ),
            },
            // Worked examples, as in the reply prompt: they pin the format
            // and leave no placeholder to parrot back. The second has
            // nothing in the marked line but the time — the title is in
            // the lines around it, which is what the examples must teach.
            {
              'role': 'user',
              'content':
                  'Chat:\nLea: Hast du nächste Woche Zeit?\n'
                  'You: Dienstag geht, warum?\n'
                  '$kEventTitleMarker Lea: Dann lass uns um 14:30 zusammen '
                  'zum Zahnarzt gehen, ich hab Angst 😅\n'
                  'You: Klar, ich komm mit\n\nJSON:',
            },
            {'role': 'assistant', 'content': '{"title": "Zahnarzt mit Lea"}'},
            {
              'role': 'user',
              'content':
                  'Chat:\nSam: we should finally try that new italian '
                  'place\n'
                  'You: Luigi\'s? heard it\'s great\n'
                  '$kEventTitleMarker Sam: yes! friday at 7?\n'
                  'You: perfect, I\'ll book a table\n\nJSON:',
            },
            {
              'role': 'assistant',
              'content':
                  '{"title": "Dinner with Sam at Luigi\'s", "place": "Luigi\'s"}',
            },
            {
              'role': 'user',
              'content': 'Chat:\n${transcript.join('\n')}\n\nJSON:',
            },
          ],
        },
        maxTokens: room.maxTokens,
        optional: budgetThinkingOptions(base, thinking: limits.thinking),
        retryMaxTokens: room.retryMaxTokens,
        answered: (content) => parseEventDetails(content) != null,
        timeout: timeout ?? llmResponseTimeout(base, LlmTask.eventTitle),
        what: 'event title',
      ),
    );
    if (!answer.ok) {
      debugPrint('weft: event title: $url answered ${answer.status}');
      return null;
    }
    final content = answer.content;
    if (content == null) {
      debugPrint('weft: event title: no content in the completion');
      return null;
    }
    final details = parseEventDetails(content);
    if (details == null) {
      debugPrint(
        'weft: event title: nothing usable (${describeForLog(content)})',
      );
    }
    return details;
  } on Object catch (error) {
    debugPrint('weft: event title against $url failed: $error');
    return null;
  } finally {
    if (owned) llm.close();
  }
}

/// The title, place and length in whatever the model said, or null when it
/// gave no usable title. A place or a length that does not look like one is
/// dropped on its own; the title still stands.
EventDetails? parseEventDetails(String content) {
  final title = parseEventTitle(content);
  if (title == null) return null;
  final parsed = _eventJson(content);
  final place = parsed?['place'];
  final minutes = parsed?['minutes'];
  return (
    title: title,
    place:
        place is String &&
            place.trim().isNotEmpty &&
            place.length <= 80 &&
            !place.contains('<')
        ? place.trim()
        : null,
    minutes: minutes is num && minutes >= 5 && minutes <= 24 * 60
        ? minutes.round()
        : null,
  );
}

/// The JSON object in [content], unwrapped from thinking and fences.
Map<Object?, Object?>? _eventJson(String content) {
  var text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    final parsed = jsonDecode(text.substring(start, end + 1));
    return parsed is Map ? parsed : null;
  } on FormatException {
    return null;
  }
}

/// Pulls the title out of whatever the model said, or null.
///
/// JSON or nothing, as with reply chips: a model's untagged reasoning must
/// not become the name of somebody's dentist appointment.
String? parseEventTitle(String content) {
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
  if (parsed is! Map || parsed['title'] is! String) return null;

  final title = (parsed['title'] as String).trim().replaceAll(
    RegExp(r'\s+'),
    ' ',
  );
  if (title.isEmpty || title.length > 60) return null;
  if (title.contains('<') || title.contains('>') || title.contains('**')) {
    return null;
  }
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(title)) return null;
  return title;
}

/// Words that name no event in particular: a title that is only one of these
/// tells the calendar nothing its own "new event" placeholder would not.
const _genericTitles = {
  'appointment',
  'call',
  'calendar event',
  'date',
  'event',
  'meeting',
  'meetup',
  'new event',
  'plan',
  'plans',
  'reminder',
  'untitled',
  'besprechung',
  'ereignis',
  'erinnerung',
  'termin',
  'treffen',
  'veranstaltung',
  'verabredung',
  'événement',
  'evenement',
  'rappel',
  'rendez-vous',
  'rendez vous',
  'réunion',
  'reunion',
  'cita',
  'evento',
  'recordatorio',
  'reunión',
  'compromisso',
  'encontro',
  'lembrete',
  'reunião',
  '会议',
  '活动',
  '提醒',
  '约会',
  '见面',
};

/// Whether [title] says nothing about the event: a bare "Meeting", or
/// [message] copied out rather than named.
bool isGenericEventTitle(String title, {String? message}) {
  String plain(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s-]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final t = plain(title);
  if (t.isEmpty || _genericTitles.contains(t)) return true;
  if (message == null) return false;
  final m = plain(message);
  if (m.isEmpty) return false;
  // A short message may well *be* its title — "Zahnarzt" is both. A long one
  // repeated back is a model that did not name anything.
  return t.split(' ').length > 5 && m.startsWith(t);
}

/// The title to use: [model]'s when it names something, else [fallback], the
/// rule-made one.
String chooseEventTitle({
  required String? model,
  required String fallback,
  String? message,
}) {
  if (model == null || isGenericEventTitle(model, message: message)) {
    return fallback;
  }
  return model;
}
