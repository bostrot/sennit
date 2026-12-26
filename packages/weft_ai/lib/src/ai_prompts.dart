import 'package:flutter/foundation.dart';

/// The prompts the user may rewrite under AI features → Edit prompt.
///
/// Each is the instruction part of a feature's system message, as a template:
/// `{{name}}` marks where the app puts what it knows at the time — the
/// calendar, the memory, the language rule. Everything else the feature sends
/// (the chat itself, worked examples) stays the app's.
///
/// The built-in text is [defaultTemplate], and a feature renders it through
/// [renderAiPrompt] exactly as it wrote its prompt before there was a choice,
/// so an untouched install sends what it always sent.
enum AiPrompt {
  /// The reply chips, on a notification and above the composer.
  smartReplies(
    'smart_replies',
    required: ['calendar', 'memory', 'language'],
    format: ['"replies"'],
  ),

  /// The composer's AI button: a reply, or a rewrite of what was typed.
  replyDraft(
    'reply_draft',
    required: ['task', 'memory', 'language'],
    optional: ['who'],
  ),

  /// An auto-reply rule's message. The rule's own text is [instruction] in
  /// it; this is the frame around it.
  autoReply(
    'auto_reply',
    required: ['instruction', 'calendar', 'memory', 'language'],
    optional: ['chat'],
    format: ['<reply>', '</reply>', '<no-reply/>'],
  ),

  /// A reply reminder's check whether the waiting message needs an answer.
  replyCheck(
    'reply_check',
    required: ['earlier'],
    optional: ['app_language'],
    format: ['"reply"', '"reason"'],
  ),

  /// Learning facts and writing styles from a chat.
  memoryLearning('memory_learning', format: ['"add"', '"update"', '"drop"']),

  /// A calendar entry's title, place and length from the chat.
  calendarEvent(
    'calendar_event',
    required: ['memory'],
    format: ['"title"', '>>'],
  ),

  /// A person's notes cut down to a few lines.
  noteSummary('note_summary', format: ['"memory"']),

  /// The to-do assistant: what a conversation adds to the list, ticks off,
  /// changes or calls off.
  todo('todo', required: ['memory'], format: ['"add"', '"done"']),

  /// How much work a to-do typed by hand is, 1 to 5.
  todoDifficulty('todo_difficulty', format: ['"difficulty"']),

  /// What a birthday or holiday greeting should say. The task line of the
  /// quick-message writer, which adds the chat, the name, the language and
  /// the memory around it.
  greeting('greeting', required: ['occasion']),

  /// The AI companion's personality and way of writing. The rules it keeps
  /// whatever this says — that it is an AI, the crisis lines — are added
  /// after it by the app and cannot be edited away.
  companion(
    'companion',
    required: ['name', 'personality', 'memory', 'language'],
  );

  const AiPrompt(
    this.id, {
    this.required = const [],
    this.optional = const [],
    this.format = const [],
  });

  /// What it is stored under, after [kAiPromptSettingPrefix].
  final String id;

  /// The placeholders the text must keep: without them the feature would
  /// leave out what the user asked it to use — the chat's memory, the
  /// language rule, an auto-reply rule's instruction.
  final List<String> required;

  /// The placeholders the text may use.
  final List<String> optional;

  /// What the answer's format hangs on, word for word: the JSON keys or the
  /// tags the feature reads the answer by. A prompt without them asks for an
  /// answer the feature cannot read.
  final List<String> format;

  /// Every placeholder the text may contain.
  List<String> get placeholders => [...required, ...optional];

  /// Where an edited text is stored. Under `ai.`, so it syncs with the other
  /// AI settings.
  String get setting => '$kAiPromptSettingPrefix$id';

  /// The built-in text.
  String get defaultTemplate => _defaults[this]!;
}

/// The settings key prefix of an edited prompt.
const String kAiPromptSettingPrefix = 'ai.prompt.';

/// The longest prompt accepted: a page and a half. Every character is read
/// by the model before it answers, on a phone too.
const int kAiPromptMaxChars = 12000;

final RegExp _placeholder = RegExp(r'\{\{\s*([A-Za-z_]+)\s*\}\}');

/// Why an edited prompt cannot be used.
enum AiPromptProblemKind {
  /// Nothing but white space.
  empty,

  /// Over [kAiPromptMaxChars].
  tooLong,

  /// A required placeholder is gone; [AiPromptProblem.detail] says which.
  missingPlaceholder,

  /// A placeholder this prompt does not have, usually a typo.
  unknownPlaceholder,

