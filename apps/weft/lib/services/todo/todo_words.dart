import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart' show expectsAnswer;

import 'todo_marks.dart';

/// The words of one language the rules for a to-do's priority go by.
///
/// Whole words, in lower case; a `*` at the end takes any ending. Chinese is
/// written without spaces and is matched anywhere, so its entries have to be
/// words that are not part of others.
@immutable
class TodoWordList {
  const TodoWordList({
    required this.urgent,
    required this.stressed,
    required this.relaxed,
    required this.official,
    required this.asking,
    required this.deadline,
    required this.today,
    required this.tomorrow,
    required this.weekdays,
    this.notDays = const [],
    this.spaced = true,
  });

  final List<String> urgent;

  /// Urgent in a message, "please come quickly". In a title these are mostly
  /// about something else, "the book about important inventions", unless they
  /// stand by themselves: "Important: …".
  final List<String> stressed;

  /// That it can wait. Read before [urgent]: "not urgent" is one of these.
  final List<String> relaxed;

  /// Money, and what an office, a school or a landlord wants by a day.
  final List<String> official;

  /// Asking for something, or asking after it. Beside `expectsAnswer`, which
  /// knows questions.
  final List<String> asking;

  /// How a last day is said, with `{day}` for the day.
  final List<String> deadline;

  final List<String> today;
  final List<String> tomorrow;

  /// Monday to Sunday, each as it is written.
  final List<List<String>> weekdays;

  /// Where a word for a day is not one: "good morning" is "tomorrow" in
  /// German.
  final List<String> notDays;

  final bool spaced;
}

