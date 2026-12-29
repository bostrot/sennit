import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_merge/weft_merge.dart' show callingCodeIn;

/// One address-book person as the inbox needs them: a name and maybe a face.
@immutable
class DeviceContact {
  const DeviceContact({required this.name, this.photoPath, this.birthday});

  final String name;

  /// The birthday the address book holds, as `YYYY-MM-DD` or `--MM-DD`
  /// (see `YearlyDate`), or null.
  final String? birthday;

  /// A thumbnail written to the app's own storage, or null for no photo.
  final String? photoPath;

  /// [photoPath] as an image URL the avatar widget understands.
  String? get photoUrl =>
      photoPath == null ? null : Uri.file(photoPath!).toString();

  @override
  bool operator ==(Object other) =>
      other is DeviceContact &&
      other.name == name &&
      other.photoPath == photoPath &&
      other.birthday == birthday;

  @override
  int get hashCode => Object.hash(name, photoPath, birthday);
}

/// The address book, looked up by phone number.
///
/// The two sides of a lookup almost never write a number the same way: a
/// bridge says `+4915112345678`, the SMS provider that or `0151 12345678`, and
/// the contacts app stores whatever was typed into it years ago. Two numbers
/// are the same when they are the same **from end to end**:
///
/// - with a country on both sides, every digit;
/// - with the country missing on one side, every digit of the national number,
///   the zero dialled in front of it aside, behind a calling code that exists.
///   Once the user's country is known, only that country's.
///
/// The end of a number alone is never enough: strangers share it.
///
/// Short codes (`22020`) match exactly or not at all.
@immutable
class ContactBook {
  /// [byNumber] is keyed by numbers as [fromEntries] files them: with a plus
  /// where the country is known, and as dialled where it is not.
  ContactBook(
    Map<String, DeviceContact> byNumber, {
    this.defaultCountryCode,
    this.isComplete = false,
  }) : _byNumber = Map.unmodifiable(byNumber) {
    final ambiguous = <String>{};
    for (final MapEntry(key: number, value: contact) in byNumber.entries) {
      final read = _read(number, defaultCountryCode);
      for (final full in read.full) {
        // The first contact to claim a number keeps it, so a shared office
        // line does not flip between two names from one read to the next.
        _full.putIfAbsent(_canonical(full), () => contact);
        for (final national in _nationalForms(full)) {
          final other = _nationalOfFull.putIfAbsent(national, () => contact);
          // The same national number in two countries is two people.
          if (other != contact) ambiguous.add(national);
        }
      }
      if (read.national case final national?) {
        _national.putIfAbsent(national, () => contact);
      }
    }
    ambiguous.forEach(_nationalOfFull.remove);
  }

  /// No contacts: what the inbox uses while the preference is off.
  static final ContactBook empty = ContactBook(const {});

  /// Builds the book from `(name, photo, numbers, birthday)` rows as a contacts provider
  /// hands them over, reading each number against [defaultCountryCode].
  factory ContactBook.fromEntries(
    Iterable<
      ({String name, String? photoPath, List<String> numbers, String? birthday})
    >
    entries, {
    String? defaultCountryCode,
  }) {
    final byNumber = <String, DeviceContact>{};
    for (final entry in entries) {
      final name = entry.name.trim();
      if (name.isEmpty) continue;
      final contact = DeviceContact(
        name: name,
        photoPath: entry.photoPath,
        birthday: entry.birthday,
      );
      for (final number in entry.numbers) {
        final read = _read(number, defaultCountryCode);
        for (final full in read.full) {
          byNumber.putIfAbsent('+$full', () => contact);
        }
        if (read.national case final national?) {
          byNumber.putIfAbsent(national, () => contact);
        }
      }
    }
    return ContactBook(
      byNumber,
      defaultCountryCode: defaultCountryCode,
      isComplete: true,
    );
  }

  /// Whether this says all there is to know: read from the device, and not the
  /// stored copy, which has lost which numbers are one entry's.
  final bool isComplete;

  /// Country calling code national numbers are read against, if known.
  final String? defaultCountryCode;

  final Map<String, DeviceContact> _byNumber;

  /// By number with its country, without the plus.
  final Map<String, DeviceContact> _full = {};

  /// By number as dialled inside a country nobody named.
  final Map<String, DeviceContact> _national = {};

  /// The numbers in [_full] as they would be dialled inside their country.
  final Map<String, DeviceContact> _nationalOfFull = {};

  /// Fewest digits worth filing: a short code.
  static const int _minDigits = 3;

  /// Most digits a short code has; see `kShortCodeMaxDigits`.
  static const int _maxShortCodeDigits = 6;

  bool get isEmpty => _byNumber.isEmpty;

  /// The contact [phone] belongs to, or null.
  DeviceContact? lookup(String? phone) {
    if (phone == null || _byNumber.isEmpty) return null;
    final (:full, :national) = _read(phone, defaultCountryCode);
    for (final number in full) {
      if (_full[_canonical(number)] case final contact?) return contact;
    }
    for (final number in full) {
      for (final form in _nationalForms(number)) {
        if (_national[form] case final contact?) return contact;
      }
    }
    if (national == null) return null;
    if (_national[national] case final contact?) return contact;
    if (national.length <= _maxShortCodeDigits) return null;
    return _nationalOfFull[national] ??
        _national[national.startsWith('0')
            ? national.substring(1)
            : '0$national'];
  }

