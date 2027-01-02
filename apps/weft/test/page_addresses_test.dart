import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/web/page_addresses.dart';

/// What a browser keeps of its pairings when a phone gets a new address. Two
/// [PageAddresses] over one storage are two tabs.
void main() {
  final a = '/${'a' * 22}/';
  final b = '/${'b' * 22}/';
  final c = '/${'c' * 22}/';
  late _Storage storage;
  late PageAddresses tab;
  late PageAddresses other;

  setUp(() {
    storage = _Storage();
    tab = PageAddresses(storage)
      ..pair(a, 'phone')
      ..keepBrowser(a, 'seed');
    other = PageAddresses(storage);
  });

  bool move(PageAddresses tab, String from, String to) =>
      tab.move(from: from, to: to, phone: 'phone', seed: 'seed');

  test('the pairing is copied, and the old one goes once the new works', () {
    expect(tab.from(a), [a]);
    expect(move(tab, a, b), isTrue);
    expect(tab.phoneAt(b), 'phone');
    expect(tab.browserAt(b), 'seed');
    // Until it worked, both are there: the new one first.
    expect(tab.from(a), [b, a]);

    tab.settle(b);
    expect(tab.phoneAt(a), isNull);
    expect(tab.browserAt(a), isNull);
    expect(tab.from(b), [b]);
    // Opened at the old address later.
    expect(other.from(a), [b]);
  });

  test('several tabs, each told on its own, end with one pairing', () {
    expect(move(tab, a, b), isTrue);
    tab.settle(b);
    // The other one is still connected at the old address.
    expect(move(other, a, b), isTrue);
    other.settle(b);
    expect(tab.phoneAt(b), 'phone');
    expect(tab.browserAt(b), 'seed');
    expect(storage.pairings, [b]);
  });

  test('a second new address before the first was reached', () {
    expect(move(tab, a, b), isTrue);
    expect(move(tab, a, c), isTrue);
    expect(tab.from(a).first, c);
    expect(tab.from(b).first, c);
    tab.settle(c);
    expect(storage.pairings, [c]);
    expect(other.from(a), [c]);
    expect(other.from(b), [c]);
  });

  test('a second new address after the first', () {
    move(tab, a, b);
    tab.settle(b);
    expect(move(tab, b, c), isTrue);
    expect(other.from(a), [c, b]);
    tab.settle(c);
    expect(storage.pairings, [c]);
    expect(other.from(a), [c]);
  });

  test('only another phone address on the same website is taken', () {
    final before = {...storage.values};
    for (final to in [
      a,
      '/',
      '',
      'https://example.org$b',
      '//example.org$b',
      '/${'b' * 21}/',
      '/${'b' * 22}',
      '$b../x',
      '$b#p=x',
      '$b\n',
      '/../x/',
      '/${'b' * 21}./',
    ]) {
      expect(move(tab, a, to), isFalse, reason: to);
    }
    // A page on the home network stays where it is.
    expect(move(tab, '/', b), isFalse);
    expect(storage.values, before);
  });

  test('a pairing with another phone is not touched', () {
    tab
      ..pair(b, 'another phone')
      ..keepBrowser(b, 'another seed');
    final before = {...storage.values};
    expect(move(tab, a, b), isFalse);
    expect(storage.values, before);
  });

  test('a full storage leaves the old pairing', () {
    storage.isFull = true;
    expect(move(tab, a, b), isFalse);
    expect(tab.from(a), [a]);
  });

  test('a new QR code at an address counts more than where it went', () {
    move(tab, a, b);
    tab
      ..settle(b)
      ..pair(a, 'phone');
    expect(tab.from(a), [a]);
  });

  test('a circle ends', () {
    move(tab, a, b);
    move(tab, b, a);
    expect(tab.from(a), [b, a]);
  });

  test('unpaired while it is about to move: nothing is left', () {
    expect(move(tab, a, b), isTrue);
    tab.forget(a);
    expect(tab.phoneAt(b), isNull);
    expect(tab.browserAt(b), isNull);
    expect(storage.values, isEmpty);
  });

  test('unpaired at the new address: nothing is left at the old', () {
    expect(move(tab, a, b), isTrue);
    other.forget(b);
    expect(storage.values, isEmpty);
  });

  test('a tab that is still open does not bring the pairing back', () {
    expect(move(tab, a, b), isTrue);
    tab.forget(a);
    // The phone names the address again, and then the next one.
    expect(move(other, a, b), isFalse);
    expect(move(other, a, c), isFalse);
    expect(storage.values, isEmpty);
  });

  test('unpaired after an address ended at once: nothing is left there', () {
    // Paired at the new one with a QR code: nothing links the two.
    tab
      ..pair(b, 'phone')
      ..keepBrowser(b, 'new seed')
      ..forget(b);
    expect(storage.values, isEmpty);
  });

  group('unpaired in a tab still at the old address, after another moved', () {
    setUp(() {
      expect(move(tab, a, b), isTrue);
      tab.settle(b);
    });

    test('told of the new address', () {
      expect(move(other, a, b), isTrue);
      other.forget(a);
      expect(storage.values, isEmpty);
    });

    test('not told yet', () {
      other.forget(a);
      expect(storage.values, isEmpty);
    });

    test('nothing says where the phone went', () {
      storage.values.remove('sennit.web.moved$a');
      other.forget(a, phone: 'phone');
      expect(storage.values, isEmpty);
    });

    test('the tab at the new address sees it, and the other way round', () {
      expect(tab.isPairedWith('phone'), isTrue);
      other.forget(a, phone: 'phone');
      expect(tab.isPairedWith('phone'), isFalse);

      tab
        ..pair(a, 'phone')
        ..keepBrowser(a, 'seed');
      expect(move(tab, a, b), isTrue);
      tab.settle(b);
      expect(other.isPairedWith('phone'), isTrue);
      tab.forget(b, phone: 'phone');
      expect(other.isPairedWith('phone'), isFalse);
      expect(storage.values, isEmpty);
    });

    test('another phone keeps its pairing', () {
      tab
        ..pair(c, 'another phone')
        ..keepBrowser(c, 'another seed');
      final another = {
        for (final MapEntry(:key, :value) in storage.values.entries)
          if (key.endsWith(c)) key: value,
      };
      other.forget(a);
      expect(storage.values, another);
      // Nor when nothing is known of the phone at all.
      other
        ..forget(a)
        ..forget(a, phone: 'phone');
      expect(storage.values, another);
      expect(tab.isPairedWith('another phone'), isTrue);
    });
  });

  test("another phone's pairing is not one with this phone", () {
    tab
      ..pair(c, 'another phone')
      ..forget(a);
    expect(storage.pairings, [c]);
    expect(other.isPairedWith('phone'), isFalse);
    expect(other.isPairedWith('another phone'), isTrue);
  });

  test('on the home network', () {
    storage.values.clear();
    tab
      ..pair('/', 'phone')
      ..keepBrowser('/', 'seed');
    expect(other.isPairedWith('phone'), isTrue);
    tab.forget('/', phone: 'phone');
    expect(other.isPairedWith('phone'), isFalse);
    expect(storage.values, isEmpty);
  });

  test('another key is not taken for this one', () {
    expect(tab.move(from: a, to: b, phone: 'phone', seed: 'seeD'), isFalse);
    expect(tab.move(from: a, to: b, phone: 'other', seed: 'seed'), isFalse);
    expect(storage.pairings, [a]);
  });

  test('unpairing leaves another phone alone', () {
    tab
      ..pair(c, 'another phone')
      ..keepBrowser(c, 'another seed');
    expect(move(tab, a, b), isTrue);
    tab.forget(a);
    expect(storage.pairings, [c]);
    expect(tab.browserAt(c), 'another seed');
  });

  test('the news in the wrong order', () {
    expect(move(tab, a, b), isTrue);
    expect(move(tab, a, c), isTrue);
    expect(move(tab, a, b), isTrue);
    expect(tab.from(a), containsAll([a, b, c]));
    tab.settle(c);
    expect(tab.from(a), contains(c));
    expect(tab.from(c).first, c);
  });

  test('tabs find each other at every address of the phone', () {
    move(tab, a, b);
    move(tab, b, c);
    for (final path in [a, b, c]) {
      expect(tab.all(path), {a, b, c});
    }
    expect(tab.all('/'), {'/'});
  });
}

class _Storage implements PageStorage {
  final Map<String, String> values = {};
  bool isFull = false;

  /// The addresses with a pairing.
  List<String> get pairings => [
    for (final key in values.keys)
      if (key.startsWith('sennit.web.phone'))
        key.substring('sennit.web.phone'.length),
  ];

  @override
  Iterable<String> get keys => values.keys;

  @override
  String? read(String key) => values[key];

  @override
  void remove(String key) => values.remove(key);

  @override
  void write(String key, String value) {
    if (isFull) throw StateError('full');
    values[key] = value;
  }
}
