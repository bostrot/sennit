import 'package:flutter/foundation.dart';

/// Tells again what of one unsent text belongs to whom, after the drafts of
/// two chats were put together line by line and perhaps typed on.
@immutable
class DraftsApart {
  /// [now] is the text, and [before] what each side had in it at first.
  factory DraftsApart(String now, List<String?> before) {
    final own = [
      for (final text in before)
        <_Line>[for (final line in _lines(text ?? '')) (was: line, now: null)],
    ];
    final rest = <String>[];
    final open = <String>[];
    bool take(String line, bool Function(String was) fits) {
      for (final lines in own) {
        final at = lines.indexWhere((l) => l.now == null && fits(l.was));
        if (at < 0) continue;
        lines[at] = (was: lines[at].was, now: line);
        return true;
      }
      return false;
    }

    for (final line in _lines(now)) {
      if (!take(line, (was) => was == line)) open.add(line);
    }
    for (final line in open) {
      // Typed on behind what was there.
      if (!take(line, line.startsWith)) rest.add(line);
    }
    return DraftsApart._(before, own, rest.join('\n'));
  }

  const DraftsApart._(this._before, this._own, this.rest);

  final List<String?> _before;
  final List<List<_Line>> _own;

  /// What neither side had.
  final String rest;

  /// What of side [index] is still in the text.
  String found(int index) =>
      [for (final line in _own[index]) ?line.now].join('\n');

  /// What side [index] had, with what was typed on behind its lines.
  String restored(int index) =>
      _own[index].every((line) => line.now == null || line.now == line.was)
      ? _before[index] ?? ''
      : [for (final line in _own[index]) line.now ?? line.was].join('\n');

  static List<String> _lines(String text) => [
    for (final line in text.split('\n'))
      if (line.trim().isNotEmpty) line,
  ];
}

/// One line of a side, and what it reads now; null where it is gone.
typedef _Line = ({String was, String? now});
