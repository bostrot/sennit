import 'package:meta/meta.dart';

/// Finding somebody by a phone number that is still being typed.
///
/// The opposite trade from `normalizePhone`: that one decides whether two
/// people are the same and gives up when in doubt, this one only offers rows
/// to look at, so it accepts a number in whichever form it was written and
/// works from the first few digits on.

/// Fewest digits, trunk zero and `+` aside, that look for a number at all.
const int _minDigits = 4;

/// From here on a run of digits may be anywhere in the number; shorter ones
/// have to be its beginning or its end, or they would be in half of them.
const int _minInside = 6;

/// Agreement this long at the end is taken for the same number when the
/// countries cannot be compared.
const int _minTail = 7;

/// Most digits a number has, E.164's fifteen and an international `00`.
const int _maxDigits = 17;

final RegExp _invisible = RegExp(
  '[\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]',
);

/// Digits and what people write between them, a plus only in front.
final RegExp _numberShaped = RegExp(
  r'^\(?\+?[\d\s()\[\]./\u2010-\u2015\u2212-]*$',
);

/// `24.12.`, `24.12.2025`, `12/2025`, `2025-12-24` and a bare year: digits
/// people search messages for.
final RegExp _dateShaped = RegExp(
  r'^(\d{1,2}[./-]\d{1,2}[./]?'
  r'|\d{1,2}[./-]\s?\d{1,2}[./-]\s?(\d{2}|\d{4})'
  r'|\d{1,2}[./-]\d{4}'
  r'|(19|20)\d\d([./-]\d{1,2}){0,2})$',
);

final RegExp _nonDigit = RegExp(r'\D');
final RegExp _leadingZeros = RegExp('^0+');

/// [text] in ASCII digits and without the invisible marks a number copied out
/// of another app carries, or null when it is not written like a number.
String? _numberIn(String text) {
  final written = _asciiDigits(text);
  if (!written.contains(RegExp(r'\d')) ||
      !_numberShaped.hasMatch(written) ||
      _dateShaped.hasMatch(written)) {
    return null;
  }
  return written;
}

/// [text] trimmed, without invisible marks, its digits and plus in ASCII.
String _asciiDigits(String text) {
  final out = StringBuffer();
  for (final rune in text.replaceAll(_invisible, '').trim().runes) {
    final zero = switch (rune) {
      >= 0x660 && <= 0x669 => 0x660, // Arabic
      >= 0x6f0 && <= 0x6f9 => 0x6f0, // Persian and Urdu
      >= 0x966 && <= 0x96f => 0x966, // Devanagari
      >= 0xff10 && <= 0xff19 => 0xff10, // full width
      _ => null,
    };
    out.writeCharCode(
      zero != null
          ? 0x30 + rune - zero
          : rune == 0xff0b
          ? 0x2b
          : rune,
    );
  }
  return out.toString();
}

/// Whether [text] is written like a phone number, however little of it there
/// is yet. Such a query says nothing a search by meaning could use, and stays
/// on the device.
bool looksLikePhoneNumber(String text) => _numberIn(text) != null;

/// Digits and what people write between them, somewhere in a text.
final RegExp _numberInside = RegExp(
  r'\+?\(?\d[\d\s()\[\]./\u2010-\u2015\u2212-]*',
);

/// Whether a phone number, or the start of one, is anywhere in [text]: "call
/// 0151 234". Dates, years, prices and postcodes are not; a long number of
/// another kind is taken for one, since such a query stays on the device.
bool containsPhoneNumber(String text) {
  if (looksLikePhoneNumber(text)) return true;
  for (final match in _numberInside.allMatches(_asciiDigits(text))) {
    final run = match[0]!.trim();
    if (_dateShaped.hasMatch(run)) continue;
    final digits = run.replaceAll(_nonDigit, '');
    final dialled = run.startsWith(RegExp(r'\+|\(?0'));
    if (digits.length >= (dialled ? 3 : _minInside)) return true;
  }
  return false;
}

/// The digits of [written], and whether it says which country they are in.
({String digits, bool international}) _digitsOf(
  String written,
  List<String> regions,
) {
  final plus = written.contains('+');
  final all = written.replaceAll(_nonDigit, '');
  final exit = plus
      ? 0
      : all.startsWith('00')
      ? 2
      : regions.contains('1') && all.startsWith('011')
      ? 3
      : null;
  if (exit == null) return (digits: all, international: false);
  // The zero of `+49 (0)151 …` is only dialled inside the country.
  final digits = written.replaceFirst('(0)', '').replaceAll(_nonDigit, '');
  return (digits: digits.substring(exit), international: true);
}

/// The full numbers [national], written without a country, stands for in
/// [regions].
Iterable<String> _inRegions(String national, List<String> regions) sync* {
  for (final code in regions) {
    yield '$code${national.replaceFirst(_leadingZeros, '')}';
    // Italy and a few others keep the zero.
    if (national.startsWith('0')) yield '$code$national';
    // Countries that dial something else than a zero in front.
    if (code == '7' && national.startsWith('8')) {
      yield '7${national.substring(1)}';
    }
    if (code == '36' && national.startsWith('06')) {
      yield '36${national.substring(2)}';
    }
  }
}

