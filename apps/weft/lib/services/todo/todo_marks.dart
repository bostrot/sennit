import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'todo_item.dart';

/// How pressing a to-do is. Three levels, and [normal] is never shown.
enum TodoImportance {
  high,
  normal,
  low;

  /// Null for anything that is not one, a level of a newer build included.
  static TodoImportance? from(Object? value) => switch (value) {
    'high' => high,
    'normal' => normal,
    'low' => low,
    _ => null,
  };
}

/// The place a to-do was dragged to in the smart order: it sorts as if it had
/// the day, the level and the age of what it was dropped beside.
///
/// Not a number in the list: with the to-dos above it done, "third" would let
/// everything below pass it.
@immutable
class TodoPin {
  const TodoPin({required this.key, required this.level, this.due});

  final DateTime? due;
  final TodoImportance level;

  /// Among to-dos of the same day and level; see `todo_order.dart`.
  final String key;

  Map<String, Object?> toJson() => {
    'key': key,
    'level': level.name,
    if (due != null) 'due': formatTodoDate(due!),
  };

  static TodoPin? fromJson(Object? json) {
    if (json is! Map) return null;
    final key = json['key'];
    final level = TodoImportance.from(json['level']);
    if (key is! String || !isTodoKey(key) || level == null) return null;
    return TodoPin(
      key: key,
      level: level,
      due: json['due'] is String ? parseTodoDate(json['due'] as String) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TodoPin &&
      other.key == key &&
      other.level == level &&
      other.due == due;

  @override
  int get hashCode => Object.hash(key, level, due);
}

final _digits = RegExp(r'^\d*[1-9]$');

/// Whether [key] is a place in an order: digits, compared as text, that do
/// not end in a nought, so there is always room for another one before it.
bool isTodoKey(String key) => _digits.hasMatch(key);

/// How a message spoke of time.
enum TodoTone { urgent, relaxed }

/// What the messages behind a to-do said about how pressing it is: times and
/// yes or no, never a word of them.
///
/// Read from the messages once, on the device that has them, and kept beside
/// the to-do, so that every device comes to the same answer.
@immutable
class TodoSignals {
  const TodoSignals({
    this.asks = const [],
    this.promised,
    this.tone,
    this.toneAt,
    this.by,
    this.byAt,
    this.model,
  });

  /// When somebody asked, oldest first, at most [_kept].
  final List<DateTime> asks;

  /// When the user said they would.
  final DateTime? promised;

  final TodoTone? tone;
  final DateTime? toneAt;

  /// The day a message named as the last one.
  final DateTime? by;
  final DateTime? byAt;

  /// What the user's AI model thought, from the answer that added the to-do.
  final TodoImportance? model;

  static const _kept = 6;

  /// Two messages closer together than this are one request.
  static const Duration _apart = Duration(hours: 1);

  bool get isEmpty =>
      asks.isEmpty &&
      promised == null &&
      tone == null &&
      by == null &&
      model == null;

  /// How many times somebody asked.
  int get timesAsked {
    var times = 0;
    DateTime? last;
    for (final at in asks) {
      if (last == null || at.difference(last) >= _apart) times++;
      last = at;
    }
    return times;
  }

  /// Both together, the same whichever way round. Of two things said, the
  /// later one counts.
  TodoSignals merge(TodoSignals other) {
    final all = <int>{
      for (final at in [...asks, ...other.asks]) at.millisecondsSinceEpoch,
    }.toList()..sort();
    final toneMine = _wins(
      toneAt,
      tone?.index,
      other.toneAt,
      other.tone?.index,
    );
    final byMine = _wins(
      byAt,
      by?.millisecondsSinceEpoch,
      other.byAt,
      other.by?.millisecondsSinceEpoch,
    );
    return TodoSignals(
      asks: [
        for (final ms in all.skip(all.length > _kept ? all.length - _kept : 0))
          DateTime.fromMillisecondsSinceEpoch(ms),
      ],
      promised: _wins(promised, 0, other.promised, 0)
          ? promised
          : other.promised,
      tone: toneMine ? tone : other.tone,
      toneAt: toneMine ? toneAt : other.toneAt,
      by: byMine ? by : other.by,
      byAt: byMine ? byAt : other.byAt,
      model: switch ((model, other.model)) {
        (null, final theirs) => theirs,
        (final mine, null) => mine,
        (final mine?, final theirs?) =>
          mine.index <= theirs.index ? mine : theirs,
      },
    );
  }

  /// Whether what was said at [a] stands over what was said at [b].
  static bool _wins(DateTime? a, int? rankA, DateTime? b, int? rankB) {
    if (b == null) return true;
    if (a == null) return false;
    final byTime = a.compareTo(b);
    return byTime != 0 ? byTime > 0 : (rankA ?? 0) <= (rankB ?? 0);
  }

  Map<String, Object?> toJson() => {
    if (asks.isNotEmpty) 'asks': [for (final at in asks) _time(at)],
    if (promised != null) 'promised': _time(promised!),
    if (tone != null) 'tone': tone!.name,
    if (toneAt != null) 'tone_at': _time(toneAt!),
    if (by != null) 'by': formatTodoDate(by!),
    if (byAt != null) 'by_at': _time(byAt!),
    if (model != null) 'model': model!.name,
  };

  static TodoSignals fromJson(Object? json) {
    if (json is! Map) return const TodoSignals();
    DateTime? time(Object? value) =>
        value is String ? DateTime.tryParse(value)?.toLocal() : null;
    final asks = json['asks'];
    return TodoSignals(
      asks: [
        if (asks is List)
          for (final at in asks) ?time(at),
      ]..sort(),
      promised: time(json['promised']),
      tone: TodoTone.values.where((t) => t.name == json['tone']).firstOrNull,
      toneAt: time(json['tone_at']),
      by: json['by'] is String ? parseTodoDate(json['by'] as String) : null,
      byAt: time(json['by_at']),
      model: TodoImportance.from(json['model']),
    );
  }

  static String _time(DateTime at) => DateTime.fromMillisecondsSinceEpoch(
    at.millisecondsSinceEpoch,
  ).toUtc().toIso8601String();

  /// [merge] for the rows two devices wrote at once. What a newer build put
  /// in one, and this one cannot read, stays as it is.
  static String? mergeRows({String? base, String? mine, String? theirs}) {
    if (mine == null || theirs == null) return theirs;
    try {
      final a = jsonDecode(mine);
      final b = jsonDecode(theirs);
      return jsonEncode({
        if (a is Map<String, Object?>) ...a,
        if (b is Map<String, Object?>) ...b,
        ...TodoSignals.fromJson(a).merge(TodoSignals.fromJson(b)).toJson(),
      });
    } on FormatException {
      return theirs;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is TodoSignals &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// What belongs to a to-do beside its own row: the priority set by hand, its
/// places in the orders, and what the messages behind it said.
///
/// In rows of their own (see `TodoStore`) for two reasons. A build that does
/// not know them writes a to-do's row back without what it cannot read, and
/// would lose them with every tick. And device sync weighs each row by
/// itself, so a new title here and another place there are both kept.
@immutable
class TodoMarks {
  const TodoMarks({
    this.level,
    this.levelAt,
    this.pin,
    this.place,
    this.signals = const TodoSignals(),
  });

  /// Set by hand, or null for automatic.
  final TodoImportance? level;

  /// When it was, to decide against a change in Apple Reminders.
  final DateTime? levelAt;

  /// The place in the smart order, or null where it falls by itself.
  final TodoPin? pin;

  /// The place in "My order", or null for one never moved.
  final String? place;

  final TodoSignals signals;

  /// With [level], null for automatic. [levelAt] stays either way: that it
  /// was made automatic again has a time too.
  TodoMarks withLevel(TodoImportance? level, {required DateTime at}) =>
      TodoMarks(
        level: level,
        levelAt: at,
        pin: pin,
        place: place,
        signals: signals,
      );

  TodoMarks withPin(TodoPin? pin) => TodoMarks(
    level: level,
    levelAt: levelAt,
    pin: pin,
    place: place,
    signals: signals,
  );

  TodoMarks withPlace(String? place) => TodoMarks(
    level: level,
    levelAt: levelAt,
    pin: pin,
    place: place,
    signals: signals,
  );

  TodoMarks withSignals(TodoSignals signals) => TodoMarks(
    level: level,
    levelAt: levelAt,
    pin: pin,
    place: place,
    signals: signals,
  );
}
