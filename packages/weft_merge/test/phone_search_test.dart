import 'package:test/test.dart';
import 'package:weft_merge/weft_merge.dart';

void main() {
  bool finds(
    String query,
    String number, {
    List<String> regions = const ['49'],
  }) => PhoneIndex({
    'chat': [KnownPhone.parse(number, regions: regions)!],
  }, regions: regions).search(query).containsKey('chat');

  group('one number, however it is written', () {
    const written = [
      '+4915112345678',
      '+49 151 12345678',
      '+49 (0)151 1234-5678',
      '+49 0151 12345678',
      '0049 151 12345678',
      '0049 (0) 151 12345678',
      '4915112345678',
      '0151 12345678',
      '(0151) 1234/5678',
      '0151–1234 5678',
      '151 12345678',
      '\u202a+49 151 12345678\u202c',
      '٠١٥١ ١٢٣٤٥٦٧٨',
      '०१५१ १२३४५६७८',
      '+49 151 123',
      '0151 123',
      '345678',
      '5678',
    ];
    for (final query in written) {
      test('finds the number by "$query"', () {
        expect(finds(query, '+4915112345678'), isTrue);
      });
    }

    test('and finds it when it is known in the national form', () {
      expect(finds('+49 151 12345678', '0151 12345678'), isTrue);
      expect(finds('0151 1234', '0151 12345678'), isTrue);
      expect(
        finds('+49 151 12345678', '0151 12345678', regions: const []),
        isTrue,
      );
    });
  });

  group('the national form', () {
    test('is read in the region of the user', () {
      const index = ['+4915112345678', '+4415112345678'];
      final phones = PhoneIndex(
        {
          for (final number in index)
            number: [KnownPhone.international(number)],
        },
        regions: const ['49'],
      );
      expect(phones.search('0151 12345678').keys, ['+4915112345678']);
      expect(phones.search('0151 123').keys, ['+4915112345678']);
    });

    test('of another country is found once it is complete', () {
      expect(finds('0664 1234567', '+436641234567'), isTrue);
      expect(finds('0664 12', '+436641234567'), isFalse);
    });

    test('without a region is found once it is complete', () {
      expect(
        finds('0151 12345678', '+4915112345678', regions: const []),
        isTrue,
      );
    });

    test('of countries without a trunk zero', () {
      expect(finds('(415) 555-01', '+14155550123', regions: ['1']), isTrue);
      expect(finds('011 49 151 123', '+4915112345678', regions: ['1']), isTrue);
      expect(finds('06 1234 56', '+390612345678', regions: ['39']), isTrue);
      expect(finds('8 912 345', '+79123456789', regions: ['7']), isTrue);
      expect(finds('06 20 123', '+36201234567', regions: ['36']), isTrue);
    });
  });

  test('another country is another number', () {
    expect(finds('+43 151 12345678', '+4915112345678'), isFalse);
    expect(finds('+1 151 12345678', '+4915112345678'), isFalse);
  });

  test('a digit some countries put behind the code is no obstacle', () {
    expect(finds('+52 55 1234 5678', '+5215512345678'), isTrue);
  });

  group('is not a phone number:', () {
    for (final text in [
      '',
      '+',
      '+49',
      '015',
      '123',
      '2025',
      '24.12.',
      '24.12.2025',
      '12/2025',
      '2025-12-24',
      '14:30',
      'AB-12345',
      'Anna 0151',
      '123456789012345678901',
    ]) {
      test('"$text"', () {
        expect(PhoneQuery.parse(text, regions: ['49']), isNull);
      });
    }
  });

  test('a few digits have to begin or end the number', () {
    expect(finds('1234', '+4915112345678'), isFalse);
    expect(finds('1511', '+4915112345678'), isTrue);
    expect(finds('5678', '+4915112345678'), isTrue);
  });

  test('a chat with two matching numbers is found once', () {
    final index = PhoneIndex(
      {
        'anna': [
          KnownPhone.international('+4915112345678'),
          KnownPhone.international('+4915112345679'),
        ],
      },
      regions: const ['49'],
    );
    expect(index.search('0151 1234').keys, ['anna']);
    expect(index.search('0151 12345679')['anna']!.label, '+4915112345679');
  });

  test('looksLikePhoneNumber starts with the first digit', () {
    expect(looksLikePhoneNumber('0'), isTrue);
    expect(looksLikePhoneNumber('+49 1'), isTrue);
    expect(looksLikePhoneNumber('24.12.2025'), isFalse);
    expect(looksLikePhoneNumber('call 0151'), isFalse);
    expect(looksLikePhoneNumber(''), isFalse);
  });

  test('containsPhoneNumber finds one inside other words', () {
    for (final text in [
      '0151 2345678',
      'call 0151',
      'call 0151 2345678 tomorrow',
      'Mia +49 151 2345678',
      'Mia (0151) 234-5678',
      'Mia +1 (415) 555-0123',
      'number 4155550123',
      'رقم ٠١٥١٢٣٤٥٦٧٨',
      'नंबर ०१५१२३४५',
      'Mia\u202a+49\u202c151 2345678',
    ]) {
      expect(containsPhoneNumber(text), isTrue, reason: text);
    }
    for (final text in [
      '',
      'cabin in the mountains',
      'dinner 24.12.2025',
      'dinner on 2025-12-24',
      'holiday 2026',
      'hotel 10115 Berlin',
      'train at 09:30',
      'the 1200 euro bill',
    ]) {
      expect(containsPhoneNumber(text), isFalse, reason: text);
    }
  });

  test('calling codes', () {
    expect(callingCodeOf('de'), '49');
    expect(callingCodeOf('CA'), '1');
    expect(callingCodeOf(null), isNull);
    expect(callingCodeIn('4915112345678'), '49');
    expect(callingCodeIn('14155550123'), '1');
    expect(callingCodeIn('358401234567'), '358');
    expect(callingCodeIn('999'), isNull);
  });
}