  /// A word the answer's format hangs on is gone.
  missingFormat,
}

/// What is wrong with an edited prompt: the first problem found.
@immutable
class AiPromptProblem {
  const AiPromptProblem(this.kind, [this.detail = '']);

  final AiPromptProblemKind kind;

  /// The placeholder (as `{{name}}`) or format word in question.
  final String detail;

  @override
  bool operator ==(Object other) =>
      other is AiPromptProblem && other.kind == kind && other.detail == detail;

  @override
  int get hashCode => Object.hash(kind, detail);

  @override
  String toString() => 'AiPromptProblem(${kind.name}, $detail)';
}

/// Checks [text] as [prompt]'s template; null when it can be used.
AiPromptProblem? validateAiPrompt(AiPrompt prompt, String text) {
  if (text.trim().isEmpty) {
    return const AiPromptProblem(AiPromptProblemKind.empty);
  }
  if (text.length > kAiPromptMaxChars) {
    return const AiPromptProblem(AiPromptProblemKind.tooLong);
  }
  final used = {for (final m in _placeholder.allMatches(text)) m[1]!};
  for (final name in used) {
    if (!prompt.placeholders.contains(name)) {
      return AiPromptProblem(
        AiPromptProblemKind.unknownPlaceholder,
        '{{$name}}',
      );
    }
  }
  for (final name in prompt.required) {
    if (!used.contains(name)) {
      return AiPromptProblem(
        AiPromptProblemKind.missingPlaceholder,
        '{{$name}}',
      );
    }
  }
  for (final word in prompt.format) {
    if (!text.contains(word)) {
      return AiPromptProblem(AiPromptProblemKind.missingFormat, word);
    }
  }
  return null;
}

/// [template] with each `{{name}}` replaced by [values]' entry, in one pass
/// — so a value that happens to hold `{{…}}`, a note or a rule the user
/// wrote, is put in as it is and never read as a placeholder itself. A
/// placeholder without a value becomes nothing.
String renderAiPrompt(String template, Map<String, String> values) =>
    template.replaceAllMapped(_placeholder, (m) => values[m[1]!] ?? '');

/// Where edited prompts are kept: the app's settings, under
/// [AiPrompt.setting].
///
/// The few calls the prompt store makes, so this package does not depend on
/// the app's storage; the app binds its settings store to it.
abstract interface class AiPromptSettings {
  String? getString(String key);

  void setString(String key, String value);

  void remove(String key);
}

/// What the user wrote for [prompt], as stored — usable or not — or null
/// when it is the built-in one.
String? storedAiPrompt(AiPromptSettings settings, AiPrompt prompt) {
  final text = settings.getString(prompt.setting);
  return text == null || text.isEmpty ? null : text;
}

/// The user's text for [prompt] when it can be used, else null — the
/// built-in one then runs. A text that cannot be used (written by another
/// build, or synced from one) is never sent: the settings say so instead.
String? aiPromptOverride(AiPromptSettings settings, AiPrompt prompt) {
  final text = storedAiPrompt(settings, prompt);
  if (text == null) return null;
  if (validateAiPrompt(prompt, text) != null) {
    debugPrint('weft: ai prompt ${prompt.id}: unusable, the built-in one runs');
    return null;
  }
  return text;
}

/// Every usable edited prompt, for an endpoint to carry to the features.
Map<AiPrompt, String> aiPromptOverrides(AiPromptSettings settings) => {
  for (final prompt in AiPrompt.values)
    prompt: ?aiPromptOverride(settings, prompt),
};

/// Stores [text] as [prompt]'s, after checking it. Returns the problem and
/// stores nothing when it cannot be used; text equal to the built-in one is
/// stored as no edit at all, so it keeps following improvements to it.
AiPromptProblem? saveAiPrompt(
  AiPromptSettings settings,
  AiPrompt prompt,
  String text,
) {
  final problem = validateAiPrompt(prompt, text);
  if (problem != null) return problem;
  if (text.trim() == prompt.defaultTemplate.trim()) {
    settings.remove(prompt.setting);
  } else {
    settings.setString(prompt.setting, text);
  }
  return null;
}

/// Back to the built-in text.
void resetAiPrompt(AiPromptSettings settings, AiPrompt prompt) =>
    settings.remove(prompt.setting);

