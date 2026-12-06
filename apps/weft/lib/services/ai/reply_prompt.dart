import 'package:weft_domain/weft_domain.dart';

import 'conversation_context.dart' show fitTranscript;
import 'quick_messages.dart' show detectChatLanguage, languageNameFor;

/// The speaker every transcript line gives the user's own messages.
///
/// `transcriptLinesFor` and `recentConversationTranscript` both write it, and
/// [replyPrompt] reads it back to tell the two sides apart: the user's lines
/// become `assistant` turns, everyone else's `user` turns.
const String kOwnSpeaker = 'You';

/// What a message with no words in it reads as in a reply prompt, or null
/// for one that is nothing a person sent.
///
/// A photo, a voice note or a poll is still something the other person said,
/// and "nice!" after a photo is a reply to it — leaving the line out made the
/// model answer the message before. English whatever the app language: the
/// prompt is the model's, not the user's, and the language the reply is
/// written in is pinned separately.
///
/// [seen] is what was made of a picture — see `ImageReader` — when it was
/// read: what it shows and the words on it, so "see you there!" after a
/// poster is answered knowing where "there" is.
String? messagePlaceholder(
  WeftMessage m, {
  String? Function(WeftMessage m)? seen,
}) {
  if (m.redacted || m.isBridgeNotice || m.isNetworkNotice || m.isAutoReply) {
    return null;
  }
  if (m.isReaction) return '[reacted ${m.reactionKey}]';
  // A body beside a separate file name is a caption.
  final caption = m.attachmentName != null && m.body.trim().isNotEmpty
      ? ': ${m.body.replaceAll(RegExp(r'\s+'), ' ').trim()}'
      : '';
  return switch (m.kind) {
    MessageKind.image => '[photo$caption${_reading(seen?.call(m))}]',
    MessageKind.video => '[video$caption]',
    MessageKind.voice || MessageKind.audio => '[voice message]',
    MessageKind.file => '[file$caption]',
    MessageKind.location => '[location]',
    MessageKind.sticker => '[sticker]',
    MessageKind.poll => '[poll: ${m.poll?.question ?? m.body}]',
    MessageKind.event => '[calendar invite]',
    MessageKind.text => null,
  };
}

String _reading(String? text) {
  final words = text?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  return words.isEmpty ? '' : ' | in the picture: $words';
}

/// The speaker name a transcript line gives someone other than the user.
///
/// Never [kOwnSpeaker]: a contact who calls themselves "You" would otherwise
/// read back as the user.
String otherSpeaker(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'Someone';
  return trimmed == kOwnSpeaker ? '$kOwnSpeaker (them)' : trimmed;
}

/// One transcript line, split into who said it and what.
typedef _Line = ({bool own, String sender, String text});

/// [line] split at its `Name: ` prefix, or null for a line that has none —
/// a day marker, or a line the model was never meant to read as speech.
_Line? _split(String line) {
  final at = line.indexOf(': ');
  if (at <= 0) return null;
  final sender = line.substring(0, at);
  return (
    own: sender == kOwnSpeaker,
    sender: sender,
    text: line.substring(at + 2).trim(),
  );
}

/// The language to reply in, as an ISO 639-1 code: the language of the other
/// person's newest messages, or [fallback] when nothing in the chat tells.
///
/// The newest incoming message first, because that is what is being
/// answered: in a chat that switched from English to German, a reply in
/// English is the wrong one. When it is too short to tell ("ok", an emoji),
/// the other person's last few messages; then the whole transcript, the
/// user's own lines included; then [fallback] — the app's language, which is
/// the worst guess and the reason this order exists. Counting both sides over
/// the whole window, as the reply prompts used to, let a long German history
/// outvote the English message being answered, and let a tie fall to the
/// app's language.
String replyLanguage(List<String> transcript, {required String fallback}) {
  final lines = [for (final l in transcript) ?_split(l)];
  final incoming = [
    for (final l in lines)
      if (!l.own) l,
  ];

  // The other person's newest run of messages, as the reply turns merge it.
  final newest = <_Line>[];
  for (final line in lines.reversed) {
    if (line.own) {
      if (newest.isNotEmpty) break;
      continue;
    }
    newest.insert(0, line);
  }

  String detect(Iterable<_Line> of) =>
      detectChatLanguage([for (final l in of) 'x: ${l.text}'], fallback: '');

  for (final candidate in [
    newest,
    incoming.skip(incoming.length > 6 ? incoming.length - 6 : 0),
    lines,
  ]) {
    if (candidate.isEmpty) continue;
    final code = detect(candidate);
    if (code.isNotEmpty) return code;
  }
  return fallback;
}

/// The sentence that pins the reply's language, for the end of a system
/// prompt.
///
/// Named rather than described: "in the language of the conversation" is an
/// instruction a small local model reads past, and the notes, the user's
/// rule and this prompt are all in other languages often enough to pull it
/// elsewhere. "Reply in German" it follows.
String replyLanguageRule(String language) {
  final name = languageNameFor(language);
  const why =
      "the language of the other person's latest messages — not the "
      'language of these instructions, the notes or the user\'s rule';
  return name == null
      ? 'Write the reply in $why.'
      : 'Write the reply in $name: $why.';
}

