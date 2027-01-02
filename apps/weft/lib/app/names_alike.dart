/// The letters of other alphabets that look like a Latin one.
const _lookalikes = {
  // Cyrillic
  'а': 'a', 'в': 'b', 'е': 'e', 'ѕ': 's', 'і': 'i', 'ј': 'j', 'к': 'k', //
  'м': 'm', 'н': 'h', 'о': 'o', 'р': 'p', 'с': 'c', 'т': 't', 'у': 'y',
  'х': 'x', 'ԁ': 'd', 'ԛ': 'q', 'ԝ': 'w', 'һ': 'h', 'ё': 'e', 'ї': 'i',
  // Greek
  'α': 'a', 'β': 'b', 'ε': 'e', 'ζ': 'z', 'η': 'h', 'ι': 'i', 'κ': 'k',
  'μ': 'm', 'ν': 'n', 'ο': 'o', 'ρ': 'p', 'τ': 't', 'υ': 'y', 'χ': 'x',
};

final _invisible = RegExp(r'\p{Cf}', unicode: true);
final _space = RegExp(r'\s+');

/// [name] as an eye reads it: without case, spacing and what cannot be seen,
/// and with the letters that only look Latin as if they were. For telling that
/// two names look the same, never that two people are.
String nameAsSeen(String name) {
  final plain = name
      .toLowerCase()
      .replaceAll(_invisible, '')
      .replaceAll(_space, ' ')
      .trim();
  return String.fromCharCodes([
    for (final rune in plain.runes)
      ...(_lookalikes[String.fromCharCode(rune)] ?? String.fromCharCode(rune))
          .runes,
  ]);
}

/// Those of [names] that two or more look like, as [nameAsSeen] gives them.
Set<String> sharedNames(Iterable<String> names) {
  final seen = <String>{};
  return {
    for (final name in names.map(nameAsSeen))
      if (name.isNotEmpty && !seen.add(name)) name,
  };
}
