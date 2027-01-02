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

final RegExp _sentenceEnd = RegExp(r'(?<=[.!?？؟❓❔⁇⁈⁉。！])\s*(?=\S)|\n+');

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
final RegExp _question = RegExp(r'[?？؟❓❔⁇⁈⁉⸮]|[吗嘛呢][。！!.]?\s*$');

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
/// user wrote, so nobody waits for another — as long as it does answer that,
/// see [Chat.openSince].
///
/// The whole message has to be made of thanks, wishes and the phrase that
/// says "you too", in one language. A question mark of any kind, "and you", a
/// number, a name, a day, or a sign that is no smiley or party: it may want an
/// answer, and a question that is hidden is worse than a greeting that shows.
/// A greeting that opens a conversation is not one, and neither is a mere
/// "thanks", which often stands alone below the request it is for.
bool returnsGreeting(String text) {
  if (text.length > 160) return false;
  final line = text
      .trim()
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(_emoticon, ' | ')
      .replaceAll(_cheerful, ' | ')
      // Arabic: vowel signs, and the ways to write an alif.
      .replaceAll(RegExp('[\u064B-\u0652\u0640]'), '')
      .replaceAll(RegExp('[أإآ]'), 'ا')
      .replaceAll(RegExp('[.!,…~¡।،。！，、\n]+'), ' | ')
      .replaceAll('-', ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  return _returned.any((language) => language.matches(line));
}

final RegExp _emoticon = RegExp(
  r"[:;=x]['-]?[)(dp3*]+(?!\p{L})|<3",
  unicode: true,
);

/// Emojis that say no more than the greeting does.
final RegExp _cheerful = RegExp(
  '[😀-😆😇-😊😍😘😚🙂🤗🤩🥰🥳☺🎉🎊🎆🎇✨🥂🍾🍻🎄🎅🎁💐🌹🌷🌸🌟⭐💫❄⛄☃'
  '❤💕-💝🧡💛💚💙💜🤍🤎🖤♥🙏👍👌🙌🙋🤝🍀🐣🪔\u{1F3FB}-\u{1F3FF}\u{FE0F}\u{200D}]',
  unicode: true,
);

/// The phrases of a greeting given back in one language, as alternatives of a
/// regular expression.
class _Returned {
  _Returned({
    required List<String> too,
    required List<String> beside,
    bool spaced = true,
  }) : _whole = RegExp(
         '^[ |]*(?:(?:${[...too, ...beside].join('|')})'
         '${spaced ? r'(?:[ |]+|$)' : '[ |]*'})+\$',
         unicode: true,
       ),
       _too = RegExp(
         spaced ? '(?:^|[ |])(?:${too.join('|')})(?:[ |]|\$)' : too.join('|'),
         unicode: true,
       );

  /// Nothing but such phrases.
  final RegExp _whole;

  /// One that says "you too".
  final RegExp _too;

  bool matches(String line) => _whole.hasMatch(line) && _too.hasMatch(line);
}

final List<_Returned> _returned = () {
  // English
  const enWish =
      '(?:wish(?:ing)? you )?(?:all )?(?:the best|all the best|best wishes|'
      '(?:an? )?(?:very )?(?:happy|merry|good|great|nice|lovely|wonderful|'
      'healthy|blessed)(?: and (?:happy|healthy))? (?:new year|christmas|'
      'xmas|easter|eid|diwali|holidays?|day|evening|night|weekend|week)|'
      'eid mubarak)';
  const enYou = '(?:you|u)';
  const enFamily =
      '(?: and (?:to )?(?:(?:all )?(?:your|the) (?:whole )?family|yours|'
      'your loved ones))?';
  // German
  const deYou = '(?:dir|euch|ihnen)';
  const deNoun =
      '(?:neues jahr|jahr|weihnachten|weihnachtsfest|fest|ostern|osterfest|'
      'feiertage|festtage|rutsch|start ins neue jahr|tag|abend|nacht|woche|'
      'wochenende)';
  const deWish =
      '(?:(?:ich |wir )?wünschen? $deYou )?'
      '(?:(?:alles (?:gute|liebe)|(?:ein |einen )?guten (?:start|rutsch))'
      '(?: (?:fürs|ins|im|für das|in das|zum) neuen? jahr)?|'
      // "Frohes Neues", which leaves the year out.
      '(?:ein )?(?:frohes|gesundes|gutes|schönes)'
      '(?: (?:und )?(?:gesundes|gutes|glückliches))? neues|'
      '(?:ein |eine |einen )?(?:frohes|frohe|fröhliche|schöne|schönes|'
      'schönen|gesundes|gutes|gute|guten|tolles|gesegnete)'
      '(?: (?:und )?(?:neues|gesundes|schönes))? $deNoun)';
  const deWishes = '$deWish(?: und $deWish)?';
  const deFamily = '(?: und (?:deiner|eurer|ihrer) (?:ganzen )?familie)?';
  // Spanish
  const esYou = '(?:ti|vos|usted|ustedes|vosotros|vosotras)';
  const esWish =
      '(?:te deseo |os deseo |les deseo )?(?:un |una )?(?:muy )?'
      '(?:feliz|felices|próspero|buen|buena|buenas|buenos)'
      '(?: (?:año nuevo|año|navidad|navidades|fiestas|pascua|día|días|noche|'
      'noches|tarde|tardes|semana|fin de semana))';
  // French
  const frYou = '(?:toi|vous)';
  const frWish =
      '(?:(?:je te|je vous|nous vous) souhaite(?:ons)? )?(?:une |un |de )?'
      '(?:très )?(?:bonne|bon|belle|beau|joyeux|joyeuses|heureuse|excellente)'
      ' (?:et heureuse )?(?:année|noël|noel|fêtes|pâques|journée|soirée|nuit|'
      'semaine|week end|weekend)|meilleurs v(?:œ|oe)ux';
  // Portuguese
  const ptYou = '(?:você|voce|vocês|voces|vc|vcs|ti)';
  const ptWish =
      '(?:um |uma )?(?:muito )?(?:feliz|boas|bom|boa|ótimo|ótima|próspero)'
      ' (?:ano novo|ano|natal|festas|páscoa|dia|tarde|noite|semana|'
      'fim de semana)';
  // Hindi
  const hiYou = '(?:आपको|आप को|तुम्हें|तुमको|तुझे)';
  const hiWish =
      '(?:(?:नया|नए|नये|नव) (?:साल|वर्ष)|नववर्ष|दिवाली|दीपावली|होली|ईद|क्रिसमस)'
      '(?: की)?(?: (?:बहुत|हार्दिक|ढेर सारी))*'
      ' (?:शुभकामनाएँ|शुभकामनाएं|शुभकामना|बधाई|मुबारक)(?: हो)?';
  // Chinese, which has no spaces
  const zhYou = '(?:你们|您们|你|您|大家)';
  const zhWish =
      '(?:新年好|过年好|(?:新年|元旦|春节|新春|圣诞节|圣诞|中秋|节日|周末)(?:快乐|愉快)|'
      '身体健康|万事如意|恭喜发财|一切顺利|晚安)';
  // Arabic, written as [returnsGreeting] folds it.
  const arWish =
      '(?:كل عام و(?:انت|انتم) بخير|سنة (?:جديدة )?سعيدة|عيد مبارك|'
      'عيدكم مبارك|(?:يوما|يوم) سعيدا?|ليلة سعيدة)';
  return [
    _Returned(
      too: [
        '(?:and )?(?:(?:an? )?(?:very )?happy new year |$enWish )?(?:to )?'
            '$enYou$enFamily (?:too|also|as well)$enFamily(?: $enWish)?',
        '(?:the )?same to $enYou(?: too| all| both| as well)?$enFamily',
        'likewise|ditto|(?:right )?back at (?:you|ya)',
      ],
      beside: [
        'yes|yeah|oh|aww?|x{1,4}',
        '(?:many )?(?:thanks|thank you|thx)(?: so much| very much| a lot)?',
        enWish,
      ],
    ),
    _Returned(
      too: [
        '(?:und )?(?:wünschen? ich |wünschen? wir |(?:ich |wir )?wünschen? )?'
            '$deYou (?:und (?:deiner|eurer|ihrer) familie )?auch'
            '$deFamily(?: $deWishes)?',
        '(?:das )?wünschen? (?:ich|wir) $deYou auch',
        '(?:$deWish )?auch (?:für |an )?(?:$deYou|dich)$deFamily',
        '$deYou (?:ebenfalls|ebenso)(?: $deWishes)?',
        'gleichfalls|ebenfalls|ebenso',
      ],
      beside: [
        'ja|oh|ach',
        '(?:vielen |lieben |herzlichen )?dank(?: dir| euch| ihnen)?',
        '(?:danke|dankeschön)(?: dir| euch| ihnen| schön| sehr)?',
        deWishes,
      ],
    ),
    _Returned(
      too: [
        '(?:$esWish )?(?:y )?(?:para|a) $esYou también'
            '(?: y (?:a )?(?:tu|su|vuestra) familia)?(?: $esWish)?',
        '(?:igualmente|igual|lo mismo)(?: para $esYou| a $esYou)'
            '(?: y (?:a |para )?(?:tu|su|vuestra) familia)?',
        'igualmente',
        '(?:y )?(?:tú|tu|usted|ustedes|vosotros|vosotras) también'
            '(?: $esWish)?',
      ],
      beside: ['sí|si', '(?:muchas |muchísimas )?gracias', esWish],
    ),
    _Returned(
      too: [
        '(?:$frWish )?(?:et )?à $frYou (?:aussi|également|egalement)'
            '(?: et à (?:ta|votre) famille)?(?: $frWish)?',
        '(?:et )?$frYou (?:aussi|également|egalement)(?: $frWish)?',
        'également|egalement|pareillement|(?:à )?$frYou pareillement',
        'de même',
      ],
      beside: ['oui', 'merci(?: beaucoup| bien)?', frWish],
    ),
    _Returned(
      too: [
        '(?:$ptWish )?(?:e )?(?:para|pra|a) $ptYou (?:também|tambem)'
            '(?: e (?:para )?(?:a )?(?:sua|tua) família)?(?: $ptWish)?',
        '(?:e )?(?:você|voce|vocês|voces|vc|vcs) (?:também|tambem)'
            '(?: $ptWish)?',
        '(?:igualmente|igual|o mesmo)(?: (?:para|pra|a) $ptYou)',
        'igualmente',
      ],
      beside: ['sim', '(?:muito )?(?:obrigado|obrigada)|valeu', ptWish],
    ),
    _Returned(
      too: [
        '$hiYou (?:और (?:आपके|तुम्हारे) परिवार को )?भी(?: जी)?(?: $hiWish)?',
        'सेम टू यू',
      ],
      beside: [
        'हाँ|हां|जी',
        '(?:बहुत )?(?:बहुत )?(?:धन्यवाद|शुक्रिया)',
        hiWish,
      ],
    ),
    _Returned(
      spaced: false,
      too: [
        '(?:祝)?$zhYou也(?:是|一样|$zhWish)[啊呀哦]?',
        '也祝(?:愿)?$zhYou(?:和(?:你|您)?的?家人|全家)?$zhWish[啊呀哦]?',
        '同乐|同喜|同祝|彼此彼此',
      ],
      beside: ['(?:谢谢|多谢|感谢)$zhYou?', '(?:祝$zhYou)?$zhWish'],
    ),
    _Returned(
      too: [
        '(?:$arWish )?و?(?:لك|لكم) (?:ايضا|كذلك|بالمثل)(?: $arWish)?',
        'و(?:انت|انتي|انتم) (?:كذلك|ايضا|بالف خير)',
        'بالمثل',
      ],
      beside: ['نعم', 'شكرا(?: جزيلا)?(?: لك| لكم)?', arWish],
    ),
  ];
}();