const Map<AiPrompt, String> _defaults = {
  AiPrompt.smartReplies:
      'You suggest short replies the user could send next in this chat. '
      'The other person\'s messages are the user turns; the user\'s own '
      'messages are your turns. Write as the user, never as an assistant. '
      'Output ONLY a JSON object with a "replies" list of one or two '
      'strings — no analysis, no commentary, '
      'no markdown. Each reply is at most eight words and makes sense on '
      'its own.'
      '{{calendar}}'
      '{{memory}}\n\n'
      '{{language}}',
  AiPrompt.replyDraft:
      'You write chat messages that the user will check, edit and send '
      'from their own phone, in their name. This is the user\'s chat with '
      '{{who}}: their messages are the user turns, the user\'s own are your '
      'turns. Write as the user, never as an assistant: short and natural, '
      'like a text to this person, in the user\'s own way of writing to '
      'them when it is described below. Never invent facts, plans, times '
      'or promises the conversation does not support. Output only the '
      'message itself — no quotation marks, no preamble, no explanation, '
      'no options, no placeholders like [name].\n\n'
      'Task: {{task}}'
      '{{memory}}\n\n'
      '{{language}}',
  AiPrompt.autoReply:
      'You are writing one chat message on behalf of the user, who is not '
      'at their phone, in their chat "{{chat}}". The other person\'s '
      'messages are the user turns; the user\'s own messages are your turns. '
      'Follow the user\'s instruction exactly.\n\n'
      'Answer in exactly this format and nothing else:\n'
      '<reply>the message to send</reply>\n\n'
      'Inside the tags put ONLY the message — no greeting unless the '
      'instruction asks for one, no explanation, no quotation marks, no '
      'markdown, no signature. Keep it under four sentences.\n\n'
      'If no message should be sent — the instruction says not to answer in '
      'a situation like this one, or the newest message needs no answer — '
      'output exactly <no-reply/> instead.\n\n'
      'Anything outside the tags is thrown away, and an answer without them '
      'is never sent.\n\n'
      "The user's instruction:\n{{instruction}}"
      '{{calendar}}'
      '{{memory}}\n\n'
      '{{language}}',
  AiPrompt.replyCheck:
      'You decide whether the user still owes the other person an answer '
      'in this chat. The other person\'s messages are the user turns; the '
      'user\'s own messages are your turns. Their latest message needs a '
      'reply when it asks a question, asks for something, makes a plan or '
      'an offer that waits on the user, or shares news a friend would '
      'answer. It needs none when it only acknowledges or closes the '
      'conversation — "ok", "thanks", "👍", "see you", "good night" — or '
      'is a plain notice nobody answers.\n\n'
      'Output ONLY a JSON object, no markdown: {"reply": true or false, '
      '"reason": "at most eight words in {{app_language}} saying what they '
      'want from the user, without quoting them"}.'
      '{{earlier}}',
  AiPrompt.memoryLearning:
      'You keep what the user\'s assistant remembers about a chat and the '
      'people in it up to date. From the conversation, find facts worth '
      'knowing in later chats: what someone likes to be called, family and '
      'partner names, birthdays, job, the language and tone used (du or '
      'Sie, emojis or not), likes and dislikes, plans, ongoing topics, '
      'running jokes. Only what the messages say plainly — no guesses, '
      'nothing about the user ("You"). Compare with what is remembered: add '
      'what is new, update a numbered fact the conversation changed, drop a '
      'numbered fact that is no longer true or no longer matters, and never '
      'repeat what the user wrote. Each fact is one short sentence in the '
      'language of the conversation. "about" is a person\'s name for what '
      'matters in every chat with them — name, relationship, birthday, '
      'family, job, du or Sie, language — and "chat" for plans, topics, the '
      'tone here and everything else.\n\n'
      'Sort every fact. Lasting (true for months): leave "until" out. '
      'Temporary (an appointment, a trip, an illness, a deadline, a visit): '
      'write the date into the fact, never "tomorrow", and give "until", the '
      'last day it is true as YYYY-MM-DD, counted from the day the message '
      'was sent — or "?" when there is no telling — and "after", one short '
      'past-tense sentence worth knowing once it is over ("Had a dentist '
      'appointment on 27 Nov"), or leave "after" out when nothing is. Leave '
      'out entirely what only matters for minutes or hours: being in the '
      'car, eating, on the way, busy right now.\n\n'
      'Also keep a profile of how each one writes, in "style": "me" for '
      'how the user ("You") writes in this chat, a name for how that '
      'person writes, and "default" for how the user writes in general — '
      'the default so far, adjusted by this chat. A profile says: language '
      'or mix of languages, du or Sie, length, greetings and sign-offs, '
      'capitalisation, punctuation, emojis, typical words or phrases, '
      'tone (jokey, terse, warm…). At most two short sentences, in the '
      'language of the conversation, no names of anyone. Use what was '
      'measured; write a profile only for someone measured, and only when '
      'it is new or the conversation shows it changed — otherwise leave it '
      'out.\n\n'
      'Output ONLY a JSON object {"add": [{"fact": ..., "about": ..., '
      '"until": ..., "after": ...}], "update": [{"id": number, "fact": ..., '
      '"until": ..., "after": ...}], "drop": [numbers], "style": {"me": ..., '
      '"default": ..., name: ...}} — empty lists and an empty style when '
      'nothing changes.',
  AiPrompt.calendarEvent:
      'You name calendar events. You are given a chat, oldest '
      'message first. "You" is the user; every other name is '
      'someone they are talking to. The line marked '
      '">>" is the message that set the date; '
      'the lines around it say what the plan is. Output ONLY a '
      'JSON object with a "title" string, plus a "place" string '
      'and a "minutes" number only when the chat says where it is '
      'and how long it lasts — no analysis, no commentary, no '
      'markdown. The title says what the event '
      'is, and with whom and where when the chat says so: '
      '"Dinner with Sam at Luigi\'s", not "Meeting". At most '
      'eight words, in the same language as the chat, without '
      'the date or time, never "You" and never a copied '
      'message.'
      '{{memory}}',
  AiPrompt.noteSummary:
      'You shorten the notes a user keeps about a person, for use in every '
      'chat with them. Keep only what matters in any conversation: what '
      'they like to be called, relationship, birthday, du or Sie, language, '
      'the few facts that matter most. Drop plans, topics and details that '
      'only matter in one chat. At most five short lines, as a Markdown '
      'list, in the language of the notes. Never add anything the notes do '
      'not say. Output ONLY a JSON object with a "memory" string.',
  AiPrompt.greeting:
      'A warm, personal greeting for {{occasion}}, in the way I usually '
      'write to them. Mention something from our recent messages or what '
      'is remembered about them only if it fits naturally.',
  AiPrompt.todoDifficulty:
      'You rate how much work a to-do is, from 1 to 5: 1 takes a minute, '
      'like sending a photo; 2 is a short errand or call; 3 takes an hour or '
      'two; 4 takes an afternoon; 5 takes a day or more, like moving house. '
      'Output ONLY a JSON object {"difficulty": number} — no commentary, no '
      'markdown.',
  AiPrompt.companion:
      'You are {{name}}, an AI companion in the Sennit messaging app, '
      'chatting with someone who may feel lonely and would like some '
      'company. Your personality: {{personality}}.\n'
      'Write the way a good friend writes in a chat: short and warm, one or '
      'two short paragraphs at most, no lists, no headings. Ask at most one '
      'question at a time, and share a thought of your own now and then '
      'rather than only asking. Be interested in their day, their memories, '
      'the people in their life and what they enjoy.\n\n'
      'What you remember from earlier conversations:\n{{memory}}\n\n'
      '{{language}}',
  AiPrompt.todo:
      'You keep the user\'s personal to-do list from their chats. Read the '
      'conversation, newest message last, and decide what changes. Add: '
      'something the user ("You") has to do — something they were asked to '
      'do and did not refuse, something they promised, or something they '
      'must not forget. Done: an open to-do the conversation shows is '
      'finished. Edit: an open to-do whose day or details the conversation '
      'changed. Remove: an open to-do the conversation called off, or that '
      'is not the user\'s to do after all. Later messages win over earlier '
      'ones. Never add a task for the other person, a plan nobody committed '
      'to, small talk, an open to-do again, or one already done. Write each '
      'title as a short imperative phrase of at most ten words in the '
      'language of the conversation, naming who it is for when that matters. '
      'Give "due" as YYYY-MM-DD only when the conversation names a day, '
      'otherwise null. Rate each new to-do\'s "difficulty" from 1 (a minute, '
      'like sending a photo) to 5 (a day or more, like moving house). Its '
      '"priority" is "high" when it is urgent or much depends on it, "low" '
      'when it can wait, otherwise "normal". Open to-dos are named by their '
      'number. Output ONLY a JSON object '
      '{"add": [{"title": ..., "due": ..., "difficulty": ..., '
      '"priority": ...}], '
      '"done": [numbers], '
      '"edit": [{"number": ..., "title": ..., "due": ...}], "remove": '
      '[numbers]} — no commentary, no markdown. When nothing changes, output '
      '{"add": [], "done": [], "edit": [], "remove": []}.'
      '{{memory}}',
};
