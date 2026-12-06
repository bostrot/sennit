/// Finds appointments in message text.
///
/// "Zahnarzt am Dienstag um 14:30", "deadline is May 12", "cena el viernes a
/// las 9", "明天下午3点开会" — the shapes people actually type, in every
/// language the app ships (en, de, es, fr, pt, hi, ar, zh). Pure Dart and
/// entirely rule-based so it costs nothing per message and works with no model
/// at all; the semantic assist (embedding similarity against prototype
/// sentences, through whatever small local model is installed) lives a layer
/// up in `AgendaService`, where a provider exists to ask.
///
/// The detector does not know which language a message is in and does not need
/// to: the word lists are merged, and the few words that mean different things
/// in different languages are kept out of them (see [_weekdays]).
library;

/// A concrete date (maybe time) a message appears to be about.
class AgendaCandidate {
  const AgendaCandidate({
    required this.start,
    required this.hasTime,
    required this.keywordMatched,
    required this.title,
  });

  /// When the thing happens. Date is always meaningful; the time of day only
  /// when [hasTime].
  final DateTime start;

  final bool hasTime;

  /// Whether an intent word ("Termin", "deadline", "meeting"…) appeared.
  /// Candidates without one are only worth showing when something smarter —
  /// the semantic assist — agrees the message is about an event.
  final bool keywordMatched;

  /// The message with its date and time cut out — see [agendaTitleFor].
  final String title;
}

const _keywords = [
  // EN
  'meeting', 'meet', 'appointment', 'visit', 'deadline', 'due',
  'call', 'dinner', 'lunch', 'breakfast', 'party', 'birthday',
  'flight', 'train', 'pickup', 'pick up', 'interview', 'concert',
  'cinema', 'movie', 'reminder', 'event', 'doctor', 'dentist',
  // DE
  'termin', 'treffen', 'besuch', 'arzt', 'zahnarzt', 'frist', 'abgabe',
  'fällig', 'anruf', 'abendessen', 'mittagessen', 'feier', 'geburtstag',
  'flug', 'zug', 'abholen', 'konzert', 'kino', 'erinnerung',
  'veranstaltung', 'spätestens', 'vorbeikommen', 'vorbei',
  // ES
  'reunión', 'reunion', 'cita', 'quedamos', 'quedar', 'cena', 'comida',
  'almuerzo', 'desayuno', 'fiesta', 'cumpleaños', 'vuelo', 'tren',
  'entrevista', 'concierto', 'cine', 'médico', 'dentista', 'plazo',
  'entrega', 'llamada', 'evento', 'visita', 'recordatorio',
  // FR
  'réunion', 'rendez-vous', 'rdv', 'dîner', 'diner', 'déjeuner', 'fête',
  'anniversaire', 'vol', 'entretien', 'cinéma', 'médecin', 'dentiste',
  'échéance', 'date limite', 'appel', 'événement', 'rappel',
  // PT
  'reunião', 'encontro', 'consulta', 'jantar', 'almoço', 'festa',
  'aniversário', 'voo', 'trem', 'comboio', 'concerto', 'prazo',
  'ligação', 'chamada', 'lembrete',
  // HI
  'मीटिंग', 'बैठक', 'मिलते', 'मिलना', 'मिलेंगे', 'मुलाकात', 'मुलाक़ात',
  'अपॉइंटमेंट', 'डिनर', 'लंच', 'पार्टी', 'जन्मदिन', 'बर्थडे', 'फ्लाइट',
  'उड़ान', 'ट्रेन', 'इंटरव्यू', 'साक्षात्कार', 'फिल्म', 'फ़िल्म', 'डॉक्टर',
  'डेंटिस्ट', 'डेडलाइन', 'कॉल', 'कार्यक्रम', 'शादी',
  // AR
  'اجتماع', 'موعد', 'لقاء', 'نلتقي', 'عشاء', 'غداء', 'فطور', 'حفلة', 'حفل',
  'عيد ميلاد', 'رحلة', 'طيران', 'قطار', 'مقابلة', 'سينما', 'طبيب', 'دكتور',
  'مهلة', 'مكالمة', 'اتصال', 'فعالية', 'زيارة', 'تذكير',
  // ZH
  '会议', '开会', '见面', '预约', '晚饭', '晚餐', '午饭', '午餐', '早餐',
  '约好', '约了', '聚会', '派对', '生日', '航班', '飞机', '火车', '高铁', '面试', '音乐会',
  '演唱会', '电影', '看病', '医生', '牙医', '截止', '期限', '电话', '活动',
  '拜访', '提醒',
];

/// Weekday names, Monday first, every language at once.
///
/// Portuguese "segunda" … "sexta" are also "second" … "sixth", so they count
/// only with "-feira" or after "na"/"nesta"/"próxima"; the bare word would put
/// "a segunda vez" on a Monday.
const _weekdays = [
  [
    'monday',
    'montag',
    'lunes',
    'lundi',
    'segunda-feira',
    'सोमवार',
    'الاثنين',
    'الإثنين',
    'الاتنين',
  ],
  [
    'tuesday',
    'dienstag',
    'martes',
    'mardi',
    'terça-feira',
    'terca-feira',
    'मंगलवार',
    'الثلاثاء',
    'التلات',
  ],
  [
    'wednesday',
    'mittwoch',
    'miércoles',
    'miercoles',
    'mercredi',
    'quarta-feira',
    'बुधवार',
    'الأربعاء',
    'الاربعاء',
    'الأربعا',
  ],
  [
    'thursday',
    'donnerstag',
    'jueves',
    'jeudi',
    'quinta-feira',
    'गुरुवार',
    'बृहस्पतिवार',
    'الخميس',
  ],
  [
    'friday',
    'freitag',
    'viernes',
    'vendredi',
    'sexta-feira',
    'शुक्रवार',
    'الجمعة',
    'الجمعه',
  ],
  [
    'saturday',
    'samstag',
    'sonnabend',
    'sábado',
    'sabado',
    'samedi',
    'शनिवार',
    'السبت',
  ],
  [
    'sunday',
    'sonntag',
    'domingo',
    'dimanche',
    'रविवार',
    'इतवार',
    'الأحد',
    'الاحد',
    'الحد',
  ],
];

