import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/contacts/contact_book.dart';

/// Address-book numbers as people really store them, against the forms the
/// SMS provider and the bridges hand over.
void main() {
  ContactBook book({String? defaultCountryCode}) => ContactBook.fromEntries([
    // Saved in national format with spaces, the way it was typed.
    ContactEntry(
      name: 'Anna',
      photoPath: '/p/anna.jpg',
      numbers: ['0151 1234 5678'],
      birthday: '--03-14',
    ),
    // Saved internationally with dashes and brackets.
    ContactEntry(
      name: 'Ben',
      photoPath: null,
      numbers: ['+49 (30) 1234-5678'],
      birthday: null,
    ),
    // Saved with the 00 international prefix.
    ContactEntry(
      name: 'Chloé',
      photoPath: null,
      numbers: ['0044 20 7946 0958'],
      birthday: null,
    ),
    // A short code the user named.
    ContactEntry(
      name: 'Bank',
      photoPath: null,
      numbers: ['22020'],
      birthday: null,
    ),
    // A contact with no name is not a name.
    ContactEntry(
      name: '  ',
      photoPath: null,
      numbers: ['+33 6 12 34 56 78'],
      birthday: null,
    ),
  ], defaultCountryCode: defaultCountryCode);

  test('E.164 from the provider matches a national-format contact', () {
    final contact = book().lookup('+4915112345678');
    expect(contact?.name, 'Anna');
    expect(contact?.photoUrl, 'file:///p/anna.jpg');
  });

  test('a national number matches with or without a known region', () {
    expect(book().lookup('01511 2345678')?.name, 'Anna');
    expect(book(defaultCountryCode: '49').lookup('015112345678')?.name, 'Anna');
  });

  test('a bridge id without the plus matches', () {
    expect(book().lookup('493012345678')?.name, 'Ben');
  });

  test('the national form matches an international contact', () {
    expect(book(defaultCountryCode: '49').lookup('030 12345678')?.name, 'Ben');
    // No region: the whole number inside the country is the same.
    expect(book().lookup('030 12345678')?.name, 'Ben');
  });

  test('00-prefixed and +-prefixed are the same number', () {
    expect(book().lookup('+44 20 7946 0958')?.name, 'Chloé');
  });

  test('short codes match exactly and never by suffix', () {
    expect(book(defaultCountryCode: '49').lookup('22020')?.name, 'Bank');
    expect(book().lookup('2020'), isNull);
    expect(book().lookup('122020'), isNull);
  });

  test('a different number is not a match', () {
    expect(book().lookup('+4915112345679'), isNull);
    expect(book().lookup('+33612345678'), isNull);
    expect(book().lookup(null), isNull);
    expect(book().lookup('Vodafone'), isNull);
  });

  test('the end of a number is not the number', () {
    // A hidden WhatsApp id, bare and as the bridge writes it, and a number of
    // another country, all ending like Ben's or Anna's.
    for (final id in [
      '184320112345678',
      '+184320112345678',
      'lid-184320112345678',
      '@whatsapp_lid-184320112345678:example.org',
      '+16112345678',
      '+4316112345678',
    ]) {
      expect(book().lookup(id), isNull, reason: id);
      expect(book(defaultCountryCode: '49').lookup(id), isNull, reason: id);
    }
  });

  test('a known country is the only one national numbers are read in', () {
    expect(book(defaultCountryCode: '49').lookup('+4315112345678'), isNull);
    expect(
      book(defaultCountryCode: '49').lookup('+4915112345678')?.name,
      'Anna',
    );
  });

  test('one national number in two countries names nobody', () {
    final two = ContactBook.fromEntries([
      ContactEntry(
        name: 'Ada',
        photoPath: null,
        numbers: ['+4915112345678'],
        birthday: null,
      ),
      ContactEntry(
        name: 'Bo',
        photoPath: null,
        numbers: ['+4315112345678'],
        birthday: null,
      ),
    ]);
    expect(two.lookup('0151 12345678'), isNull);
    expect(two.lookup('+4315112345678')?.name, 'Bo');
  });

  test('the ways countries write one number', () {
    String? found(String saved, String asked, {String? country}) =>
        ContactBook.fromEntries([
          ContactEntry(
            name: 'Ada',
            photoPath: null,
            numbers: [saved],
            birthday: null,
          ),
        ], defaultCountryCode: country).lookup(asked)?.name;

    for (final (saved, asked, country) in [
      ('+49 (0)151 12345678', '+4915112345678', '49'),
      ('+49 0151 12345678', '+4915112345678', '49'),
      ('4915112345678', '+4915112345678', '49'),
      ('49301234567', '+49301234567', '49'),
      ('(202) 555-0123', '+12025550123', '1'),
      ('1 202 555 0123', '+12025550123', '1'),
      ('138 1234 5678', '+8613812345678', '86'),
      ('8 912 345-67-89', '+79123456789', '7'),
      ('06 1234 5678', '+390612345678', '39'),
      ('06 20 123 4567', '+36201234567', '36'),
      // WhatsApp writes a digit here that is not dialled.
      ('+52 55 1234 5678', '+5215512345678', '52'),
      ('+54 11 1234-5678', '+5491112345678', '54'),
    ]) {
      expect(found(saved, asked), 'Ada', reason: saved);
      expect(found(saved, asked, country: country), 'Ada', reason: saved);
    }
  });

  test('a cache of an older version, without the plus, still works', () {
    final old = ContactBook.fromCache(const {
      '4930151555123': 'Ada',
      '030151555123': 'Ada',
    }, const {});
    expect(old.lookup('+4930151555123')?.name, 'Ada');
    expect(old.lookup('+184320151555123'), isNull);
  });

  test('the cache round-trips', () {
    final original = book(defaultCountryCode: '49');
    final cache = original.toCache();
    final restored = ContactBook.fromCache(
      cache.names,
      cache.photos,
      defaultCountryCode: '49',
    );
    expect(restored.namesLike(original), isTrue);
    expect(restored.lookup('+4915112345678')?.photoPath, '/p/anna.jpg');
    expect(original.lookup('+4915112345678')?.birthday, '--03-14');
    expect(restored.lookup('+4915112345678')?.birthday, isNull);
  });

  test('the first contact keeps a shared number', () {
    final shared = ContactBook.fromEntries([
      ContactEntry(
        name: 'Office',
        photoPath: null,
        numbers: ['+49 30 1234 5678'],
        birthday: null,
      ),
      ContactEntry(
        name: 'Reception',
        photoPath: null,
        numbers: ['030 12345678'],
        birthday: null,
      ),
    ], defaultCountryCode: '49');
    expect(shared.lookup('+493012345678')?.name, 'Office');
  });
}
