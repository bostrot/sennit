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
