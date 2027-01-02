/// Comparing what people and models call things: without case, accents and
/// punctuation, in every language the app has.
library;

const Map<String, String> _plainLetters = {
  'àáâãäåāăą': 'a', 'çćč': 'c', 'èéêëēėę': 'e', 'ìíîïī': 'i', 'ñń': 'n', //
  'òóôõöøō': 'o', 'ùúûüū': 'u', 'ýÿ': 'y', 'ß': 's', 'أإآٱ': 'ا', 'ى': 'ي',
  'ة': 'ه',
};

final Map<int, String> _letters = {
  for (final MapEntry(:key, :value) in _plainLetters.entries)
    for (final rune in key.runes) rune: value,
};

/// [text] in small letters, without accents, with plain digits.
String foldText(String text) {
  final out = StringBuffer();
  for (final rune in text.toLowerCase().runes) {
    // Arabic vowel signs and the lengthening stroke.
    if (rune >= 0x64B && rune <= 0x652 || rune == 0x640) continue;
    if (rune >= 0x660 && rune <= 0x669) {
      out.write(rune - 0x660);
    } else if (rune >= 0x966 && rune <= 0x96F) {
      out.write(rune - 0x966);
    } else {
      out.write(_letters[rune] ?? String.fromCharCode(rune));
    }
  }
  return out.toString();
}

final RegExp _word = RegExp(r"[\p{L}\p{M}\p{N}]+", unicode: true);
final RegExp _han = RegExp(r'\p{Script=Han}', unicode: true);

/// The words of [text], folded.
List<String> wordsOf(String text) => [
  for (final match in _word.allMatches(foldText(text))) _root(match[0]!),
];

/// Arabic writes "the" and "and" onto the word.
String _root(String word) {
  for (final prefix in const ['وال', 'بال', 'ال', 'لل']) {
    if (word.length > prefix.length + 2 && word.startsWith(prefix)) {
      return word.substring(prefix.length);
    }
  }
  return word;
}

/// Whether two words are one but for their ending: "receipt", "receipts".
bool sameWord(String a, String b) {
  if (a == b) return true;
  final shorter = a.length < b.length ? a : b;
  final longer = a.length < b.length ? b : a;
  if (shorter.length < 4) return false;
  var common = 0;
  while (common < shorter.length && shorter[common] == longer[common]) {
    common++;
  }
  return common >= 4 &&
      common >= shorter.length - 1 &&
      longer.length - common <= 3;
}

/// Words that say nothing about which setting is meant.
final Set<String> _filler = {
  ...wordsOf(
    'the a an of to for in on at my me it and or with by when from as is be '
    'show use send your you all turn switch set please chat chats '
    'der die das den dem ein eine einen zu zum zur von vom im am auf bei mit '
    'und oder mein meine meinen bitte als wenn ist zeigen anzeigen senden '
    'verwenden nutzen '
    'el la los las un una de del en con y o mi mis al por para mostrar usar '
    'enviar si se '
    'le les des du et ou mon ma mes au aux sur dans avec afficher utiliser '
    'envoyer pour par '
    'os as um uma do da dos das no na nos nas com e meu minha ao '
    'का की के को में से पर और या मेरा मेरी मेरे दिखाएँ भेजें '
    'في من على إلى مع أو و عن عند',
  ),
};

/// How much of [phrase] is in [text]: 1 for all of its telling words.
/// Chinese has no spaces, so there it is all or nothing.
double phraseIn(String phrase, String text) {
  if (_han.hasMatch(phrase)) {
    String tight(String s) => foldText(s).replaceAll(RegExp(r'\s'), '');
    return tight(text).contains(tight(phrase)) ? 1 : 0;
  }
  final all = wordsOf(phrase);
  final telling = [
    for (final word in all)
      if (!_filler.contains(word)) word,
  ];
  final wanted = telling.isEmpty ? all : telling;
  if (wanted.isEmpty) return 0;
  final said = wordsOf(text);
  final found = wanted.where((w) => said.any((s) => sameWord(s, w))).length;
  return found / wanted.length;
}

/// How many telling words [phrase] has.
int tellingWords(String phrase) {
  if (_han.hasMatch(phrase)) return phrase.length;
  return wordsOf(phrase).where((w) => !_filler.contains(w)).length;
}

/// Whether [text] has one of [words] in it, each a word or a phrase, parted
/// by `|`.
bool saysAnyOf(String text, String words) {
  final said = wordsOf(text);
  final tight = foldText(text).replaceAll(RegExp(r'\s'), '');
  for (final entry in words.split('|')) {
    if (_han.hasMatch(entry)) {
      if (tight.contains(foldText(entry))) return true;
      continue;
    }
    final phrase = wordsOf(entry);
    if (phrase.isEmpty) continue;
    for (var i = 0; i + phrase.length <= said.length; i++) {
      var all = true;
      for (var j = 0; j < phrase.length && all; j++) {
        all = said[i + j] == phrase[j];
      }
      if (all) return true;
    }
  }
  return false;
}

/// What one sign of a word is.
const String _sign = r'[\p{L}\p{M}\p{N}]';