/// By language code: every language the app has.
const Map<String, TodoWordList> kTodoWords = {
  'en': TodoWordList(
    urgent: [
      'urgent',
      'urgently',
      'asap',
      'as soon as possible',
      'immediately',
      'right away',
      'emergency',
      'at once',
    ],
    stressed: ['important', 'quickly', 'quick', 'hurry', 'top priority'],
    relaxed: [
      'can wait',
      'not urgent',
      'no rush',
      'no hurry',
      'whenever you can',
      'whenever suits you',
      'whenever you have time',
      'when you have time',
      'some day',
      'someday',
      'one day',
      'eventually',
      'not important',
      'take your time',
      'no pressure',
      "isn't urgent",
      'at some point',
    ],
    official: [
      'expires',
      'expiry',
      'bill',
      'bills',
      'invoice*',
      'rent',
      'tax',
      'taxes',
      'tax return',
      'fine',
      'loan',
      'insurance',
      'pay',
      'refund',
      'deposit',
      'visa',
      'passport',
      'permit',
      'application',
      'contract',
      'court',
      'tuition',
      'mortgage',
      'subscription',
      'debt',
      'bank transfer',
    ],
    asking: [
      'please',
      'can you',
      'could you',
      'would you',
      'did you',
      'have you',
      'any news',
      'still waiting',
      'waiting for',
      'reminder',
      'remember',
      "don't forget",
      'need',
      'any update',
      'yet',
    ],
    deadline: [
      'by {day}',
      'by next {day}',
      'by this {day}',
      'before {day}',
      'until {day}',
      'till {day}',
      'due {day}',
      'due on {day}',
      'no later than {day}',
      'latest {day}',
    ],
    today: ['today', 'tonight', 'this evening', 'end of day'],
    tomorrow: ['tomorrow'],
    weekdays: [
      ['monday'],
      ['tuesday'],
      ['wednesday'],
      ['thursday'],
      ['friday'],
      ['saturday'],
      ['sunday'],
    ],
  ),
  'de': TodoWordList(
    urgent: [
      'dringend*',
      'sofort',
      'eilig',
      'eilt',
      'schnellstmöglich',
      'asap',
      'so schnell wie möglich',
      'so bald wie möglich',
      'umgehend',
      'notfall',
      'unverzüglich',
      'schnellstens',
    ],
    stressed: ['wichtig', 'schnell', 'beeil dich', 'beeilung', 'höchste zeit'],
    relaxed: [
      'kann warten',
      'hat keine eile',
      'nicht dringend',
      'nicht eilig',
      'eilt nicht',
      'eilt aber nicht',
      'eilt überhaupt nicht',
      'keine eile',
      'kein stress',
      'irgendwann',
      'wenn du zeit hast',
      'bei gelegenheit',
      'nicht wichtig',
      'lass dir zeit',
      'hat zeit',
      'wenn du mal zeit hast',
      'in ruhe',
    ],
    official: [
      'läuft ab',
      'ablauf',
      'rechnung*',
      'miete',
      'steuer*',
      'überweis*',
      'bezahlen',
      'zahlen',
      'zahlung*',
      'mahnung*',
      'versicherung*',
      'antrag',
      'vertrag',
      'frist',
      'bußgeld',
      'strafzettel',
      'finanzamt',
      'reisepass',
      'ausweis',
      'kündigung',
      'kaution',
      'rate',
      'gebühr*',
      'krankenkasse',
    ],
    asking: [
      'bitte',
      'kannst du',
      'könntest du',
      'würdest du',
      'hast du',
      'denkst du',
      'denk an',
      'denk dran',
      'vergiss nicht',
      'brauche',
      'erinnerung',
      'warte noch',
      'warte auf',
      'gibt es was neues',
      'bringst du',
      'machst du',
    ],
    deadline: [
      'bis {day}',
      'bis zum {day}',
      'bis spätestens {day}',
      'bis nächsten {day}',
      'bis kommenden {day}',
      'vor {day}',
      'spätestens {day}',
      'spätestens am {day}',
      'bis {day} früh',
    ],
    today: ['heute', 'heute abend'],
    tomorrow: ['morgen'],
    notDays: ['guten morgen', 'guten-morgen', 'am morgen', 'jeden morgen'],
    weekdays: [
      ['montag'],
      ['dienstag'],
      ['mittwoch'],
      ['donnerstag'],
      ['freitag'],
      ['samstag', 'sonnabend'],
      ['sonntag'],
    ],
  ),
  'fr': TodoWordList(
    urgent: [
      'urgent',
      'urgente',
      'urgence',
      'tout de suite',
      'immédiatement',
      'dès que possible',
      'au plus vite',
      'le plus vite possible',
      'asap',
    ],
    stressed: ['important', 'importante', 'vite', 'dépêche-toi', 'rapidement'],
    relaxed: [
      'quand il y aura le temps',
      'pas urgent',
      'pas pressé',
      "rien d'urgent",
      'rien ne presse',
      'ça ne presse pas',
      'ça peut attendre',
      'quand tu peux',
      'quand tu as le temps',
      'quand tu auras le temps',
      'un jour',
      'prends ton temps',
      'pas important',
      "pas d'urgence",
      'sans urgence',
    ],
    official: [
      'expire',
      'facture*',
      'loyer',
      'impôt*',
      'payer',
      'virement',
      'assurance*',
      'amende',
      'contrat',
      'demande',
      'passeport',
      'visa',
      'dossier',
      'échéance',
      'crédit',
      'caution',
      'déclaration',
      'préfecture',
      'cotisation',
    ],
    asking: [
      "s'il te plaît",
      "s'il te plait",
      "s'il vous plaît",
      'stp',
      'svp',
      'peux-tu',
      'tu peux',
      'pourrais-tu',
      "n'oublie pas",
      'rappel',
      "j'ai besoin",
      'as-tu',
      'tu as pu',
      "j'attends",
      'des nouvelles',
      'toujours pas',
    ],
    deadline: [
      'avant {day}',
      "d'ici {day}",
      'pour {day}',
      "jusqu'à {day}",
      'au plus tard {day}',
      'avant le {day}',
    ],
    today: ["aujourd'hui", 'ce soir'],
    tomorrow: ['demain'],
    weekdays: [
      ['lundi'],
      ['mardi'],
      ['mercredi'],
      ['jeudi'],
      ['vendredi'],
      ['samedi'],
      ['dimanche'],
    ],
  ),
  'es': TodoWordList(
    urgent: [
      'urgente',
      'urgentemente',
      'urge',
      'cuanto antes',
      'lo antes posible',
      'ahora mismo',
      'inmediatamente',
      'de inmediato',
      'emergencia',
      'ya mismo',
    ],
    stressed: ['importante', 'rápido', 'rapido', 'date prisa', 'corre'],
    relaxed: [
      'puede esperar',
      'cuando haya tiempo',
      'no es urgente',
      'no urge',
      'sin prisa',
      'no hay prisa',
      'no corre prisa',
      'cuando puedas',
      'cuando tengas tiempo',
      'algún día',
      'algun dia',
      'con calma',
      'no es importante',
      'tómate tu tiempo',
    ],
    official: [
      'caduca',
      'vence',
      'factura*',
      'alquiler',
      'renta',
      'impuesto*',
      'pagar',
      'pago',
      'transferencia',
      'seguro médico',
      'multa',
      'contrato',
      'solicitud',
      'pasaporte',
      'visado',
      'hipoteca',
      'hacienda',
      'matrícula',
      'plazo',
      'recibo',
      'cuota',
    ],
    asking: [
      'por favor',
      'puedes',
      'podrías',
      'necesito',
      'recuerda',
      'no olvides',
      'no te olvides',
      'has podido',
      'sigo esperando',
      'alguna novedad',
      'todavía',
      'me devuelves',
      'me traes',
      'recordatorio',
    ],
    deadline: [
      'antes del {day}',
      'antes de {day}',
      'para el {day}',
      'para {day}',
      'hasta el {day}',
      'a más tardar el {day}',
      'antes de este {day}',
    ],
    today: ['hoy', 'esta noche', 'esta tarde'],
    tomorrow: ['mañana'],
    notDays: ['la mañana', 'esta mañana'],
    weekdays: [
      ['lunes'],
      ['martes'],
      ['miércoles', 'miercoles'],
      ['jueves'],
      ['viernes'],
      ['sábado', 'sabado'],
      ['domingo'],
    ],
  ),
  'pt': TodoWordList(
    urgent: [
      'urgente',
      'urgentemente',
      'urgência',
      'o quanto antes',
      'o mais rápido possível',
      'o mais rapidamente possível',
      'agora mesmo',
      'imediatamente',
      'emergência',
      'já já',
    ],
    stressed: ['importante', 'rápido', 'rapido', 'depressa', 'despacha-te'],
    relaxed: [
      'pode esperar',
      'quando houver tempo',
      'não é urgente',
      'nao é urgente',
      'sem pressa',
      'não há pressa',
      'não tem pressa',
      'quando puderes',
      'quando puder',
      'quando der',
      'quando tiveres tempo',
      'quando tiver tempo',
      'um dia',
      'algum dia',
      'com calma',
      'não é importante',
    ],
    official: [
      'caduca',
      'vence',
      'expira',
      'fatura*',
      'conta da luz',
      'conta da água',
      'conta do gás',
      'renda',
      'aluguel',
      'imposto*',
      'pagar',
      'pagamento',
      'boleto',
      'transferência',
      'seguro de saúde',
      'multa',
      'contrato',
      'passaporte',
      'finanças',
      'prazo',
      'propina',
      'irs',
      'candidatura',
    ],
    asking: [
      'por favor',
      'podes',
      'pode',
      'poderias',
      'preciso',
      'lembra*',
      'não te esqueças',
      'não esquece',
      'já conseguiste',
      'conseguiu',
      'estou à espera',
      'ainda',
      'alguma novidade',
      'lembrete',
    ],
    deadline: [
      'até {day}',
      'até à {day}',
      'até a {day}',
      'até ao {day}',
      'antes de {day}',
      'para {day}',
      'no máximo até {day}',
    ],
    today: ['hoje', 'esta noite', 'hoje à noite'],
    tomorrow: ['amanhã', 'amanha'],
    weekdays: [
      ['segunda', 'segunda-feira'],
      ['terça', 'terça-feira'],
      ['quarta', 'quarta-feira'],
      ['quinta', 'quinta-feira'],
      ['sexta', 'sexta-feira'],
      ['sábado', 'sabado'],
      ['domingo'],
    ],
  ),
  'zh': TodoWordList(
    spaced: false,
    urgent: [
      '紧急',
      '尽快',
      '马上',
      '立刻',
      '立即',
      '赶紧',
      '赶快',
      '加急',
      '急需',
      '很急',
      '越快越好',
    ],
    stressed: ['重要', '快点', '快一点', '快来'],
    relaxed: [
      '可以等',
      '不急',
      '不着急',
      '不用急',
      '不紧急',
      '有空再',
      '有空的时候',
      '有时间再',
      '慢慢来',
      '以后再说',
      '不重要',
      '改天',
      '总有一天',
    ],
    official: [
      '到期',
      '过期',
      '账单',
      '发票',
      '房租',
      '缴费',
      '付款',
      '交费',
      '报税',
      '税款',
      '罚款',
      '保险',
      '合同',
      '护照',
      '签证',
      '申请表',
      '贷款',
      '水费',
      '电费',
      '押金',
      '学费',
      '截止',
    ],
    asking: [
      '请',
      '麻烦',
      '能不能',
      '可以',
      '帮我',
      '记得',
      '别忘了',
      '需要',
      '还没',
      '提醒',
      '了吗',
      '好了没',
    ],
    deadline: [
      '{day}前',
      '{day}之前',
      '{day}以前',
      '最晚{day}',
      '截止{day}',
      '不晚于{day}',
    ],
    today: ['今天', '今晚', '今日'],
    tomorrow: ['明天', '明日'],
    weekdays: [
      ['周一', '星期一', '礼拜一'],
      ['周二', '星期二', '礼拜二'],
      ['周三', '星期三', '礼拜三'],
      ['周四', '星期四', '礼拜四'],
      ['周五', '星期五', '礼拜五'],
      ['周六', '星期六', '礼拜六'],
      ['周日', '周天', '星期日', '星期天', '礼拜天', '礼拜日'],
    ],
  ),
  'hi': TodoWordList(
    urgent: [
      'तुरंत',
      'तुरन्त',
      'फौरन',
      'फ़ौरन',
      'जल्दी से जल्दी',
      'जल्द से जल्द',
      'अर्जेंट',
      'ज़रूरी',
      'जरूरी',
      'अभी के अभी',
      'आपातकाल',
    ],
    stressed: ['महत्वपूर्ण', 'जल्दी', 'जल्द'],
    relaxed: [
      'जब मन करे',
      'इंतज़ार कर सकता',
      'जल्दी नहीं',
      'कोई जल्दी नहीं',
      'जब समय मिले',
      'जब समय हो',
      'जब भी समय हो',
      'ज़रूरी नहीं',
      'जरूरी नहीं',
      'आराम से',
      'कभी न कभी',
      'किसी दिन',
      'फुर्सत में',
      'फ़ुर्सत में',
    ],
    official: [
      'समाप्त',
      'बिल',
      'किराया',
      'किराये',
      'टैक्स',
      'कर भरना',
      'भुगतान',
      'जुर्माना',
      'बीमा',
      'अनुबंध',
      'पासपोर्ट',
      'वीज़ा',
      'वीजा',
      'आवेदन',
      'लोन',
      'ऋण',
      'फीस',
      'फ़ीस',
      'चालान',
      'किस्त',
    ],
    asking: [
      'कृपया',
      'प्लीज़',
      'प्लीज',
      'सकते हो',
      'सकती हो',
      'सकते हैं',
      'देना',
      'दीजिए',
      'याद',
      'भूलना मत',
      'मत भूलना',
      'चाहिए',
      'अभी तक',
      'इंतज़ार',
      'इंतजार',
      'क्या हुआ',
    ],
    deadline: ['{day} तक', '{day} से पहले', '{day} के पहले'],
    today: ['आज', 'आज रात'],
    tomorrow: ['कल'],
    weekdays: [
      ['सोमवार'],
      ['मंगलवार'],
      ['बुधवार'],
      ['गुरुवार', 'गुरूवार', 'बृहस्पतिवार'],
      ['शुक्रवार'],
      ['शनिवार'],
      ['रविवार', 'इतवार'],
    ],
  ),
  'ar': TodoWordList(
    urgent: [
      'عاجل',
      'عاجلا',
      'عاجلة',
      'مستعجل',
      'مستعجلة',
      'فورا',
      'حالا',
      'في اسرع وقت',
      'باسرع وقت',
      'ضروري',
      'ضرورية',
      'طارئ',
    ],
    stressed: ['مهم', 'مهمة', 'بسرعة', 'اسرع'],
    relaxed: [
      'يمكن ان ينتظر',
      'غير عاجل',
      'ليس عاجلا',
      'لا داعي للعجلة',
      'لا داعي للاستعجال',
      'مش مستعجل',
      'على مهلك',
      'خذ وقتك',
      'عندما يكون لديك وقت',
      'وقت ما تقدر',
      'يوما ما',
      'في يوم من الايام',
      'غير مهم',
      'بدون عجلة',
    ],
    official: [
      'ينتهي',
      'تنتهي',
      'فاتورة',
      'فواتير',
      'ايجار',
      'ضريبة',
      'ضرائب',
      'دفع',
      'سداد',
      'غرامة',
      'تامين',
      'عقد',
      'جواز السفر',
      'تاشيرة',
      'طلب التقديم',
      'قرض',
      'رسوم',
      'قسط',
      'تحويل بنكي',
    ],
    asking: [
      'من فضلك',
      'لو سمحت',
      'رجاء',
      'ممكن',
      'هل يمكنك',
      'هل تستطيع',
      'احتاج',
      'لا تنس',
      'لا تنسى',
      'تذكير',
      'ما زلت انتظر',
      'بانتظار',
      'اريد',
    ],
    deadline: [
      'قبل {day}',
      'قبل يوم {day}',
      'حتى {day}',
      'حتى يوم {day}',
      'بحلول {day}',
      'بحلول يوم {day}',
      'في موعد اقصاه {day}',
    ],
    today: ['اليوم', 'الليلة', 'هذا المساء'],
    tomorrow: ['غدا', 'بكرة'],
    weekdays: [
      ['الاثنين', 'الاتنين'],
      ['الثلاثاء'],
      ['الاربعاء'],
      ['الخميس'],
      ['الجمعة'],
      ['السبت'],
      ['الاحد'],
    ],
  ),
};