/// The Portuguese weekdays that need a lead-in, see [_weekdays].
const _ptShortWeekdays = [
  ['segunda'],
  ['terça', 'terca'],
  ['quarta'],
  ['quinta'],
  ['sexta'],
  <String>[],
  <String>[],
];

const _months = [
  [
    'january',
    'januar',
    'enero',
    'janvier',
    'janeiro',
    'जनवरी',
    'يناير',
    'كانون الثاني',
  ],
  [
    'february',
    'februar',
    'febrero',
    'février',
    'fevrier',
    'fevereiro',
    'फरवरी',
    'फ़रवरी',
    'فبراير',
    'شباط',
  ],
  ['march', 'märz', 'marzo', 'mars', 'março', 'marco', 'मार्च', 'مارس', 'آذار'],
  ['april', 'abril', 'avril', 'अप्रैल', 'أبريل', 'ابريل', 'إبريل', 'نيسان'],
  ['may', 'mai', 'mayo', 'maio', 'मई', 'مايو', 'أيار'],
  ['june', 'juni', 'junio', 'juin', 'junho', 'जून', 'يونيو', 'يونيه', 'حزيران'],
  [
    'july',
    'juli',
    'julio',
    'juillet',
    'julho',
    'जुलाई',
    'يوليو',
    'يوليه',
    'تموز',
  ],
  ['august', 'agosto', 'août', 'aout', 'अगस्त', 'أغسطس', 'اغسطس', 'آب'],
  [
    'september',
    'septiembre',
    'setiembre',
    'septembre',
    'setembro',
    'सितंबर',
    'सितम्बर',
    'سبتمبر',
    'أيلول',
  ],
  [
    'october',
    'oktober',
    'octubre',
    'octobre',
    'outubro',
    'अक्टूबर',
    'أكتوبر',
    'اكتوبر',
    'تشرين الأول',
  ],
  [
    'november',
    'noviembre',
    'novembre',
    'novembro',
    'नवंबर',
    'नवम्बर',
    'نوفمبر',
    'تشرين الثاني',
  ],
  [
    'december',
    'dezember',
    'diciembre',
    'décembre',
    'decembre',
    'dezembro',
    'दिसंबर',
    'दिसम्बर',
    'ديسمبر',
    'كانون الأول',
  ],
];

/// Counts people write out in "in zwei Wochen" / "in three days" / "en dos
/// semanas" / "दो हफ्ते में".
const _numberWords = {
  'a': 1,
  'an': 1,
  'one': 1,
  'ein': 1,
  'eine': 1,
  'einem': 1,
  'einer': 1,
  'un': 1,
  'una': 1,
  'uno': 1,
  'une': 1,
  'um': 1,
  'uma': 1,
  'एक': 1,
  'two': 2,
  'zwei': 2,
  'dos': 2,
  'deux': 2,
  'dois': 2,
  'duas': 2,
  'दो': 2,
  'three': 3,
  'drei': 3,
  'tres': 3,
  'trois': 3,
  'três': 3,
  'तीन': 3,
  'four': 4,
  'vier': 4,
  'cuatro': 4,
  'quatre': 4,
  'quatro': 4,
  'चार': 4,
  'five': 5,
  'fünf': 5,
  'cinco': 5,
  'cinq': 5,
  'पांच': 5,
  'पाँच': 5,
  'six': 6,
  'sechs': 6,
  'seis': 6,
  'छह': 6,
  'छः': 6,
  'seven': 7,
  'sieben': 7,
  'siete': 7,
  'sept': 7,
  'sete': 7,
  'सात': 7,
  'eight': 8,
  'acht': 8,
  'ocho': 8,
  'huit': 8,
  'oito': 8,
  'आठ': 8,
  'nine': 9,
  'neun': 9,
  'nueve': 9,
  'neuf': 9,
  'nove': 9,
  'नौ': 9,
  'ten': 10,
  'zehn': 10,
  'diez': 10,
  'dix': 10,
  'dez': 10,
  'दस': 10,
};

const _hanDigits = {
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

/// 一 … 九十九 as a number, or null.
int? _hanNumber(String s) {
  final direct = int.tryParse(s);
  if (direct != null) return direct;
  if (s.isEmpty) return null;
  final ten = s.indexOf('十');
  if (ten < 0) return s.length == 1 ? _hanDigits[s] : null;
  final tens = ten == 0 ? 1 : _hanDigits[s.substring(0, ten)];
  final rest = s.substring(ten + 1);
  final ones = rest.isEmpty ? 0 : _hanDigits[rest];
  if (tens == null || ones == null) return null;
  return tens * 10 + ones;
}

const _hanNumeral = '[0-9一二两三四五六七八九十]{1,3}';

/// "morgen" meaning tomorrow, not the noun "Morgen" (morning): "Guten
/// Morgen!", "am Morgen", "heute Morgen" and "jeden Morgen" name no day.
/// Reading the greeting as tomorrow put Thursday's appointment on Wednesday.
const _tomorrowDe =
    r'(?<!(?:guten|gutem|schönen|einen|am|jeden|heute|gestern|vorgestern|'
    r'den|dem|diesen|diesem|ganzen|vom|zum|frühen|nächsten)\s+)'
    r'(?<![\p{L}\p{N}])morgen(?![\p{L}\p{N}])';

/// "mañana" meaning tomorrow, not "la mañana" (the morning) — the same trap
/// as German "Morgen", one language over.
const _tomorrowEs =
    r'(?<!(?:la|esta|una|cada|toda|de|buena|buenas)\s+)'
    r'(?<![\p{L}\p{N}])mañana(?![\p{L}\p{N}])';

/// Parts of the day German glues onto a weekday: "Donnerstagabend",
/// "donnerstags".
const _weekdaySuffix = '(?:s|morgen|vormittag|mittag|nachmittag|abend|nacht)?';

/// Words that make a clock time afternoon or evening: "a las 8 de la tarde",
/// "शाम 7 बजे", "7 مساءً", "晚上7点".
const _pmWords = {
  'pm',
  'tarde',
  'noche',
  'noite',
  'soir',
  'शाम',
  'रात',
  'दोपहर',
  'مساء',
  'مساءً',
  'مساءا',
  'م',
  '下午',
  '晚上',
  '傍晚',
  '夜里',
  '中午',
  '今晚',
  '明晚',
};
const _amWords = {
  'am',
  'mañana',
  'manhã',
  'matin',
  'सुबह',
  'صباحا',
  'صباحاً',
  'صباح',
  'ص',
  '上午',
  '早上',
  '早晨',
  '凌晨',
};

/// The digits other scripts write, folded to ASCII so one set of patterns
/// reads "١٢:٣٠" and "१२:३०" as well as "12:30".
String _foldDigits(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    if (rune >= 0x0660 && rune <= 0x0669) {
      out.writeCharCode(0x30 + rune - 0x0660); // Arabic-Indic
    } else if (rune >= 0x06F0 && rune <= 0x06F9) {
      out.writeCharCode(0x30 + rune - 0x06F0); // Extended Arabic-Indic
    } else if (rune >= 0x0966 && rune <= 0x096F) {
      out.writeCharCode(0x30 + rune - 0x0966); // Devanagari
    } else if (rune >= 0xFF10 && rune <= 0xFF19) {
      out.writeCharCode(0x30 + rune - 0xFF10); // full-width
    } else if (rune == 0xFF1A) {
      out.write(':'); // full-width colon
    } else {
      out.writeCharCode(rune);
    }
  }
  return out.toString();
}

