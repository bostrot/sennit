import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_merge/weft_merge.dart' show callingCodeIn;

import '../occasions/occasions.dart' show YearlyDate;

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

/// One row of the address book as it was read.
@immutable
class ContactEntry {
  const ContactEntry({
    required this.name,
    this.photoPath,
    this.numbers = const [],
    this.birthday,
    this.accounts = const [],
  });

  final String name;
  final String? photoPath;
  final List<String> numbers;

  /// See [DeviceContact.birthday].
  final String? birthday;

  /// The accounts other apps filed under this person, as [contactAccount]
  /// writes them.
  final List<String> accounts;
}

/// The key of somebody's account [id] on the network called [network].
String contactAccount(String network, String id) => '$network:$id';

/// The birthday in [raw] as an address book writes it, or null.
///
/// Besides `1990-03-14` and `--03-14` there are rows with a time after the
/// day, without dashes, with slashes and with single digits, depending on the
/// app that wrote them. The day counts as written, whatever the time says:
/// that is the day the contacts app shows. A year nobody can be born in is
/// what some apps write for "no year" (Apple: 1604).
YearlyDate? contactBirthday(String? raw) {
  final match = _writtenDay.firstMatch(raw?.trim() ?? '');
  if (match == null) return null;
  final day = '${match[2]}-${match[3]}';
  final year = int.tryParse(match[1] ?? '');
  return year == null || year < 1800
      ? YearlyDate.parse('--$day')
      : YearlyDate.parse('${match[1]}-$day');
}

final RegExp _writtenDay = RegExp(
  r'^(?:(\d{4})[-/]?|--)(\d{2}|\d(?=[-/]))[-/]?(\d{1,2})(?:[T ].*)?$',
);

/// A birthday the address book has for somebody, and the name it is under.
typedef ContactBirthdayOption = ({String name, YearlyDate date});

/// What the address book says about somebody's birthday.
@immutable
class ContactBirthday {
  const ContactBirthday(this.options, {required this.certain});

  /// Never empty; more than one when contacts disagree.
  final List<ContactBirthdayOption> options;

  /// Whether it is theirs without asking: found by their number or account,
  /// with one answer. Otherwise it is only offered.
  final bool certain;

  /// The birthday, when it is [certain].
  YearlyDate? get date => certain ? options.single.date : null;

  @override
  bool operator ==(Object other) =>
      other is ContactBirthday &&
      other.certain == certain &&
      listEquals(other.options, options);

  @override
  int get hashCode => Object.hash(certain, Object.hashAll(options));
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
  ContactBook._(
    Map<String, List<DeviceContact>> byNumber, {
    this.defaultCountryCode,
    Map<String, List<DeviceContact>> byAccount = const {},
    Map<String, List<DeviceContact>> birthdaysByName = const {},
  }) : _byNumber = Map.unmodifiable(byNumber),
       _byAccount = Map.unmodifiable(byAccount),
       _birthdaysByName = Map.unmodifiable(birthdaysByName) {
    final ambiguous = <String>{};
    final fullOf = <String, String>{};
    for (final MapEntry(key: number, value: contacts) in byNumber.entries) {
      final read = _read(number, defaultCountryCode);
      for (final full in read.full) {
        // The first contact to claim a number keeps it, so a shared office
        // line does not flip between two names from one read to the next.
        final canonical = _canonical(full);
        _addAll(_full, canonical, contacts);
        for (final national in _nationalForms(full)) {
          final other = _nationalOfFull[national];
          // The same national number in two countries is two people.
          if (other != null &&
              fullOf[national] != canonical &&
              other.first != contacts.first) {
            ambiguous.add(national);
          }
          fullOf.putIfAbsent(national, () => canonical);
          _addAll(_nationalOfFull, national, contacts);
        }
      }
      if (read.national case final national?) {
        _addAll(_national, national, contacts);
      }
    }
    ambiguous.forEach(_nationalOfFull.remove);
  }

  /// No contacts: what the inbox uses while the preference is off.
  static final ContactBook empty = ContactBook._(const {});

