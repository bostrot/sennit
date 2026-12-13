import 'package:weft_domain/weft_domain.dart';

/// Whether [chat] is a sender nobody answers: a bot, a bridge, a no-reply
/// address, an SMS short code or a named SMS sender.
///
/// Cheap and local, on purpose — it is asked for every chat on every plan.
/// Reply reminders never come for such a chat, with a model or without one:
/// "you have not answered the Telegram bridge bot" is the reminder that made
/// the whole feature look broken.
///
/// What it reads:
/// - the last sender's Matrix id: a localpart ending in `bot` is a bridge or
///   service bot (`@telegrambot`, `@linkedinbot`, `@_discord_bot`);
/// - the chat's name and the sender's: the word "bot", "no-reply",
///   "notifications", "newsletter", "alerts";
/// - a name that is only a short number: an SMS short code (`82000`);
/// - on SMS, a sender address with letters in it: an alphanumeric sender id
///   (`Amazon`, `DHL`), which cannot be answered at all.
bool looksAutomated(Chat chat) {
  final last = chat.lastMessage;
  if (last != null && !last.isOwn && _isBotId(last.senderId)) return true;
  for (final name in [chat.title, if (last != null) last.senderName]) {
    if (_automatedName.hasMatch(name)) return true;
    if (_isShortCode(name)) return true;
  }
  if (last != null && !last.isOwn && last.network == ChatNetwork.sms) {
    final address = last.senderId.trim();
    if (_isShortCode(address)) return true;
    if (address.isNotEmpty &&
        !address.contains('@') &&
        _letter.hasMatch(address)) {
      return true;
    }
  }
  return false;
}

/// Whether [message] asks something or expects an answer — the signal a reply
/// reminder goes by when no model can be asked.
///
/// Yes for a question (a question mark, in any script, or a sentence opening
/// with a question word), a request ("please", "let me know", "call me"), a
/// poll, and a voice note nobody has transcribed — a person who records one
/// usually wants one back. No for an automated notice (a code, "do not
/// reply", an unsubscribe line, a long text around a link), a photo, a sticker,
/// a file, and a statement that asks nothing: "see you at six" is not waiting
/// for anything.
bool expectsAnswer(WeftMessage message) {
  if (message.redacted || message.isBridgeNotice || message.isNetworkNotice) {
    return false;
  }
  final String text;
  switch (message.kind) {
    case MessageKind.text:
      text = message.body;
    case MessageKind.voice || MessageKind.audio:
      final heard = message.transcript?.trim() ?? '';
      if (heard.isEmpty) return message.kind == MessageKind.voice;
      text = heard;
    case MessageKind.poll:
      return true;
    default:
      return false;
  }
  final line = text.trim();
  if (line.isEmpty) return false;
  if (looksAutomatedText(line)) return false;
  return _question.hasMatch(line) ||
      _questionOpening.hasMatch(line) ||
      _request.hasMatch(line);
}

/// Whether [text] reads like a machine wrote it: a one-time code, a no-reply
/// notice, an unsubscribe line, or a long text built around a link.
bool looksAutomatedText(String text) {
  if (_automatedBody.hasMatch(text)) return true;
  if (_code.hasMatch(text)) return true;
  return text.length > 200 && _link.hasMatch(text);
}

bool _isBotId(String senderId) {
  var localpart = senderId.split(':').first.toLowerCase();
  if (localpart.startsWith('@')) localpart = localpart.substring(1);
  return localpart.length > 3 && localpart.endsWith('bot');
}

bool _isShortCode(String name) =>
    RegExp(r'^\+?\d{3,6}$').hasMatch(name.replaceAll(RegExp(r'[\s-]'), ''));

final RegExp _letter = RegExp(r'[A-Za-z]');

final RegExp _automatedName = RegExp(
  r'(^|[^a-z])bot([^a-z]|$)|no[-_ .]?reply|do[-_ .]?not[-_ .]?reply|'
  r'(^|[^a-z])(notifications?|newsletter|alerts?)([^a-z]|$)|'
  r'benachrichtigung',
  caseSensitive: false,
);

final RegExp _automatedBody = RegExp(
  r'no[-_ ]?reply|do not reply|don.t reply|not monitored|'
  r'nicht (auf diese (nachricht|e-?mail|sms) )?antworten|'
  r'antworten sie nicht|automatisch (erstellt|generiert|versendet)|'
  r'automated message|automatic message|unsubscribe|abbestellen|'
  r'abmelden:|reply stop|antworte (mit )?stop|no responder|no responda|'
  r'ne pas répondre|não responda',
  caseSensitive: false,
);

/// A one-time code: the word and four to eight digits near each other.
final RegExp _code = RegExp(
  r'(code|otp|pin|tan|passcode|verification|bestätigung|código|验证码)'
  r'[^\n]{0,40}\b\d{4,8}\b|'
  r'\b\d{4,8}\b[^\n]{0,40}(code|otp|passcode|código|验证码)',
  caseSensitive: false,
);

final RegExp _link = RegExp(r'https?://|www\.', caseSensitive: false);

/// A question mark in Latin, Chinese and Arabic script, or a Chinese
/// sentence-final question particle.
final RegExp _question = RegExp(r'[?？؟]|[吗嘛呢][。！!.]?\s*$');

final RegExp _questionOpening = RegExp(
  r'(^|[.!\n]\s*)(who|what|when|where|why|how|which|can|could|would|will|'
  r'do|does|did|are|is|shall|should|wer|was|wann|wo|woher|wohin|warum|wieso|'
  r'weshalb|wie|welche[rsnm]?|kannst|könntest|hast|bist|willst|magst|kommst|'
  r'gehst|qué|que|quién|cuándo|dónde|por qué|cómo|puedes|quand|où|pourquoi|'
  r'comment|peux|est-ce|quando|onde|quem|porque|pode|você)\s',
  caseSensitive: false,
);

final RegExp _request = RegExp(
  r'(^|[^a-zäöü])(please|pls|plz|let me know|lmk|call me|text me|'
  r'get back to me|bitte|sag bescheid|gib bescheid|melde? dich|ruf mich|'
  r'schreib mir|por favor|avísame|dime|s.il te pla[iî]t|dis-moi|'
  r'me avisa|me diz)([^a-zäöü]|$)',
  caseSensitive: false,
);