/// What a line said about how pressing something is.
@immutable
class TodoReading {
  const TodoReading({this.tone, this.by, this.official = false});

  final TodoTone? tone;

  /// The last day it named.
  final DateTime? by;
  final bool official;
}

/// Reads [text], written at [at], in whichever of the app's languages it is:
/// people write in more than one, and the phone's says nothing about a chat.
///
/// A bare "today" or "tomorrow" is a day only in a [title]: in a message it
/// is as often about something else.
TodoReading readTodoWords(
  String text, {
  required DateTime at,
  bool title = false,
}) {
  final line = _plain(text);
  if (line.isEmpty) return const TodoReading();
  final relaxed = _relaxed.hasMatch(line);
  final rest = relaxed ? line.replaceAll(_relaxed, ' ') : line;
  return TodoReading(
    tone: _urgent.hasMatch(rest) || (title ? _alone : _stressed).hasMatch(rest)
        ? TodoTone.urgent
        : relaxed
        ? TodoTone.relaxed
        : null,
    official: _official.hasMatch(line),
    by: _dayIn(line, at.toLocal(), title: title),
  );
}

/// Whether [text] asks for something, or after it.
bool _asks(String text) => _asking.hasMatch(_plain(text));

DateTime? _dayIn(String text, DateTime at, {required bool title}) {
  final line = text.replaceAll(_notDays, ' ');
  DateTime day(int ahead) => DateTime(at.year, at.month, at.day + ahead);
  for (var weekday = 1; weekday <= 7; weekday++) {
    if (!_byWeekday[weekday - 1].hasMatch(line)) continue;
    // "By Monday", said on a Monday, is the next one.
    return day((weekday - at.weekday + 6) % 7 + 1);
  }
  if (_byToday.hasMatch(line) || title && _today.hasMatch(line)) return day(0);
  if (_byTomorrow.hasMatch(line) || title && _tomorrow.hasMatch(line)) {
    return day(1);
  }
  return null;
}

