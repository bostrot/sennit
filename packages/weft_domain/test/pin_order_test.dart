import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  group('PinOrder.move', () {
    const pins = [('a', 0.2), ('b', 0.4), ('c', 0.6), ('d', 0.8)];

    test('writes only the moved pin, at the midpoint', () {
      expect(PinOrder.move(pins, 'd', 1), {'d': closeTo(0.3, 1e-12)});
    });

    test('to the top goes between 0 and the first pin', () {
      expect(PinOrder.move(pins, 'c', 0), {'c': closeTo(0.1, 1e-12)});
    });

    test('to the bottom goes between the last pin and 1', () {
      expect(PinOrder.move(pins, 'a', 3), {'a': closeTo(0.9, 1e-12)});
    });

    test('dropped where it was changes nothing', () {
      expect(PinOrder.move(pins, 'b', 1), isEmpty);
      expect(PinOrder.move(pins, 'x', 0), isEmpty);
    });

    test('ahead of unordered pins needs no other write', () {
      const mixed = [('a', 0.5), ('b', null), ('c', null)];
      expect(PinOrder.move(mixed, 'c', 1), {'c': closeTo(0.75, 1e-12)});
    });

    test('between unordered pins spreads them all', () {
      const unordered = [('a', null), ('b', null), ('c', null)];
      expect(PinOrder.move(unordered, 'c', 1), {
        'a': 0.25,
        'c': 0.5,
        'b': 0.75,
      });
    });

    test('spreads when the gap is used up, writing only what changes', () {
      const tight = [('a', 0.25), ('b', 0.25 + 1e-10), ('c', 0.75)];
      expect(PinOrder.move(tight, 'c', 1), {'b': 0.75, 'c': 0.5});
    });

    test('many moves to the top stay in order', () {
      var orders = {for (final (id, o) in pins) id: o};
      List<(String, double?)> shown() =>
          (orders.entries.toList()..sort((x, y) => x.value.compareTo(y.value)))
              .map((e) => (e.key, e.value as double?))
              .toList();
      for (var i = 0; i < 200; i++) {
        final last = shown().last.$1;
        orders = {...orders, ...PinOrder.move(shown(), last, 0)};
        expect(shown().first.$1, last);
      }
    });
  });

  group('PinOrder.pinFirst', () {
    test('goes above the first pin', () {
      expect(PinOrder.pinFirst(const [('a', 0.4), ('b', 0.6)], 'n'), {
        'n': closeTo(0.2, 1e-12),
      });
    });

    test('with no ordered pins takes the middle, above the unordered', () {
      expect(PinOrder.pinFirst(const [('a', null)], 'n'), {'n': 0.5});
      expect(PinOrder.pinFirst(const [], 'n'), {'n': 0.5});
    });

    test('has no limit on how many pins there are', () {
      final many = [for (var i = 0; i < 500; i++) ('p$i', (i + 1) / 501)];
      final orders = PinOrder.pinFirst(many, 'n');
      expect(orders['n'], lessThan(many.first.$2));
    });
  });

  test('ordered pins first, then unordered, then the rest', () {
    const pinnedLow = Chat(
      id: 'a',
      title: 'A',
      sources: [],
      pinned: true,
      pinOrder: 0.1,
    );
    const pinnedHigh = Chat(
      id: 'b',
      title: 'B',
      sources: [],
      pinned: true,
      pinOrder: 0.9,
    );
    const pinnedNone = Chat(id: 'c', title: 'C', sources: [], pinned: true);
    const unpinned = Chat(id: 'd', title: 'D', sources: [], pinOrder: 0);
    final sorted = [unpinned, pinnedNone, pinnedHigh, pinnedLow]
      ..sort(PinOrder.comparePinnedFirst);
    expect(sorted.map((c) => c.id), ['a', 'b', 'c', 'd']);
  });
}