// Every pattern here is built once, at first use, and kept. Built inline,
// one per weekday, month and keyword per message, they came to more than the
// Dart VM's cache of recently compiled patterns holds (256), so each message
// compiled all of them afresh — 10ms a text bubble, on the UI thread, as the
// chat scrolled. `test/agenda_detector_budget_test.dart` holds it to a budget.
final _han = RegExp(r'[㐀-鿿]');
final _arabic = RegExp(r'[؀-ۿ]');
final _devanagari = RegExp(r'[ऀ-ॿ]');

bool _isHan(String term) => _han.hasMatch(term);
bool _isArabic(String term) => _arabic.hasMatch(term);

/// Any of [terms], as a pattern that matches each as a whole word.
///
/// Chinese writes no spaces, so its words match anywhere. Arabic glues "و"
/// (and), "ب" (at), "ل" (for) and the article "ال" onto the front of a word,
/// so those may come first. Everything else needs a letter-aware edge on
/// both sides — `\b` is ASCII-only, so it sees no boundary in front of
/// "übermorgen", one in the middle of "März", and one between a Devanagari
/// consonant and its vowel sign.
///
/// The edges go round each script's words together rather than round every
/// word: a letter-aware edge is a large character class, and one per word made
/// a month's pattern take 9ms to compile.
String _anyWord(Iterable<String> terms) {
  String alternatives(Iterable<String> words) =>
      words.map((w) => RegExp.escape(w).replaceAll(' ', r'\s+')).join('|');
  final han = terms.where(_isHan);
  final arabic = terms.where((t) => !_isHan(t) && _isArabic(t));
  final other = terms.where((t) => !_isHan(t) && !_isArabic(t));
  final branches = [
    if (han.isNotEmpty) alternatives(han),
    if (arabic.isNotEmpty)
      '$_edgeBefore(?:[وفبل]?(?:ال)?)(?:${alternatives(arabic)})$_edgeAfter',
    if (other.isNotEmpty) '$_edgeBefore(?:${alternatives(other)})$_edgeAfter',
  ];
  return '(?:${branches.join('|')})';
}

/// Relative day words and how many days ahead they are. Longer phrases first:
/// "pasado mañana" contains "mañana", "après-demain" contains "demain".
final List<(RegExp, int)> _relativeDays = [
  (RegExp(_anyWord(['大后天', '大後天']), unicode: true), 3),
  (
    RegExp(
      _anyWord([
        'day after tomorrow',
        'übermorgen',
        'pasado mañana',
        'après-demain',
        'apres-demain',
        'après demain',
        'depois de amanhã',
        'परसों',
        'بعد غد',
        'بعد غدٍ',
        'بعد بكرة',
        'بعد بكره',
        '后天',
        '後天',
      ]),
      unicode: true,
    ),
    2,
  ),
  (
    RegExp(
      '${_anyWord(['tomorrow', 'demain', 'amanhã', 'कल', 'غدا', 'غداً', 'غدًا', 'بكرة', 'بكره', 'بكرا', '明天', '明晚', '明早', '明日'])}'
      '|$_tomorrowDe|$_tomorrowEs',
      unicode: true,
    ),
    1,
  ),
  (
    RegExp(
      _anyWord([
        'today',
        'tonight',
        'heute',
        'hoy',
        'esta noche',
        "aujourd'hui",
        'aujourd’hui',
        'ce soir',
        'hoje',
        'hoje à noite',
        'आज',
        'اليوم',
        'الليلة',
        '今天',
        '今晚',
        '今日',
      ]),
      unicode: true,
    ),
    0,
  ),
];

/// "in 3 Tagen", "en dos semanas", "dans 3 jours", "daqui a 2 semanas".
final _inSpan = RegExp(
  '$_edgeBefore(?:in|within|innerhalb von|en|dentro de|dans|em|daqui a)\\s+'
  '(\\d{1,2}|${_numberWords.keys.where((k) => !_isDevanagari(k)).join('|')})\\s+'
  '(tag|tage|tagen|days?|wochen?|weeks?|días?|dias?|semanas?|jours?|'
  'semaines?)$_edgeAfter',
  unicode: true,
);

/// "3 दिन में", "दो हफ्ते बाद".
final _inSpanHi = RegExp(
  '$_edgeBefore(\\d{1,2}|${_numberWords.keys.where(_isDevanagari).join('|')})'
  '\\s+(दिन|दिनों|हफ्ते|हफ़्ते|हफ्तों|सप्ताह)\\s+(?:में|बाद)$_edgeAfter',
  unicode: true,
);