  /// Builds the book from the rows a contacts provider hands over, reading
  /// each number against [defaultCountryCode].
  factory ContactBook.fromEntries(
    Iterable<ContactEntry> entries, {
    String? defaultCountryCode,
  }) {
    final byNumber = <String, List<DeviceContact>>{};
    final byAccount = <String, List<DeviceContact>>{};
    final birthdaysByName = <String, List<DeviceContact>>{};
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
          _addAll(byNumber, '+$full', [contact]);
        }
        if (read.national case final national?) {
          _addAll(byNumber, national, [contact]);
        }
      }
      for (final account in entry.accounts) {
        _addAll(byAccount, account, [contact]);
      }
      if (contact.birthday != null) {
        _addAll(birthdaysByName, _words(name).join(' '), [contact]);
      }
    }
    return ContactBook._(
      byNumber,
      defaultCountryCode: defaultCountryCode,
      byAccount: byAccount,
      birthdaysByName: birthdaysByName,
    );
  }

  static void _addAll(
    Map<String, List<DeviceContact>> map,
    String key,
    List<DeviceContact> contacts,
  ) {
    final list = map[key] ??= [];
    for (final contact in contacts) {
      if (!list.contains(contact)) list.add(contact);
    }
  }

  /// Country calling code national numbers are read against, if known.
  final String? defaultCountryCode;

  /// Everybody who has a number, in the order they were read.
  final Map<String, List<DeviceContact>> _byNumber;

  /// By [contactAccount].
  final Map<String, List<DeviceContact>> _byAccount;

  /// Everybody with a birthday, by the words of their name.
  final Map<String, List<DeviceContact>> _birthdaysByName;

  /// By number with its country, without the plus.
  final Map<String, List<DeviceContact>> _full = {};

  /// By number as dialled inside a country nobody named.
  final Map<String, List<DeviceContact>> _national = {};

  /// The numbers in [_full] as they would be dialled inside their country.
  final Map<String, List<DeviceContact>> _nationalOfFull = {};

  /// Fewest digits worth filing: a short code.
  static const int _minDigits = 3;

  /// Most digits a short code has; see `kShortCodeMaxDigits`.
  static const int _maxShortCodeDigits = 6;

  bool get isEmpty =>
      _byNumber.isEmpty && _byAccount.isEmpty && _birthdaysByName.isEmpty;

  /// Whether there is any birthday to find.
  bool get hasBirthdays => _birthdaysByName.isNotEmpty;

  /// The contact [phone] belongs to, or null.
  DeviceContact? lookup(String? phone) => _lookupAll(phone).firstOrNull;

  /// Everybody [phone] belongs to, likeliest first, some more than once.
  Iterable<DeviceContact> _lookupAll(String? phone) sync* {
    if (phone == null || _byNumber.isEmpty) return;
    final (:full, :national) = _read(phone, defaultCountryCode);
    for (final number in full) {
      yield* _full[_canonical(number)] ?? const [];
    }
    for (final number in full) {
      for (final form in _nationalForms(number)) {
        yield* _national[form] ?? const [];
      }
    }
    if (national == null) return;
    yield* _national[national] ?? const [];
    if (national.length <= _maxShortCodeDigits) return;
    yield* _nationalOfFull[national] ??
        _national[national.startsWith('0')
            ? national.substring(1)
            : '0$national'] ??
        const [];
  }

  /// The first contact any of [phones] belongs to, or null.
  DeviceContact? lookupAny(Iterable<String?> phones) {
    for (final phone in phones) {
      final contact = lookup(phone);
      if (contact != null) return contact;
    }
    return null;
  }

  /// What the book says about the birthday of the person with [phones] and
  /// [accounts] (see [contactAccount]), or null.
  ///
  /// A number or an account says who somebody is; a name does not, so what is
  /// only found under [name] is never [ContactBirthday.certain]. Neither is a
  /// number two people share, when only one of them has a birthday.
  ContactBirthday? birthdayOf({
    Iterable<String?> phones = const [],
    Iterable<String> accounts = const [],
    String? name,
  }) {
    if (!hasBirthdays) return null;
    final known = {
      for (final phone in phones) ..._lookupAll(phone),
      for (final account in accounts) ...?_byAccount[account],
    };
    if (_birthdayAmong(known) case final found?) return found;
    final namesakes = {
      for (final called in {...known.map((c) => c.name), ?name})
        ...?_birthdaysByName[_words(called).join(' ')],
    };
    final offered = _birthdayAmong(namesakes);
    return offered == null
        ? null
        : ContactBirthday(offered.options, certain: false);
  }

  static ContactBirthday? _birthdayAmong(Iterable<DeviceContact> contacts) {
    final all = <ContactBirthdayOption>[];
    for (final contact in contacts) {
      final date = YearlyDate.parse(contact.birthday);
      if (date == null || all.any((o) => o.date == date)) continue;
      all.add((name: contact.name, date: date));
    }
    // The same day without its year says nothing else.
    final options = [
      for (final option in all)
        if (option.date.year != null ||
            !all.any(
              (o) =>
                  o.date.year != null && o.date.withYear(null) == option.date,
            ))
          option,
    ];
    if (options.isEmpty) return null;
    return ContactBirthday(
      options,
      certain:
          options.length == 1 &&
          contacts.every(
            (c) =>
                c.birthday != null || _mayBeSame(c.name, options.single.name),
          ),
    );
  }

  /// Whether two contacts look like one person entered twice: "Mia" and "Mia
  /// Sample", not "Mia Sample" and "Ben Sample".
  static bool _mayBeSame(String a, String b) {
    final (one, other) = (_words(a).toSet(), _words(b).toSet());
    return one.containsAll(other) || other.containsAll(one);
  }

  static List<String> _words(String name) => [
    for (final word in name.toLowerCase().split(_space))
      if (word.isNotEmpty) word,
  ];

  static final RegExp _space = RegExp(r'\s+');

  /// The cache form: number → name, number → photo path, and number →
  /// birthday, where the number leaves no doubt about it.
  ({
    Map<String, String> names,
    Map<String, String> photos,
    Map<String, String> birthdays,
  })
  toCache() => (
    names: {for (final e in _byNumber.entries) e.key: e.value.first.name},
    photos: {
      for (final e in _byNumber.entries) e.key: ?e.value.first.photoPath,
    },
    birthdays: {
      for (final e in _byNumber.entries)
        e.key: ?_birthdayAmong(e.value)?.date?.encode(),
    },
  );

  /// The book [toCache] wrote, read back.
  factory ContactBook.fromCache(
    Map<String, Object?>? names,
    Map<String, Object?>? photos, {
    Map<String, Object?>? birthdays,
    String? defaultCountryCode,
  }) {
    final byNumber = <String, List<DeviceContact>>{};
    final birthdaysByName = <String, List<DeviceContact>>{};
    for (final entry in (names ?? const <String, Object?>{}).entries) {
      final name = entry.value;
      if (name is! String || name.trim().isEmpty) continue;
      final photo = photos?[entry.key];
      final birthday = birthdays?[entry.key];
      final contact = DeviceContact(
        name: name,
        photoPath: photo is String && photo.isNotEmpty ? photo : null,
        birthday: birthday is String && birthday.isNotEmpty ? birthday : null,
      );
      byNumber[entry.key] = [contact];
      if (contact.birthday != null) {
        _addAll(birthdaysByName, _words(name).join(' '), [contact]);
      }
    }
    return ContactBook._(
      byNumber,
      defaultCountryCode: defaultCountryCode,
      birthdaysByName: birthdaysByName,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContactBook &&
          other.defaultCountryCode == defaultCountryCode &&
          _same.equals(other._byNumber, _byNumber) &&
          _same.equals(other._byAccount, _byAccount) &&
          _same.equals(other._birthdaysByName, _birthdaysByName);

  static const _same = MapEquality<String, List<DeviceContact>>(
    values: ListEquality<DeviceContact>(),
  );

  @override
  int get hashCode => Object.hash(
    defaultCountryCode,
    _byNumber.length,
    _byAccount.length,
    _birthdaysByName.length,
  );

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