/// One number a chat is known to have.
@immutable
class KnownPhone {
  const KnownPhone._(
    this.label,
    this._full,
    this._national, {
    required this.fromAddressBook,
  });

  /// A number whose country is known, as digits with or without the `+`.
  factory KnownPhone.international(String number) {
    final digits = number.replaceAll(_nonDigit, '');
    return KnownPhone._('+$digits', [digits], null, fromAddressBook: false);
  }

  /// A number as somebody wrote it, or null when [text] is not one.
  static KnownPhone? parse(
    String text, {
    List<String> regions = const [],
    bool fromAddressBook = false,
  }) {
    final written = _numberIn(text);
    if (written == null) return null;
    final (:digits, :international) = _digitsOf(written, regions);
    if (digits.length < _minTail || digits.length > _maxDigits) return null;
    if (international) {
      return KnownPhone._(
        '+$digits',
        [digits],
        null,
        fromAddressBook: fromAddressBook,
      );
    }
    return KnownPhone._(
      written,
      [
        ..._inRegions(digits, regions),
        // Long enough to have its country in front already, plus forgotten.
        if (!digits.startsWith('0') && digits.length > 10) digits,
      ],
      digits.replaceFirst(_leadingZeros, ''),
      fromAddressBook: fromAddressBook,
    );
  }

  /// The number to show.
  final String label;

  /// Whether the number is only known from the address book.
  final bool fromAddressBook;

  /// The number with its country, one per region it may be in.
  final List<String> _full;

  /// The number without its country, when that is how it was written.
  final String? _national;
}

/// What somebody typed into a search field, read as a phone number.
class PhoneQuery {
  PhoneQuery._(this._digits, this._starts, {required this._international});

  /// Reads [text], or returns null when it is no number, or too little of one
  /// to look for.
  ///
  /// [regions] are the calling codes a number without a country is read in.
  static PhoneQuery? parse(String text, {List<String> regions = const []}) {
    final written = _numberIn(text);
    if (written == null) return null;
    final (:digits, :international) = _digitsOf(written, regions);
    final significant = digits.replaceFirst(_leadingZeros, '');
    if (significant.length < _minDigits || digits.length > _maxDigits) {
      return null;
    }
    return PhoneQuery._(digits, [
      if (international || !digits.startsWith('0')) digits,
      if (!international) ..._inRegions(digits, regions),
      // `+49 0151 …`: the zero that has no place behind the country.
      if (international)
        for (final code in regions)
          if (digits.startsWith('${code}0'))
            '$code${digits.substring(code.length + 1)}',
    ], international: international);
  }

  final String _digits;

  /// What the full number may begin with.
  final List<String> _starts;
  final bool _international;

  String get _significant => _digits.replaceFirst(_leadingZeros, '');

  bool matches(KnownPhone phone) {
    if (phone._full.any((full) => _starts.any(full.startsWith))) return true;
    if (_international) return false;
    final national = phone._national;
    if (national != null && national.startsWith(_significant)) return true;
    // A zero in front is the beginning of a number, not its middle.
    if (_digits.startsWith('0')) return false;
    return [...phone._full, ?national].any(
      (number) =>
          number.endsWith(_digits) ||
          (_digits.length >= _minInside && number.contains(_digits)),
    );
  }

  /// Whether [phone] ends the way this does, for when nothing [matches]: a
  /// number of another country written without it, a number known only without
  /// its country, or one of the countries that put a digit in between.
  bool matchesEnd(KnownPhone phone) {
    final national = phone._national;
    if (!_international) {
      final tail = _significant;
      return tail.length >= _minTail &&
          phone._full.any((full) => full.endsWith(tail));
    }
    if (national != null &&
        national.length >= _minTail &&
        _digits.endsWith(national)) {
      return true;
    }
    const tail = 9;
    if (_digits.length <= tail + 1) return false;
    final end = _digits.substring(_digits.length - tail);
    final country = _digits.substring(0, 2);
    return phone._full.any(
      (full) => full.endsWith(end) && full.startsWith(country),
    );
  }
}

/// The numbers behind each chat, to look one up in.
@immutable
class PhoneIndex {
  const PhoneIndex(this._phones, {this.regions = const []});

  static const PhoneIndex empty = PhoneIndex({});

  final Map<String, List<KnownPhone>> _phones;

  /// The calling codes a number without a country is read in.
  final List<String> regions;

  /// The chats [text] is a number of, each once, with the number it matched.
  /// Empty when [text] is not a phone number.
  Map<String, KnownPhone> search(String text) {
    final query = PhoneQuery.parse(text, regions: regions);
    if (query == null) return const {};
    final found = _where(query.matches);
    return found.isEmpty ? _where(query.matchesEnd) : found;
  }

  Map<String, KnownPhone> _where(bool Function(KnownPhone) test) {
    final found = <String, KnownPhone>{};
    for (final MapEntry(key: id, value: phones) in _phones.entries) {
      for (final phone in phones) {
        if (!test(phone)) continue;
        found[id] = phone;
        break;
      }
    }
    return found;
  }
}