/// The words [replyPrompt]'s reminder uses for [language]: "in German", or
/// a description when the chat does not tell.
String replyLanguagePhrase(String language) {
  final name = languageNameFor(language);
  return name == null ? 'in the language of their messages' : 'in $name';
}

/// A reply prompt as chat turns, and the same prompt as one message for an
/// endpoint that refuses the turns.
class ReplyPrompt {
  const ReplyPrompt({required this.messages, required this.plain});

  /// The system message, then the chat: the other person's messages as
  /// `user` turns, the user's own as `assistant` turns, ending on the other
  /// person. The model's answer is the next `assistant` turn — the user's
  /// reply.
  final List<Map<String, String>> messages;

  /// Everything in one `user` message, for a chat template that has no
  /// system role or insists on turns the chat cannot give it — see
  /// `requestCompletion`'s `plainMessages`.
  final List<Map<String, String>> plain;
}

/// The prompt every AI reply feature sends: [system], then [transcript] as
/// the turns of a chat between the other person (`user`) and the user
/// (`assistant`).
///
/// One builder for the reply button, the reply chips — in the composer and on
/// the notification — and the auto-reply, so the same conversation reaches the
/// same endpoint in one shape whichever of them asks. The transcript used to
/// go in as one `user` message holding `Name: text` lines, and a model told by
/// the template that the *user* said all of it answered as an assistant to
/// the user, or in the language of the instructions around it.
///
/// [transcript] is `Name: text` lines, oldest first, with [kOwnSpeaker] for
/// the user — the shape every transcript in `services/ai` is written in, and
/// the one Sennit Web sends the phone. Lines without a speaker are skipped.
///
/// - Consecutive messages from one side are one turn, a line each, because
///   strict templates refuse two `user` turns in a row.
/// - In a group ([group], or more than one other speaker in the transcript)
///   the other side's lines keep their `Name: `; in a one-to-one chat they
///   are just the words.
/// - The turns start and end with the other person. The user's messages
///   before the first of theirs are dropped; those after their last are
///   already sent, and are told in the system message rather than as a turn
///   the model would only continue.
/// - Over [maxChars], the oldest lines go first; the newest always stays.
/// - [reminder], when given, ends the last turn as a bracketed note from the
///   app. A system message read before a long chat is what a small model
///   forgets: told only there, a 1.5B model answered an English message in
///   the chat's earlier German three times out of three, and with the note
///   in English three times out of three.
ReplyPrompt replyPrompt({
  required String system,
  required List<String> transcript,
  bool? group,
  int? maxChars,
  String? reminder,
}) {
  final fitted = maxChars == null || transcript.isEmpty
      ? transcript
      : fitTranscript(transcript, maxChars);
  final lines = [for (final l in fitted) ?_split(l)];
  final isGroup =
      group ??
      lines.where((l) => !l.own).map((l) => l.sender).toSet().length > 1;

  final turns = <({bool own, List<String> lines})>[];
  for (final line in lines) {
    if (line.text.isEmpty) continue;
    final text = !line.own && isGroup
        ? '${line.sender}: ${line.text}'
        : line.text;
    if (turns.isNotEmpty && turns.last.own == line.own) {
      turns.last.lines.add(text);
    } else {
      turns.add((own: line.own, lines: [text]));
    }
  }
  while (turns.isNotEmpty && turns.first.own) {
    turns.removeAt(0);
  }
  final alreadySent = turns.isNotEmpty && turns.last.own
      ? turns.removeLast().lines
      : const <String>[];

  final fullSystem = StringBuffer(system);
  if (alreadySent.isNotEmpty) {
    fullSystem
      ..write(
        '\n\nAfter their last message the user already sent this — do not '
        'repeat it; write what comes next:\n',
      )
      ..write(alreadySent.join('\n'));
  }

  final chat = [
    for (final turn in turns)
      {
        'role': turn.own ? 'assistant' : 'user',
        'content': turn.lines.join('\n'),
      },
  ];
  if (chat.isEmpty) {
    chat.add({'role': 'user', 'content': '(no messages from them yet)'});
  }
  if (reminder != null) {
    chat.last = {
      'role': 'user',
      'content':
          '${chat.last['content']}\n\n'
          '[Note from the app, not part of the chat: $reminder]',
    };
  }

  final transcriptText = [
    for (final l in lines)
      if (l.text.isNotEmpty) '${l.sender}: ${l.text}',
  ].join('\n');
  return ReplyPrompt(
    messages: [
      {'role': 'system', 'content': fullSystem.toString()},
      ...chat,
    ],
    plain: [
      {
        'role': 'user',
        'content':
            '$system\n\n'
            'The chat so far, newest message last ("$kOwnSpeaker" is the '
            'user):\n'
            '${transcriptText.isEmpty ? '(no messages yet)' : transcriptText}'
            '\n\nWrite the user\'s next message now, as described above.',
      },
    ],
  );
}