/// What the messages behind a to-do said, in any order. [added] when it was
/// made from them: then somebody asked, whatever the words. A message that
/// only changed it ("the party is on Friday now") has to ask to count.
TodoSignals readTodoSignals(
  Iterable<WeftMessage> messages, {
  bool added = true,
}) {
  var signals = const TodoSignals();
  final others = <WeftMessage>[];
  for (final message in messages) {
    final read = readTodoWords(_said(message), at: message.timestamp);
    signals = signals.merge(
      TodoSignals(
        // "Which cake?" is no promise to bring one.
        promised: message.isOwn && !asksForTodo(message)
            ? message.timestamp
            : null,
        tone: read.tone,
        toneAt: read.tone == null ? null : message.timestamp,
        by: read.by,
        byAt: read.by == null ? null : message.timestamp,
      ),
    );
    if (!message.isOwn) others.add(message);
  }
  if (others.isEmpty) return signals;
  final asked = [
    for (final message in others)
      if (asksForTodo(message)) message.timestamp,
  ];
  if (asked.isEmpty && !added) return signals;
  others.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return signals.merge(
    TodoSignals(asks: asked.isEmpty ? [others.last.timestamp] : asked),
  );
}

/// Whether [message] reads like somebody wanting something done.
bool asksForTodo(WeftMessage message) =>
    expectsAnswer(message) || _asks(_said(message));

