import 'chat.dart';

/// Where pinned chats stand among each other.
///
/// The order lives in the `order` of the room's `m.favourite` tag, a number
/// in [0, 1] per the Matrix spec, so every device and every other Matrix
/// client shows the same order. Pins with an order come first, lowest first;
/// pins without one — set by a client that does not order them — follow, by
/// activity.
///
/// A move writes one pin: the midpoint between its new neighbours. Only when
/// there is no midpoint to take — neighbours without an order, or two orders
/// too close to split — are the pins spread out again, and then only the ones
/// whose order changes are written.
abstract final class PinOrder {
  /// The order a pin with no neighbours gets.
  static const double middle = 0.5;

  /// Two orders closer than this are not split; the pins are spread instead.
  static const double minGap = 1e-9;

  /// Pinned chats before the rest; among pins, [compare].
  static int comparePinnedFirst(Chat a, Chat b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (!a.pinned) return 0;
    return compare(a.pinOrder, b.pinOrder);
  }

  /// Ordered pins before unordered ones, lower order first. Zero for two
  /// unordered pins or equal orders, so the caller's next key decides.
  static int compare(double? a, double? b) {
    if (a == null) return b == null ? 0 : 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  /// The orders to write when [pins] — the pinned chats' orders keyed by id,
  /// in the order they are shown — has [id] moved to [to], its index once
  /// moved. Empty when nothing changes.
  static Map<String, double> move(
    List<(String, double?)> pins,
    String id,
    int to,
  ) {
    final from = pins.indexWhere((p) => p.$1 == id);
    if (from < 0) return const {};
    final moved = [...pins];
    final entry = moved.removeAt(from);
    final at = to.clamp(0, moved.length);
    moved.insert(at, entry);
    if (at == from) return const {};

    final between = _between(moved, at);
    if (between != null) return {id: between};
    return spread(moved);
  }

  /// The orders to write so a chat pinned now comes first among [pins],
  /// the pinned chats' orders keyed by id, in the order they are shown.
  static Map<String, double> pinFirst(List<(String, double?)> pins, String id) {
    final rest = [
      for (final p in pins)
        if (p.$1 != id) p,
    ];
    final placed = [(id, null), ...rest];
    final between = _between(placed, 0);
    if (between != null) return {id: between};
    return spread(placed);
  }

  /// A midpoint for the entry at [index] of [pins], or null when there is none.
  static double? _between(List<(String, double?)> pins, int index) {
    final before = index == 0 ? 0.0 : pins[index - 1].$2;
    // Unordered pins sort after every ordered one, so ahead of an unordered
    // neighbour there is room up to the top of the range.
    final after = index == pins.length - 1 ? 1.0 : pins[index + 1].$2 ?? 1.0;
    if (before == null) return null;
    if (after - before <= 2 * minGap) return null;
    return before + (after - before) / 2;
  }

  /// Every pin in [pins] evenly spread over (0, 1) in the order given — the
  /// ones whose order changes.
  static Map<String, double> spread(List<(String, double?)> pins) {
    final out = <String, double>{};
    for (var i = 0; i < pins.length; i++) {
      final order = (i + 1) / (pins.length + 1);
      if (pins[i].$2 != order) out[pins[i].$1] = order;
    }
    return out;
  }
}