/// "بعد 3 أيام", "بعد يومين", "بعد أسبوعين", "بعد أسبوع".
final _inSpanAr = RegExp(
  '$_edgeBefore(?:بعد|خلال)\\s+(?:(\\d{1,2})\\s+)?'
  '(أيام|ايام|يوم|يومين|أسابيع|اسابيع|أسبوع|اسبوع|أسبوعين|اسبوعين)$_edgeAfter',
  unicode: true,
);

/// "3天后", "两周后", "一个星期以后".
final _inSpanZh = RegExp(
  '($_hanNumeral)个?(天|日|周|星期|礼拜)(?:后|以后|之后)',
  unicode: true,
);

/// "下周三", "这个星期五", "周日".
final _weekdayZh = RegExp('(下个?|这个?|本)?(?:周|星期|礼拜)([一二三四五六日天])', unicode: true);

bool _isDevanagari(String s) => _devanagari.hasMatch(s);

/// A weekday name in any language, one pattern per day, Monday first; group 1
/// is the "this" that keeps today's weekday from meaning next week's.
final List<RegExp> _weekdayPatterns = [
  for (var day = 0; day < 7; day++)
    RegExp(
      '$_edgeBefore(?:(this|diesen|dieser|diese|este|esta|ce|cette|nesta|'
      'neste|इस)\\s+)?(?:${_weekdayNames(day)})$_edgeAfter',
      unicode: true,
    ),
];

/// The names of weekday [day] as alternatives, each with what may lead into
/// or follow it.
String _weekdayNames(int day) => [
  for (final name in _weekdays[day]) _weekdayName(name, short: false),
  for (final name in _ptShortWeekdays[day]) _weekdayName(name, short: true),
].join('|');

String _weekdayName(String name, {required bool short}) {
  final spaced = !_isArabic(name) && !_isDevanagari(name);
  return '${short ? '(?<=(?:na|nesta|próxima|proxima|até)\\s+)' : ''}'
      '${_isArabic(name) ? '(?:[وفبل]?)' : ''}'
      '${RegExp.escape(name)}'
      '${spaced ? _weekdaySuffix : ''}';
}

/// Every month name, to its month counted from 1.
final Map<String, int> _monthOf = {
  for (var m = 0; m < _months.length; m++)
    for (final name in _months[m]) name: m + 1,
};

/// A month name with its day on either side: "12 May", "12. Mai", "12 de
/// mayo", "May 12th". The day is group 1 or 4, the name group 2 or 3. One
/// pattern for all twelve: a pattern per month took 2ms each to compile.
final _monthDate = RegExp(
  '(?<![\\p{L}\\p{N}])(\\d{1,2})(?:st|nd|rd|th|er|º|ª)?\\.?\\s+'
  '(?:of\\s+|de\\s+)?(${_anyWord(_monthOf.keys)})|'
  '(${_anyWord(_monthOf.keys)})\\s+(\\d{1,2})(?:st|nd|rd|th)?(?![\\p{L}\\p{N}])',
  unicode: true,
);

/// The month [written] names, as [_monthDate] matched it: maybe with an
/// Arabic clitic or article in front, see [_anyWord].
int? _monthNamed(String written) {
  final name = written.replaceAll(_spaces, ' ');
  final bare = name.replaceFirst(_arabicClitics, '');
  for (final candidate in [name, bare]) {
    final month =
        _monthOf[candidate] ??
        (candidate.startsWith('ال') ? _monthOf[candidate.substring(2)] : null);
    if (month != null) return month;
  }
  return null;
}

/// A run of letters, marks and digits: what [_edgeBefore] and [_edgeAfter]
/// call a word.
final _wordRun = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);

/// The [_keywords] that are one word, looked up among a message's words — one
/// set lookup a word, where a pattern of all of them tried every keyword at
/// every position of every message.
final Set<String> _keywordWords = {
  for (final k in _keywords)
    if (!_isHan(k) && _wordRun.stringMatch(k) == k) k,
};

/// The Arabic ones among [_keywordWords], which may come with a clitic in
/// front — and only they: "الdentist" is no English word.
final Set<String> _keywordWordsArabic = _keywordWords.where(_isArabic).toSet();

/// The Chinese [_keywords], which match anywhere: Chinese has no spaces.
final List<String> _keywordsHan = [
  for (final k in _keywords)
    if (_isHan(k)) k,
];

/// The [_keywords] of more than one word: "pick up", "rendez-vous".
final RegExp _keywordPhrases = RegExp(
  _anyWord([
    for (final k in _keywords)
      if (!_isHan(k) && !_keywordWords.contains(k)) k,
  ]),
  unicode: true,
);

/// What Arabic glues to the front of a word, see [_anyWord].
final _arabicClitics = RegExp('^[وفبل]');

/// Whether [lower] holds any of the [_keywords], as [_anyWord] matches them.
bool _hasKeyword(String lower) {
  for (final match in _wordRun.allMatches(lower)) {
    final word = match[0]!;
    if (_keywordWords.contains(word)) return true;
    if (!_isArabic(word)) continue;
    final bare = word.replaceFirst(_arabicClitics, '');
    for (final w in [bare, if (bare.startsWith('ال')) bare.substring(2)]) {
      if (_keywordWordsArabic.contains(w)) return true;
    }
    if (word.startsWith('ال') &&
        _keywordWordsArabic.contains(word.substring(2))) {
      return true;
    }
  }
  return _keywordsHan.any(lower.contains) || _keywordPhrases.hasMatch(lower);
}

/// Whether [text] has an ASCII digit — every pattern below that wants a
/// number needs one, and most messages have none.
bool _hasDigit(String text) {
  for (final unit in text.codeUnits) {
    if (unit >= 0x30 && unit <= 0x39) return true;
  }
  return false;
}