String _said(WeftMessage message) =>
    message.transcript?.trim().isNotEmpty ?? false
    ? message.transcript!
    : message.searchableText;

/// [text] the way the lists are written: lower case, one kind of apostrophe,
/// and Arabic without the marks and the forms of alef people leave out.
String _plain(String text) => text
    .toLowerCase()
    .replaceAll('’', "'")
    .replaceAll(RegExp('[\u064b-\u0652\u0640]'), '')
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

RegExp _any(Iterable<String> Function(TodoWordList words) pick) {
  final spaced = <String>[];
  final anywhere = <String>[];
  final arabic = <String>[];
  for (final MapEntry(key: language, value: words) in kTodoWords.entries) {
    (!words.spaced ? anywhere : (language == 'ar' ? arabic : spaced)).addAll(
      pick(words),
    );
  }
  String one(String word) => word.endsWith('*')
      ? '${RegExp.escape(word.substring(0, word.length - 1))}'
            r'[\p{L}\p{M}]*'
      : RegExp.escape(word);
  // The longest first: "not urgent" before what is part of it.
  String all(List<String> words) => ([
    ...words,
  ]..sort((a, b) => b.length.compareTo(a.length))).map(one).join('|');
  // Matches nothing, for a script with no words of a kind.
  String or(List<String> words) => words.isEmpty ? r'(?!)' : all(words);
  const before = r'(?<![\p{L}\p{M}\p{N}])';
  const after = r'(?![\p{L}\p{M}\p{N}])';
  return RegExp(
    '$before(?:${or(spaced)})$after|'
    // "And", "the" and the like are written onto an Arabic word.
    '$before[وفبلك]?(?:ال|ل)?(?:${or(arabic)})$after|'
    '${or(anywhere)}',
    unicode: true,
  );
}