  /// The first contact any of [phones] belongs to, or null.
  DeviceContact? lookupAny(Iterable<String?> phones) {
    for (final phone in phones) {
      final contact = lookup(phone);
      if (contact != null) return contact;
    }
    return null;
  }

  /// The cache form: number → name, number → photo path, and number →
  /// birthday.
  ({
    Map<String, String> names,
    Map<String, String> photos,
    Map<String, String> birthdays,
  })
  toCache() => (
    names: {for (final e in _byNumber.entries) e.key: e.value.name},
    photos: {
      for (final e in _byNumber.entries)
        if (e.value.photoPath != null) e.key: e.value.photoPath!,
    },
    birthdays: {
      for (final e in _byNumber.entries)
        if (e.value.birthday != null) e.key: e.value.birthday!,
    },
  );

  /// The book [toCache] wrote, read back. With [isComplete] nothing better is
  /// to be had, as the address book cannot be read.
  factory ContactBook.fromCache(
    Map<String, Object?>? names,
    Map<String, Object?>? photos, {
    Map<String, Object?>? birthdays,
    String? defaultCountryCode,
    bool isComplete = false,
  }) {
    final byNumber = <String, DeviceContact>{};
    for (final entry in (names ?? const <String, Object?>{}).entries) {
      final name = entry.value;
      if (name is! String || name.trim().isEmpty) continue;
      final photo = photos?[entry.key];
      final birthday = birthdays?[entry.key];
      byNumber[entry.key] = DeviceContact(
        name: name,
        photoPath: photo is String && photo.isNotEmpty ? photo : null,
        birthday: birthday is String && birthday.isNotEmpty ? birthday : null,
      );
    }
    return ContactBook(
      byNumber,
      defaultCountryCode: defaultCountryCode,
      isComplete: isComplete,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ContactBook &&
      other.defaultCountryCode == defaultCountryCode &&
      const MapEquality<String, DeviceContact>().equals(
        other._byNumber,
        _byNumber,
      );

  @override
  int get hashCode => Object.hash(defaultCountryCode, _byNumber.length);

  /// What [raw] can stand for: numbers with their country, likeliest first,
  /// and the digits as dialled when nothing says which country they are in.
  static ({List<String> full, String? national}) _read(
    String raw,
    String? country,
  ) {
    const nothing = (full: <String>[], national: null);
    // An account id or a sender's name, not a number.
    if (_letter.hasMatch(raw)) return nothing;
    final digits = raw.replaceAll(_nonDigit, '');
    if (digits.length < _minDigits) return nothing;

    if (raw.contains('+') || digits.startsWith('00')) {
      // The zero of `+49 (0)151 …` is only dialled inside the country.
      final written = raw.replaceFirst('(0)', '').replaceAll(_nonDigit, '');
      final number = raw.contains('+') ? written : written.substring(2);
      return (full: [if (_isFull(number)) number], national: null);
    }
    if (digits.length <= _maxShortCodeDigits) {
      return (full: const [], national: digits);
    }
    if (country == null) {
      return (
        full: [
          // Longer than a national number is: the plus was forgotten.
          if (digits.length >= 12 && _isFull(digits)) digits,
        ],
        national: digits,
      );
    }
    if (digits.length >= 12 && _isFull(digits)) {
      return (full: [digits], national: null);
    }
    return (
      full: [
        for (final number in {
          if (digits.startsWith('0') && !_keepZero.contains(country))
            '$country${digits.substring(1)}'
          else
            '$country$digits',
          // Countries that dial something else than a zero in front.
          if (country == '7' && digits.startsWith('8'))
            '7${digits.substring(1)}',
          if (country == '36' && digits.startsWith('06'))
            '36${digits.substring(2)}',
          // Written with the country, plus forgotten.
          if (digits.startsWith(country) && digits.length >= 10) digits,
        })
          if (_isFull(number)) number,
      ],
      national: null,
    );
  }

  /// Countries whose zero belongs to the number.
  static const Set<String> _keepZero = {'39', '378', '225', '241', '242'};

  static final RegExp _letter = RegExp('[A-Za-z]');
  static final RegExp _nonDigit = RegExp('[^0-9]');

  static bool _isFull(String digits) =>
      digits.length >= 7 &&
      digits.length <= 15 &&
      callingCodeIn(digits) != null;

  /// One spelling for numbers that have two: the mobile digit Mexico had until
  /// 2019 and Argentina has, which WhatsApp writes and people leave out, and a
  /// national zero left in behind the country.
  static String _canonical(String full) {
    if (full.length == 13) {
      if (full.startsWith('521')) return '52${full.substring(3)}';
      if (full.startsWith('549')) return '54${full.substring(3)}';
    }
    return full.replaceFirstMapped(_innerZero, (m) => m[1]!);
  }

  static final RegExp _innerZero = RegExp(
    '^(27|31|32|33|41|43|44|46|49|61|90|91)0',
  );

  /// How [full] is dialled inside its own country.
  static Iterable<String> _nationalForms(String full) sync* {
    final number = _canonical(full);
    final code = callingCodeIn(number);
    if (code == null) return;
    final rest = number.substring(code.length);
    // What is left could be a short code, which is somebody else.
    if (rest.length <= _maxShortCodeDigits) return;
    yield rest;
    yield '0$rest';
    // With the country, but without the plus.
    yield number;
    if (code == '7') yield '8$rest';
    if (code == '36') yield '06$rest';
  }
}