final _isoDate = RegExp(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b');
final _hanDate = RegExp('(?:(\\d{4})年)?($_hanNumeral)月($_hanNumeral)[日号號]');

/// 12.5., 12.05.2026. The year is optional and so is a boundary after the
/// second dot — "am 30.06." ends the sentence with that dot, and demanding
/// \b there (between a dot and the end) matches nothing.
final _dottedDate = RegExp(r'\b(\d{1,2})\.(\d{1,2})\.(?:(\d{2,4})\b)?');

/// 12/05, 12/05/2026, 12-05-2026: day first.
final _slashDate = RegExp(
  r'(?<![\d/])(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?(?![\d/])|'
  r'\b(\d{1,2})-(\d{1,2})-(\d{4})\b',
);

final _clockTime = RegExp(r'\b(\d{1,2}):(\d{2})\b');

/// 19h, 19h30, 19 h — French, Spanish and Portuguese.
final _hTime = RegExp(
  r'(?<![\p{L}\p{N}])(\d{1,2})\s?h(\d{2})?(?![\p{L}\p{N}])',
  unicode: true,
);
final _amPmTime = RegExp(r'\b(\d{1,2})\s?(am|pm)\b');
final _uhrTime = RegExp(r'\b(?:um\s+)?(\d{1,2})\s?uhr\b');

/// "a las 9", "a la 1", "às 7", "as 7".
final _lasTime = RegExp(
  r'(?<![\p{L}\p{N}])(?:a\s+las?|às)\s+(\d{1,2})(?![\p{L}\p{N}:])',
  unicode: true,
);

/// "शाम 7 बजे", "साढ़े 7 बजे".
final _bajeTime = RegExp(
  r'(?:(सुबह|दोपहर|शाम|रात)\s+)?(साढ़े\s+)?(\d{1,2})\s*बजे',
  unicode: true,
);

/// "الساعة 7", "الساعة 7 مساءً", "7 مساءً".
final _arabicTime = RegExp(
  r'(?:(?:الساعة|الساعه|ساعة)\s*(\d{1,2})|(\d{1,2})(?=\s*(?:مساء|صباح)))'
  r'(?:\s*(مساءً|مساءا|مساء|صباحاً|صباحا|صباح|م|ص)(?![\p{L}\p{M}]))?',
  unicode: true,
);

/// "下午3点", "晚上七点半", "3点20分".
final _hanTime = RegExp(
  '(上午|早上|早晨|凌晨|中午|下午|傍晚|晚上|夜里|今晚|明晚)?($_hanNumeral)[点點时時]'
  '(钟|鐘|半|\\d{1,2}分?|$_hanNumeral分)?',
  unicode: true,
);

/// An hour with nothing but a little word in front of it: "tomorrow at 3",
/// "Morgen um 10", "vendredi à 8". Read as a time only beside a day — alone,
/// "at 3" is as often a score or a page — and never before a unit: "um 10
/// Minuten", "at 5 people", "à 3 euros".
final _bareHour = RegExp(
  r"(?<![\p{L}\p{N}])(?:at|around|um|gegen|à|vers)\s+(\d{1,2})"
  r"(?:\s*o['’]?clock)?"
  r"(?![\p{L}\p{N}:/%€$£]|[.,]\d)"
  r'(?!\s*(?:min|mins|minutes?|minuten|std|stunden?|hours?|heures?|days?|'
  r'tagen?|jours?|wochen|weeks?|leute|people|personen|personnes|euros?|eur|'
  r'dollars?|km|kg|prozent|percent|mal|times|fois|uhr)(?![\p{L}]))',
  unicode: true,
);

/// A part of the day that puts a bare hour in the evening or the morning:
/// "friday evening at 7", "Freitagabend um 8", "demain matin à 9". German
/// glues it onto the weekday, so those two match inside a word.
final _eveningWords = RegExp(
  r'(?:abend|nachmittag)|(?<!\p{L})(?:evening|tonight|afternoon|night|nachts?|'
  r'soir|après-midi|tarde|noche|noite)(?!\p{L})',
  unicode: true,
);
final _morningWords = RegExp(
  r'(?:vormittag|tagmorgen|mittwochmorgen)|(?<!\p{L})(?:morning|morgens|früh|matin)'
  r'(?!\p{L})',
  unicode: true,
);

/// A part of the day written after an hour: "de la tarde", "da noite".
final _periodAfter = RegExp(
  r'(?:de\s+la|da|du|del)\s+(tarde|noche|noite|soir|mañana|manhã|matin)',
  unicode: true,
);

/// Scans [text] for a date/time worth putting in a calendar.
///
/// [now] is when the message was *sent*, injected rather than read: "am
/// Donnerstag" in a Tuesday message is that week's Thursday however many
/// days later it is looked at, and "tomorrow" is testable. Days are counted
/// on the local calendar — `DateTime(y, m, d + n)`, never `Duration(days:)`,
/// which is 23 or 25 hours across a DST change.
///
/// Relative words, resolved against [now]'s local date:
/// - today, tomorrow and the day after in every shipped language;
/// - in N days/weeks (digits or words up to ten);
/// - a weekday name ("am Donnerstag", "el viernes", "शुक्रवार को") is its
///   next occurrence after today. The weekday it is today means the one a
///   week ahead — on a Monday, "Montag" is next Monday, because today would
///   be "heute" — unless "diesen"/"this"/"este"/"ce" asks for today. Chinese
///   "下周三" is the Wednesday of next week, whatever today is.
///
/// Numeric dates are read day first (12.05., 12/05/2026), as in every
/// shipped language but American English; ISO dates (2026-05-12) and
/// Chinese ones (5月12日) are unambiguous. A slash date without a year needs
/// a time or an intent word, since "1/2" is as often a half.
///
/// Hindi "कल" is both yesterday and tomorrow; a message offering a chip is
/// far more often about tomorrow, so it is read that way.
AgendaCandidate? detectAgendaEvent(String text, {required DateTime now}) {
  if (text.trim().length < 2) return null;
  text = _foldDigits(text);
  final lower = text.toLowerCase();
  // "明天3点" is four characters and a whole appointment; four letters of
  // Latin script are not.
  if (text.trim().length < 4 && !_isHan(text)) return null;
  now = now.toLocal();
  DateTime daysAhead(int n) => DateTime(now.year, now.month, now.day + n);

  DateTime? date;

  // --- relative days -------------------------------------------------------
  for (final (pattern, ahead) in _relativeDays) {
    if (pattern.hasMatch(lower)) {
      date = daysAhead(ahead);
      break;
    }
  }
  if (date == null) {
    final latin = _inSpan.firstMatch(lower);
    final hindi = _inSpanHi.firstMatch(lower);
    final arabic = _inSpanAr.firstMatch(lower);
    final chinese = _inSpanZh.firstMatch(lower);
    if (latin != null) {
      final count =
          int.tryParse(latin.group(1)!) ?? _numberWords[latin.group(1)!]!;
      final unit = latin.group(2)!;
      final weeks = unit.startsWith('w') || unit.startsWith('sem');
      date = daysAhead(count * (weeks ? 7 : 1));
    } else if (hindi != null) {
      final count =
          int.tryParse(hindi.group(1)!) ?? _numberWords[hindi.group(1)!]!;
      final weeks = !hindi.group(2)!.startsWith('दिन');
      date = daysAhead(count * (weeks ? 7 : 1));
    } else if (arabic != null) {
      final unit = arabic.group(2)!;
      final weeks = unit.contains('سبوع') || unit.contains('سابيع');
      final dual = unit.endsWith('ين');
      final count = int.tryParse(arabic.group(1) ?? '') ?? (dual ? 2 : 1);
      date = daysAhead(count * (weeks ? 7 : 1));
    } else if (chinese != null) {
      final count = _hanNumber(chinese.group(1)!);
      if (count != null) {
        final weeks = chinese.group(2) != '天' && chinese.group(2) != '日';
        date = daysAhead(count * (weeks ? 7 : 1));
      }
    }
  }

  // --- weekday names -------------------------------------------------------
  if (date == null) {
    final zh = _weekdayZh.firstMatch(lower);
    if (zh != null) {
      final day = '一二三四五六日天'.indexOf(zh.group(2)!).clamp(0, 6);
      final which = zh.group(1);
      if (which != null && which.startsWith('下')) {
        final monday = daysAhead(1 - now.weekday);
        date = DateTime(monday.year, monday.month, monday.day + 7 + day);
      } else {
        var ahead = (day + 1 - now.weekday) % 7;
        if (ahead == 0 && which == null) ahead = 7;
        date = daysAhead(ahead);
      }
    }
  }
  if (date == null) {
    for (var day = 0; day < 7; day++) {
      final match = _weekdayPatterns[day].firstMatch(lower);
      if (match == null) continue;
      // Every list is Monday-first; DateTime.weekday is Monday=1.
      var ahead = (day + 1 - now.weekday) % 7;
      if (ahead == 0 && match.group(1) == null) ahead = 7;
      date = daysAhead(ahead);
      break;
    }
  }

  // --- numeric dates -------------------------------------------------------
  DateTime? dayMonth(int day, int month, int? year) {
    if (day < 1 || day > 31 || month < 1 || month > 12) return null;
    var y = year ?? now.year;
    if (y < 100) y += 2000;
    var d = DateTime(y, month, day);
    if (d.month != month) return null; // 31.2.
    if (year == null && d.isBefore(daysAhead(0))) {
      d = DateTime(y + 1, month, day);
    }
    return d;
  }

  final digits = _hasDigit(text);
  var slashWithoutYear = false;
  if (date == null && digits) {
    // ISO first: 2026-05-12 would otherwise read as nothing at all.
    final iso = _isoDate.firstMatch(text);
    if (iso != null) {
      date = dayMonth(
        int.parse(iso.group(3)!),
        int.parse(iso.group(2)!),
        int.parse(iso.group(1)!),
      );
    }
  }
  if (date == null) {
    final zh = _hanDate.firstMatch(text);
    if (zh != null) {
      final month = _hanNumber(zh.group(2)!);
      final day = _hanNumber(zh.group(3)!);
      if (month != null && day != null) {
        date = dayMonth(
          day,
          month,
          zh.group(1) == null ? null : int.parse(zh.group(1)!),
        );
      }
    }
  }
  if (date == null && digits) {
    final de = _dottedDate.firstMatch(text);
    if (de != null) {
      date = dayMonth(
        int.parse(de.group(1)!),
        int.parse(de.group(2)!),
        de.group(3) == null ? null : int.parse(de.group(3)!),
      );
    }
  }
  if (date == null && digits) {
    final slash = _slashDate.firstMatch(text);
    if (slash != null) {
      final dashed = slash.group(4) != null;
      final year = dashed ? slash.group(6) : slash.group(3);
      date = dayMonth(
        int.parse(slash.group(dashed ? 4 : 1)!),
        int.parse(slash.group(dashed ? 5 : 2)!),
        year == null ? null : int.parse(year),
      );
      slashWithoutYear = date != null && year == null;
    }
  }

  // --- month names: "May 12", "12 May", "12. Mai", "12 de mayo" -----------
  if (date == null && digits) {
    // The earliest month of the year wins, wherever it is in the message.
    int? found;
    for (final match in _monthDate.allMatches(lower)) {
      final month = _monthNamed(match.group(2) ?? match.group(3)!);
      if (month == null || (found != null && month >= found)) continue;
      final day = dayMonth(
        int.parse(match.group(1) ?? match.group(4)!),
        month,
        null,
      );
      if (day == null) continue;
      found = month;
      date = day;
    }
  }

  // --- time of day ---------------------------------------------------------
  int? hour;
  var minute = 0;
  String? period;

  int? clockHour(int h, int m) => h <= 23 && m <= 59 ? h : null;

  final clock = digits ? _clockTime.firstMatch(lower) : null;
  if (clock != null) {
    hour = clockHour(int.parse(clock.group(1)!), int.parse(clock.group(2)!));
    if (hour != null) minute = int.parse(clock.group(2)!);
  }
  if (hour == null && digits) {
    final h = _hTime.firstMatch(lower);
    if (h != null) {
      final m = int.tryParse(h.group(2) ?? '') ?? 0;
      hour = clockHour(int.parse(h.group(1)!), m);
      if (hour != null) minute = m;
    }
  }
  if (hour == null && digits) {
    final ampm = _amPmTime.firstMatch(lower);
    if (ampm != null) {
      final h = int.parse(ampm.group(1)!);
      if (h >= 1 && h <= 12) {
        hour = h;
        period = ampm.group(2);
      }
    }
  }
  if (hour == null && digits) {
    final uhr = _uhrTime.firstMatch(lower);
    if (uhr != null) hour = clockHour(int.parse(uhr.group(1)!), 0);
  }
  if (hour == null && digits) {
    final las = _lasTime.firstMatch(lower);
    if (las != null) hour = clockHour(int.parse(las.group(1)!), 0);
  }
  if (hour == null && digits) {
    final baje = _bajeTime.firstMatch(lower);
    if (baje != null) {
      hour = clockHour(int.parse(baje.group(3)!), 0);
      if (baje.group(2) != null) minute = 30;
      period = baje.group(1);
    }
  }
  if (hour == null && digits) {
    final ar = _arabicTime.firstMatch(lower);
    if (ar != null) {
      hour = clockHour(int.parse(ar.group(1) ?? ar.group(2)!), 0);
      period = ar.group(3);
    }
  }
  if (hour == null) {
    // "下午3点", "晚上七点半", "3点20分". A bare Chinese numeral before 点 is
    // as often "一点" (a little), so it needs a part of the day or a 钟/半/分.
    final zh = _hanTime.firstMatch(text);
    if (zh != null) {
      final digits = int.tryParse(zh.group(2)!) != null;
      if (digits || zh.group(1) != null || zh.group(3) != null) {
        final h = _hanNumber(zh.group(2)!);
        if (h != null) {
          final tail = zh.group(3) ?? '';
          final m = tail == '半'
              ? 30
              : (_hanNumber(tail.replaceAll('分', '')) ?? 0);
          hour = clockHour(h, m);
          if (hour != null) minute = m;
          period = zh.group(1);
        }
      }
    }
  }
  // "tomorrow at 3": a bare hour, believed only beside a day. Said without a
  // part of the day, one to seven is the afternoon — nobody meets at 3 a.m.
  // by writing "at 3".
  if (hour == null && date != null && digits) {
    final bare = _bareHour.firstMatch(lower);
    if (bare != null) {
      final h = int.parse(bare.group(1)!);
      if (h <= 23) {
        hour = h;
        if (h < 12 && _eveningWords.hasMatch(lower)) {
          hour = h + 12;
        } else if (h >= 1 && h <= 7 && !_morningWords.hasMatch(lower)) {
          hour = h + 12;
        }
      }
    }
  }
  // A part of the day written next to an hour: "a las 8 de la tarde",
  // "às 7 da noite", "8h du soir".
  if (hour != null && period == null) {
    final after = _periodAfter.firstMatch(lower);
    if (after != null) period = after.group(1);
  }
  if (hour != null && period != null) {
    if (_pmWords.contains(period) && hour < 12) hour += 12;
    if (_amWords.contains(period) && hour == 12) hour = 0;
  }

  final keyword = _hasKeyword(lower);

  // A bare time with intent still means something — "meeting at 15:00" is
  // today's meeting.
  if (date == null && hour != null && keyword) {
    date = daysAhead(hour < now.hour ? 1 : 0);
  }
  if (date == null) return null;

  // "1/2" is half as often as it is a date; with no year it takes a time or
  // an intent word like the weekdays do.
  if (slashWithoutYear && hour == null && !keyword) return null;

  // A date alone is not yet an event: "born on 12.05.1990" and "see you
  // tomorrow" must not grow calendar chips on their own. Such a candidate
  // comes back with neither a time nor an intent word, and only the semantic
  // assist a layer up may admit it — see `AgendaService`.

  return AgendaCandidate(
    start: DateTime(date.year, date.month, date.day, hour ?? 9, minute),
    hasTime: hour != null,
    keywordMatched: keyword,
    title: agendaTitleFor(text),
  );
}

// Letter-aware word edges: `\b` is ASCII-only, so it sees no boundary in
// front of "übermorgen" and one in the middle of "März". Marks count as part
// of a word: a Devanagari vowel sign is one.
const _edgeBefore = r'(?<![\p{L}\p{M}\p{N}])';
const _edgeAfter = r'(?![\p{L}\p{M}\p{N}])';

/// The little words that lead into a date or a time and mean nothing once it
/// is gone: "on", "next", "am", "um", "bis zum", "el próximo", "à"…
const _leadIns =
    '(?:(?:on|at|by|until|till|this|next|around|the|am|um|ab|bis|gegen|'
    'diesen|nächsten|kommenden|den|vom|zum|el|la|las|los|a|este|esta|'
    'próximo|próxima|proximo|proxima|para|hasta|desde|le|à|au|ce|cette|'
    'prochain|prochaine|pour|vers|o|às|as|na|no|nesta|neste|até|em|'
    'इस|अगले|في|يوم|هذا|هذه)\\s+)*';

/// Words that may follow a date or a time and mean nothing once it is gone:
/// "शुक्रवार को", "الخميس القادم".
const _leadOuts = '(?:\\s+(?:को|से|तक|القادم|القادمة|الجاي))?';

/// Every month name in every language, as alternatives for one pattern.
final _monthNames = [
  for (final m in _months) ...m,
].map(RegExp.escape).join('|');

/// Patterns that cut the "when" out of a message for its title.
final _whenPatterns = [
  for (final when in [
    // 14:30, 14:30 Uhr, 5 pm, 14 Uhr, 19h30
    '\\d{1,2}:\\d{2}(?:\\s?(?:uhr|am|pm|h))?',
    '\\d{1,2}\\s?(?:am|pm|uhr)',
    '\\d{1,2}\\s?h(?:\\d{2})?',
    // 12.5., 12.05.2026, 12/5, 2026-05-12
    '\\d{1,2}\\.\\d{1,2}\\.(?:\\d{2,4})?',
    '\\d{1,2}/\\d{1,2}(?:/\\d{2,4})?',
    '\\d{4}-\\d{1,2}-\\d{1,2}',
    // 12 May, 12. Mai 2026, May 12th, 12 de mayo
    '\\d{1,2}(?:st|nd|rd|th|er|º|ª)?\\.?\\s+(?:of\\s+|de\\s+)?'
        '(?:$_monthNames)(?:,?\\s+(?:de\\s+)?\\d{4})?',
    '(?:$_monthNames)\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s+\\d{4})?',
    // tomorrow, heute Abend, next friday morning, demain soir
    '(?:day after tomorrow|übermorgen|pasado mañana|après-demain|'
        'depois de amanhã|tomorrow|$_tomorrowDe|$_tomorrowEs|demain|amanhã|'
        "today|tonight|heute|hoy|aujourd['’]hui|ce soir|hoje|"
        '${[for (final d in _weekdays) ...d].map(RegExp.escape).join('|')})'
        '$_weekdaySuffix'
        '(?:\\s+(?:morning|afternoon|evening|night|früh|vormittag|'
        'nachmittag|abend|nacht|por la (?:mañana|tarde|noche)|'
        'à noite|de manhã|à tarde|matin|après-midi|soir))?',
    // at 3, um 10, à 8 — the shape [_bareHour] reads
    "(?:at|around|um|gegen|à|vers)\\s+\\d{1,2}(?:\\s*o['’]?clock)?(?![\\d:/])",
    // a las 9 (de la noche), às 7 (da tarde)
    '(?:a\\s+las?|às)\\s+\\d{1,2}(?:\\s+(?:de\\s+la|da|du)\\s+'
        '(?:tarde|noche|noite|soir|mañana|manhã|matin))?',
    'de\\s+la\\s+(?:tarde|noche|mañana)',
    // Hindi and Arabic
    '(?:सुबह|दोपहर|शाम|रात)?\\s*(?:साढ़े\\s+)?\\d{1,2}\\s*बजे',
    '(?:परसों|कल|आज)(?:\\s+(?:सुबह|दोपहर|शाम|रात))?',
    '(?:الساعة|الساعه)\\s*\\d{1,2}(?::\\d{2})?(?:\\s*(?:مساءً|مساء|صباحاً|صباحا|م|ص))?',
    '\\d{1,2}\\s*(?:مساءً|مساء|صباحاً|صباحا)',
    '(?:بعد\\s+)?(?:غدا|غداً|غدًا|بكرة|بكره|اليوم|الليلة)',
  ])
    RegExp(
      '$_edgeBefore$_leadIns(?:$when)$_leadOuts$_edgeAfter',
      caseSensitive: false,
      unicode: true,
    ),
  // Chinese, no word edges: 明天下午3点, 下周三, 5月12日.
  RegExp(
    '(?:在|于)?(?:大后天|后天|明天|明晚|明早|今天|今晚|'
    '(?:下个?|这个?|本)?(?:周|星期|礼拜)[一二三四五六日天]|'
    '(?:\\d{4}年)?$_hanNumeral月$_hanNumeral[日号號]|'
    '$_hanNumeral个?(?:天|日|周|星期|礼拜)(?:后|以后|之后)|'
    '上午|早上|早晨|凌晨|中午|下午|傍晚|晚上|夜里|'
    '$_hanNumeral[点點时時](?:钟|鐘|半|\\d{1,2}分?|$_hanNumeral分)?)+',
    unicode: true,
  ),
];

/// What is left dangling at either end once the date is cut out of a
/// sentence: "Abgabe ist", "and dinner", "the deadline is on".
final _danglingStart = RegExp(
  '^(?:and|und|oder|or|but|aber|also|then|dann|so|y|e|et|o|ou|pero|mais|'
  'mas|entonces|alors|então|और|या|و)\\s+',
  caseSensitive: false,
  unicode: true,
);
final _danglingEnd = RegExp(
  '\\s+(?:is|are|will be|ist|sind|wird|wäre|on|at|by|am|um|bis|for|für|'
  'and|und|or|oder|the|der|die|das|dann|then|es|est|é|el|la|le|de|para|'
  'pour|y|et|e|o|ou|à|a|às|em|no|na|है|को|في|يوم)\$',
  caseSensitive: false,
  unicode: true,
);

final _spaces = RegExp(r'\s+');
final _spaceBeforePunctuation = RegExp(r'\s+(?=[,.;:!?،؟।])');
final _edgePunctuation = RegExp(r'^[\s,.;:!?–—\-،؟।]+|[\s,.;:!?–—\-،؟।]+$');
final _letter = RegExp(r'\p{L}', unicode: true);

/// A calendar title for the message [text]: what it says with the "when"
/// taken out, since the event's own date already carries that.
///
/// "Zahnarzt am Dienstag um 14:30" is "Zahnarzt". Rules only, so it is the
/// title when no model is configured and the fallback when one fails; a
/// message that is nothing *but* a date keeps its own words, because any
/// title beats an empty one.
String agendaTitleFor(String text) {
  final whole = text.trim().replaceAll(_spaces, ' ');

  var title = _foldDigits(whole);
  for (final when in _whenPatterns) {
    title = title.replaceAll(when, ' ');
  }
  title = title
      .replaceAll(_spaces, ' ')
      .replaceAll(_spaceBeforePunctuation, '');
  while (true) {
    final trimmed = title
        .replaceAll(_edgePunctuation, '')
        .replaceFirst(_danglingStart, '')
        .replaceFirst(_danglingEnd, '');
    if (trimmed == title) break;
    title = trimmed;
  }

  // Too little survived to name anything — "Morgen um 9?" is all date. Two
  // Chinese characters are a word ("开会"); two Latin letters are not.
  final letters = _letter.allMatches(title).length;
  final han = _han.allMatches(title).length;
  if (letters < 3 && han < 2) {
    title = whole;
  } else {
    title = title[0].toUpperCase() + title.substring(1);
  }
  if (title.length > 80) title = '${title.substring(0, 77)}…';
  return title;
}