/// [phrase], but not where the line says "not" before it.
RegExp _unlessNot(RegExp phrase) => RegExp(
  r'(?<!(?:not|nicht|pas|no|não|nao|不|不要|मत|ليس|لا) ?)'
  '(?:${phrase.pattern})',
  unicode: true,
);

Iterable<String> _deadlines(TodoWordList words, List<String> days) => [
  for (final pattern in words.deadline)
    for (final day in days) pattern.replaceFirst('{day}', day),
];

final RegExp _urgent = _any((w) => w.urgent);
final RegExp _stressed = _any((w) => w.stressed);
final RegExp _alone = RegExp(
  '^(?:${_stressed.pattern}) ?[:!,-]|(?:${_stressed.pattern}) ?!*\$',
  unicode: true,
);
final RegExp _notDays = _any((w) => w.notDays);
final RegExp _relaxed = _any((w) => w.relaxed);
final RegExp _official = _any((w) => w.official);
final RegExp _asking = _any((w) => w.asking);
final RegExp _today = _any((w) => w.today);
final RegExp _tomorrow = _any((w) => w.tomorrow);
final RegExp _byToday = _unlessNot(_any((w) => _deadlines(w, w.today)));
final RegExp _byTomorrow = _unlessNot(_any((w) => _deadlines(w, w.tomorrow)));
final List<RegExp> _byWeekday = [
  for (var i = 0; i < 7; i++)
    _unlessNot(_any((w) => _deadlines(w, w.weekdays[i]))),
];