/// [text] in small letters without [phrases] in it, each a word or several.
String withoutPhrases(String text, Iterable<String> phrases) {
  var left = text.toLowerCase().replaceAll('’', "'");
  // The longer ones first: "text size" before "text".
  final longest = {
    for (final phrase in phrases)
      if (phrase.trim().isNotEmpty) ...[phrase.toLowerCase(), foldText(phrase)],
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  for (final phrase in longest) {
    if (_han.hasMatch(phrase)) {
      left = left.replaceAll(phrase, ' ');
      continue;
    }
    final words = [
      for (final match in _word.allMatches(phrase)) RegExp.escape(match[0]!),
    ];
    if (words.isEmpty) continue;
    left = left.replaceAll(
      RegExp(
        '(?<!$_sign)(?:وال|بال|ال|لل)?${words.join(r"[^\p{L}\p{M}\p{N}]+")}'
        '(?!$_sign)',
        unicode: true,
      ),
      ' ',
    );
  }
  return left.replaceAll(RegExp(r'\s+'), ' ').trim();
}

const String _not =
    'not|don t|dont|doesn t|won t|shouldn t|can t|cannot|isn t|didn t|'
    'wouldn t|aren t|never|'
    'nicht|nie|niemals|nein|kein|keine|keinen|keinem|keiner|keines|'
    'nunca|jamás|ni|ningún|ninguna|tampoco|'
    'ne|n|pas|jamais|aucun|aucune|'
    'não|nem|nenhum|nenhuma|'
    'नहीं|मत|ना|न|'
    '不|别|勿|没|'
    'لا|لن|لم|ليس|مش|بلا';

/// Doing without something, which is a "not" as well.
const String _without =
    'without|avoid|stop using|stop having|quit using|do without|leave out|'
    'get rid of|away with|'
    'ohne|vermeide|vermeiden|weglassen|weggelassen|verzichte|verzichten|'
    'hör auf|höre auf|aufhören|'
    'sin|evita|evitar|evite|deja de usar|dejar de usar|deja de utilizar|'
    'dejar de utilizar|'
    'sans|évite|éviter|évitez|arrête d utiliser|arrêter d utiliser|'
    'arrêtez d utiliser|'
    'sem|evitem|pare de usar|para de usar|parar de usar|deixe de usar|'
    'deixa de usar|deixar de usar|'
    'बिना|बगैर|बग़ैर|से बचो|से बचें|इस्तेमाल बंद|उपयोग बंद|'
    '避免|停止使用|停用掉|弃用|省去|'
    'بدون|دون|من غير|تجنب|توقف عن استخدام|كف عن استخدام|استغن عن';

/// "Lass den Dunkelmodus weg", with something between the two.
final RegExp _leaveOut = RegExp(
  r'(?<!\p{L})(lass|lasse|lassen)\s.*\sweg(?!\p{L})|'
  r'(?<!\p{L})leave\s.*\sout(?!\p{L})',
  unicode: true,
);

/// "Sem", "Sin" and "Sans" in the middle of a sentence are names.
final RegExp _nameLikeWithout = RegExp(
  r'(?<=\S\s+)(Sem|Sin|Sans)(?!\p{L})',
  unicode: true,
);

/// Names with such a word in them, and "never" as what is to be set.
const String _notInNames =
    'do not disturb|don t disturb|nicht stören|no molestar|ne pas déranger|'
    'não perturbe|não perturbar|nao perturbe|勿扰|免打扰|特别|分别|区别|级别|别名|'
    'to never|auf nie|a nunca|sur jamais|para nunca|em nunca|设为从不|设置为从不|'
    'तक नहीं|manter no topo|ouvir no ouvido|而不是|不受|识别|بلا صوت|'
    'without sound|without a sound|without end|without limit|ohne ton|'
    'ohne ende|ohne ablauf|ohne limit|sin sonido|sin fin|sin límite|'
    'sans son|sans fin|sans limite|sem som|sem fim|sem limite|बिना आवाज़|'
    'बिना आवाज़ के|बिना रुके|بدون صوت|دون صوت|بدون نهاية|دون نهاية';

/// Portuguese says "no" for "in the".
const String _portuguese =
    'ative|ativar|desative|desativar|ligue|ligar|desligue|desligar|coloque|'
    'mude|silencie|deixe|deixa|aumente|diminua|mostre|oculte|quero|modo escuro|'
    'telefone|aparelho|aplicativo';

/// Whether [text] says what is not wanted: "don't turn on dark mode".
///
/// What is wanted instead is anybody's guess, so nothing is changed.
bool saysNot(String text) {
  final own = withoutPhrases(
    text.replaceAll(_nameLikeWithout, ' '),
    _notInNames.split('|'),
  );
  if (saysAnyOf(own, _not) ||
      saysAnyOf(own, _without) ||
      _leaveOut.hasMatch(own)) {
    return true;
  }
  final at = wordsOf(own).indexOf('no');
  return at == 0 || at > 0 && !saysAnyOf(own, _portuguese);
}
