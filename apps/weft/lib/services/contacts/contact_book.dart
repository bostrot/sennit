import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:unorm_dart/unorm_dart.dart' show nfc;
import 'package:weft_merge/weft_merge.dart' show callingCodeIn;

import '../occasions/occasions.dart' show YearlyDate;

/// One address-book person as the inbox needs them: a name and maybe a face.
@immutable
class DeviceContact {
  const DeviceContact({
    required this.name,
    this.photoPath,
    this.birthday,
    this.id,
  });

  final String name;

  /// What this device's address book knows them by; null when read from the
  /// cache, which does not keep it.
  final String? id;

  /// Says which contact this is, for as long as it is that person: not after
  /// it was renamed, nor when another one got its [id].
  String? get key => id == null ? null : '$id\n$name';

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
      other.birthday == birthday &&
      other.id == id;

  @override
  int get hashCode => Object.hash(name, photoPath, birthday, id);
}

/// One row of the address book as it was read.
@immutable
class ContactEntry {
  const ContactEntry({
    required this.name,
    this.id,
    this.photoPath,
    this.numbers = const [],
    this.birthday,
    this.accounts = const [],
  });

  final String name;

  /// See [DeviceContact.id]. Without one the name has to do.
  final String? id;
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

/// A birthday the address book has for somebody, the name it is under and
/// which contact that is ([DeviceContact.key]).
typedef ContactBirthdayOption = ({
  String name,
  YearlyDate date,
  String contact,
});

/// Whom a conversation is with: the contacts ([DeviceContact.key]) that are
/// this one person, the names of those and of the conversation
/// ([ContactBook.nameKey]), and the numbers, written so that they compare.
///
/// The candidates are those contacts and, where one number or account belongs
/// to several people, all of theirs: then there are no contacts.
typedef ContactIdentity = ({
  Set<String> contacts,
  Set<String> candidates,
  Set<String> names,
  Set<String> numbers,
});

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
    this.isComplete = false,
    Map<String, List<DeviceContact>> byAccount = const {},
    Map<String, List<DeviceContact>> birthdaysByName = const {},
  }) : _byNumber = Map.unmodifiable(byNumber),
       _byAccount = Map.unmodifiable(byAccount),
       _birthdaysByName = Map.unmodifiable(birthdaysByName) {
    final ambiguous = <String>{};
    final fullOf = <String, String>{};
    for (final MapEntry(key: number, value: contacts) in byNumber.entries) {
      final read = _read(number, defaultCountryCode);
      for (final contact in contacts) {
        if (contact.key case final key?) {
          (_numbersOf[key] ??= {}).addAll(_spelled(number));
        }
      }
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
              !_looksSame(other.first, contacts.first)) {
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
        id: entry.id ?? 'name:$name',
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
      isComplete: true,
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

  /// Whether this says all there is to know: read from the device, and not the
  /// stored copy, which has lost which numbers are one entry's.
  final bool isComplete;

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

  /// All numbers of a contact, by [DeviceContact.key].
  final Map<String, Set<String>> _numbersOf = {};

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
  DeviceContact? lookup(String? phone) => _lookupAll(phone).firstOrNull?.$1;

  /// Everybody [phone] belongs to, likeliest first, some more than once, and
  /// whether that is sure. It is not where only one of the two numbers says
  /// its country and nobody named the other's: the same digits are somebody
  /// else in the next country.
  Iterable<(DeviceContact, bool sure)> _lookupAll(String? phone) sync* {
    Iterable<(DeviceContact, bool)> all(
      List<DeviceContact>? contacts, {
      bool sure = true,
    }) => [for (final contact in contacts ?? const []) (contact, sure)];

    if (phone == null || _byNumber.isEmpty) return;
    final (:full, :national) = _read(phone, defaultCountryCode);
    for (final number in full) {
      yield* all(_full[_canonical(number)]);
    }
    for (final number in full) {
      for (final form in _nationalForms(number)) {
        yield* all(_national[form], sure: false);
      }
    }
    if (national == null) return;
    yield* all(_national[national]);
    if (national.length <= _maxShortCodeDigits) return;
    yield* all(
      _nationalOfFull[national] ??
          _national[national.startsWith('0')
              ? national.substring(1)
              : '0$national'],
      sure: false,
    );
  }

  /// Everybody any of [phones] or [accounts] belongs to: for sure, and
  /// perhaps. Somebody perhaps meant who is called the same as somebody meant
  /// for sure is the same person, entered twice.
  ({Set<DeviceContact> sure, Set<DeviceContact> perhaps}) _known(
    Iterable<String?> phones,
    Iterable<String> accounts,
  ) {
    final sure = <DeviceContact>{};
    final perhaps = <DeviceContact>{};
    for (final phone in phones) {
      for (final (contact, isSure) in _lookupAll(phone)) {
        (isSure ? sure : perhaps).add(contact);
      }
    }
    for (final account in accounts) {
      sure.addAll(_byAccount[account] ?? const []);
    }
    perhaps.removeAll(sure);
    final again = [
      for (final contact in perhaps)
        if (sure.any((c) => _sameName(c.name, contact.name))) contact,
    ];
    return (sure: sure..addAll(again), perhaps: perhaps..removeAll(again));
  }

  /// Whom a conversation with [phones], [accounts] and [name] is with, if
  /// their birthday is [birthday]; see [_contactsOf]. A contact found without
  /// a number lends its own, if it has only one.
  ContactIdentity whoIs({
    Iterable<String?> phones = const [],
    Iterable<String> accounts = const [],
    String? name,
    YearlyDate? birthday,
  }) {
    final contacts = _contactsOf(
      phones: phones,
      accounts: accounts,
      name: name,
      birthday: birthday,
    );
    final (:sure, :perhaps) = _known(phones, accounts);
    final numbers = {for (final phone in phones) ..._spelled(phone)};
    if (numbers.isEmpty) {
      for (final contact in contacts) {
        final own = _numbersOf[contact.key] ?? const <String>{};
        // The same number may be there with its country and without.
        final foreign = {
          for (final number in own)
            if (number.startsWith('+')) ..._nationalForms(number.substring(1)),
        };
        final distinct = own.where((number) => !foreign.contains(number));
        if (distinct.length == 1) numbers.add(distinct.single);
      }
    }
    return (
      contacts: {for (final contact in contacts) ?contact.key},
      candidates: {
        // Also who it only may be with: a chat with somebody else on the same
        // card is then not taken for the only one.
        for (final contact in contacts.followedBy(sure).followedBy(perhaps))
          ?contact.key,
      },
      names: {
        for (final called in {?name, ...contacts.map((c) => c.name)})
          ?nameKey(called),
      },
      numbers: numbers,
    );
  }

  /// [name] so that two spellings of it compare: "Sample, Mia" is "mia
  /// sample". Null for none.
  static String? nameKey(String name) {
    final words = _words(name).toSet().toList()..sort();
    return words.isEmpty ? null : words.join(' ');
  }

  /// [phone] with a plus where its country is known, else as dialled.
  Iterable<String> _spelled(String? phone) {
    if (phone == null) return const [];
    final read = _read(phone, defaultCountryCode);
    return [
      for (final full in read.full) '+${_canonical(full)}',
      if (read.full.isEmpty) ?read.national,
    ];
  }

  /// Which contacts are the person with [phones] and
  /// [accounts]: one, or the same one entered twice. Empty when nobody is, or
  /// when it could be several people.
  ///
  /// Without a sure number, a contact that fits by its name or perhaps by its
  /// number is meant when it also has the [birthday] the person has.
  Set<DeviceContact> _contactsOf({
    Iterable<String?> phones = const [],
    Iterable<String> accounts = const [],
    String? name,
    YearlyDate? birthday,
  }) {
    final (:sure, :perhaps) = _known(phones, accounts);
    if (sure.isNotEmpty) {
      final first = sure.first;
      return sure
              .followedBy(perhaps)
              .every((c) => c.id == first.id || _sameName(c.name, first.name))
          ? sure
          : const {};
    }
    if (birthday == null) return const {};
    final day = birthday.withYear(null);
    final fitting = {
      for (final contact in [
        ...perhaps,
        if (name != null) ...?_birthdaysByName[_words(name).join(' ')],
      ])
        if (YearlyDate.parse(contact.birthday)?.withYear(null) == day) contact,
    };
    return {for (final contact in fitting) contact.key}.length == 1
        ? fitting
        : const {};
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
  /// number two people share or, with a country nobody named, may share,
  /// unless both have the same birthday, nor one that fits only if it is in
  /// the right country.
  ContactBirthday? birthdayOf({
    Iterable<String?> phones = const [],
    Iterable<String> accounts = const [],
    String? name,
  }) {
    if (!hasBirthdays) return null;
    final (:sure, :perhaps) = _known(phones, accounts);
    if (sure.isNotEmpty) {
      if (_birthdayAmong({...sure, ...perhaps}) case final found?) return found;
    }
    final namesakes = {
      if (sure.isEmpty) ...perhaps,
      for (final called in {...sure.map((c) => c.name), ?name})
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
      all.add((
        name: contact.name,
        date: date,
        contact: contact.key ?? contact.name,
      ));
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
            (c) => c.birthday != null || _sameName(c.name, options.single.name),
          ),
    );
  }

  /// Whether two contacts with one number are one person entered twice: "Mia
  /// Sample" and "Sample, Mia". Not "Sample" and "Mia Sample", which is a
  /// family's line and one of the family.
  static bool _sameName(String a, String b) =>
      setEquals(_words(a).toSet(), _words(b).toSet());

  static bool _looksSame(DeviceContact a, DeviceContact b) =>
      a.name == b.name && a.photoPath == b.photoPath;

  static List<String> _words(String name) => [
    // One form for letters that can be stored whole or as letter and accent.
    for (final word in nfc(name.toLowerCase()).split(_space))
      if (word.isNotEmpty) word,
  ];

  static final RegExp _space = RegExp(r'[\s,]+');

  /// The cache form: number → name and number → photo path. No birthdays:
  /// those are used only while the address book may be read.
  ({Map<String, String> names, Map<String, String> photos}) toCache() => (
    names: {for (final e in _byNumber.entries) e.key: e.value.first.name},
    photos: {
      for (final e in _byNumber.entries) e.key: ?e.value.first.photoPath,
    },
  );

  /// The book [toCache] wrote, read back. With [isComplete] nothing better is
  /// to be had, as the address book cannot be read.
  factory ContactBook.fromCache(
    Map<String, Object?>? names,
    Map<String, Object?>? photos, {
    String? defaultCountryCode,
    bool isComplete = false,
  }) {
    final byNumber = <String, List<DeviceContact>>{};
    for (final entry in (names ?? const <String, Object?>{}).entries) {
      final name = entry.value;
      if (name is! String || name.trim().isEmpty) continue;
      final photo = photos?[entry.key];
      byNumber[entry.key] = [
        DeviceContact(
          name: name,
          photoPath: photo is String && photo.isNotEmpty ? photo : null,
        ),
      ];
    }
    return ContactBook._(
      byNumber,
      defaultCountryCode: defaultCountryCode,
      isComplete: isComplete,
    );
  }

  /// Whether [other] names and pictures every number the same: then nothing
  /// that is shown changes, whatever else it knows about people.
  bool namesLike(ContactBook other) {
    if (identical(this, other)) return true;
    if (other.defaultCountryCode != defaultCountryCode ||
        other._byNumber.length != _byNumber.length) {
      return false;
    }
    for (final MapEntry(:key, value: contacts) in _byNumber.entries) {
      final others = other._byNumber[key];
      if (others == null || !_looksSame(others.first, contacts.first)) {
        return false;
      }
    }
    return true;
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
    // Somebody behind a company's line, whose number is not theirs.
    if (raw.contains(_pause)) return nothing;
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

  /// Whether [number], as somebody wrote it, goes on after the line it calls:
  /// with a pause, or with a word or a sign and an extension.
  static bool hasExtension(String number) => _extension.hasMatch(number);

  static final RegExp _extension = RegExp(
    r'[,;#]|\p{Nd}\P{Nd}*\p{L}\P{Nd}*\p{Nd}',
    unicode: true,
  );
  static final RegExp _pause = RegExp('[,;]');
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
