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
  return _asks(line);
}

bool _asks(String text) =>
    _question.hasMatch(text) ||
    _questionOpening.hasMatch(text) ||
    _request.hasMatch(text);

/// The sentences of [text] that ask something, by the rules of
/// [expectsAnswer]: without the greeting before them and what else is told.
/// Empty when it asks nothing.
List<String> askingSentences(String text) {
  if (looksAutomatedText(text)) return const [];
  return [
    for (final sentence in text.split(_sentenceEnd))
      if (sentence.trim() case final line when line.isNotEmpty && _asks(line))
        line,
  ];
}

final RegExp _sentenceEnd = RegExp(r'(?<=[.!?？؟。！])\s*(?=\S)|\n+');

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

/// Whether [text] does nothing but give a greeting back: "Happy new year to
/// you too!", "Danke, dir auch :)". It is itself the answer to something the
/// user wrote, so nobody waits for another.
///
/// Every word has to be one such a message is made of, all in one language,
/// and one of them has to say "you too": a name, a day or anything else said
/// beside it, and it is not only that. A greeting that opens a conversation
/// is not one, and neither is a mere "thanks", which often stands alone below
/// the request it is for.
bool returnsGreeting(String text) {
  if (text.length > 160 || _question.hasMatch(text)) return false;
  final line = text
      .toLowerCase()
      .replaceAll(_emoticon, ' ')
      .replaceAll('’', "'")
      // Arabic: vowel signs, and the ways to write an alif.
      .replaceAll(RegExp('[\u064B-\u0652\u0640]'), '')
      .replaceAll(RegExp('[أإآ]'), 'ا');
  final words = [for (final m in _word.allMatches(line)) m[0]!];
  if (words.isEmpty) return false;
  return _returned.any((language) => language.matches(words)) ||
      _returnedChinese(words.join());
}

final RegExp _emoticon = RegExp(
  r"[:;=x]['-]?[)(dp3*]+(?!\p{L})|<3",
  unicode: true,
);

final RegExp _word = RegExp(r"[\p{L}\p{M}\p{N}']+", unicode: true);

final RegExp _yearNumber = RegExp(r'^20\d\d$');

/// The words of a greeting given back in one language.
class _Returned {
  _Returned({
    String alone = '',
    required String too,
    required String you,
    String opening = '',
    required String rest,
  }) : _alone = _set(alone),
       _too = _set(too),
       _you = _set(you),
       _opening = _set(opening),
       _rest = _set(rest);

  /// Say "you too" by themselves.
  final Set<String> _alone;

  /// Say it together: one of each.
  final Set<String> _too;
  final Set<String> _you;

  /// Say it as the first word of several.
  final Set<String> _opening;

  /// What may stand beside them.
  final Set<String> _rest;

  static Set<String> _set(String words) =>
      words.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();

  bool matches(List<String> words) =>
      words.every(
        (word) =>
            _alone.contains(word) ||
            _too.contains(word) ||
            _you.contains(word) ||
            _opening.contains(word) ||
            _rest.contains(word) ||
            _yearNumber.hasMatch(word),
      ) &&
      (words.any(_alone.contains) ||
          (words.any(_too.contains) && words.any(_you.contains)) ||
          (words.length > 1 && _opening.contains(words.first)));
}

final List<_Returned> _returned = [
  // English
  _Returned(
    alone: 'likewise',
    too: 'too also same',
    you: 'you u',
    rest:
        'yes yeah oh aw aww thank thanks thx so much very many to a an and '
        'the your family all everyone happy merry new year year\'s christmas '
        'xmas easter eid mubarak diwali holiday holidays good great nice '
        'lovely wonderful healthy day evening night weekend week start wish '
        'wishing wishes best i we have of',
  ),
  // German
  _Returned(
    alone: 'gleichfalls ebenfalls ebenso',
    too: 'auch',
    you: 'dir euch ihnen',
    rest:
        'ja oh ach danke dankeschön vielen lieben herzlichen dank sehr und '
        'deiner deinen eurer euren ihrer familie allen ein eine einen das '
        'ich wir wünsche wünsch wünschen alles gute gutes guten beste liebe '
        'frohes frohe frohen fröhliche schöne schönes schönen gesundes '
        'gesegnete tolles neues neue neuen jahr weihnachten weihnachtsfest '
        'fest ostern feiertage festtage advent rutsch start ins tag abend '
        'nacht woche wochenende',
  ),
  // Spanish
  _Returned(
    alone: 'igualmente',
    too: 'también tambien mismo',
    you: 'ti tú tu vos usted ustedes vosotros vosotras',
    rest:
        'sí si gracias muchas muchísimas a para y e lo te os le les la los '
        'toda todos su familia deseo deseamos que tengas tengáis tengan un '
        'una feliz felices próspero año nuevo navidad navidades fiestas '
        'pascua fin de semana buen buena buenas buenos día noche tarde',
  ),
  // French
  _Returned(
    alone: 'également egalement pareillement',
    too: 'aussi même',
    you: 'toi vous',
    rest:
        'oui merci beaucoup bien à a et de te ta ton tes votre vos toute '
        'famille tous je nous souhaite souhaitons une un très bonne bon '
        'belle beau excellente joyeux joyeuses heureuse année annee noël '
        'noel fêtes fetes pâques santé meilleurs vœux voeux journée soirée '
        'nuit semaine week end weekend',
  ),
  // Portuguese
  _Returned(
    alone: 'igualmente',
    too: 'também tambem mesmo',
    you: 'você voce vocês voces vc vcs ti',
    rest:
        'sim obrigado obrigada muito valeu para pra a e o um uma toda todos '
        'sua tua família familia desejo desejamos te lhe feliz felizes '
        'próspero ano novo natal boas festas páscoa bom boa ótimo ótima dia '
        'tarde noite fim de semana',
  ),
  // Hindi
  _Returned(
    too: 'भी',
    you: 'आपको तुम्हें तुमको तुझे आप आपके',
    rest:
        'हाँ हां जी धन्यवाद शुक्रिया बहुत और को की का के परिवार पूरे सभी '
        'नया नए नये नव साल वर्ष नववर्ष शुभ हार्दिक शुभकामना शुभकामनाएँ '
        'शुभकामनाएं मुबारक बधाई हो दिवाली दीपावली होली ईद क्रिसमस दिन '
        'रात्रि',
  ),
  // Arabic, written as [returnsGreeting] folds it.
  _Returned(
    too: 'ايضا كذلك بالمثل',
    you: 'لك ولك لكم ولكم انت وانت انتم وانتم',
    opening: 'وانت وانتم',
    rest:
        'نعم شكرا جزيلا بخير كل عام سنة سعيدة سعيد جديدة مبارك مباركة عيد '
        'عيدكم يوم يوما ليلة مساء صباح الخير النور عائلتك وعائلتك ولعائلتك',
  ),
];

/// Chinese has no spaces: the message has to be made of these alone.
final RegExp _chinesePart = RegExp(
  '身体健康|万事如意|恭喜发财|新年|元旦|春节|新春|圣诞节|圣诞|中秋|节日|'
  '周末|晚安|快乐|愉快|顺利|一切|同乐|同喜|同祝|同样|彼此|谢谢|多谢|'
  '感谢|你们|家人|全家|大家|你|您|也|祝|愿|的|是|好|啊|呀|哦|和',
);

bool _returnedChinese(String text) =>
    text.replaceAll(_chinesePart, '').isEmpty &&
    (RegExp('同乐|同喜|同祝|同样|彼此').hasMatch(text) ||
        (text.contains('也') && RegExp('[你您]|大家').hasMatch(text)));
