import 'package:flutter/services.dart';

/// The text of a room-wide mention, as Matrix spells it. The SDK reads it
/// back out of the body and sets `m.mentions.room`, and every bridge forwards
/// it as typed.
const String kRoomMention = '@room';

/// An `@query` the caret sits at the end of.
class MentionQuery {
  const MentionQuery({
    required this.start,
    required this.end,
    required this.text,
  });

  /// Index of the `@`.
  final int start;

  /// The caret, one past the last character of [text].
  final int end;

  /// What follows the `@`, as typed. Empty right after the `@` itself.
  final String text;

  @override
  bool operator ==(Object other) =>
      other is MentionQuery &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);
}

final RegExp _queryChar = RegExp(r'[\p{L}\p{N}_]', unicode: true);
final RegExp _space = RegExp(r'\s');

/// The `@query` ending at the caret in [value], or null when there is none.
///
/// The `@` has to start the text or follow whitespace, so an email address or
/// a Matrix id being typed out in full opens nothing. Text inside a code span
/// is left alone, the way the emoji shortcodes leave it.
MentionQuery? mentionQueryAt(TextEditingValue value) {
  final selection = value.selection;
  if (!selection.isValid || !selection.isCollapsed) return null;
  if (value.composing.isValid && !value.composing.isCollapsed) return null;
  final text = value.text;
  final caret = selection.baseOffset;
  if (caret > text.length) return null;
  if (caret < text.length && _queryChar.hasMatch(text[caret])) return null;

  var i = caret;
  while (i > 0 && _queryChar.hasMatch(text[i - 1])) {
    i--;
  }
  final at = i - 1;
  if (at < 0 || text[at] != '@') return null;
  if (at > 0 && !_space.hasMatch(text[at - 1])) return null;
  if (_insideCode(text, at)) return null;
  return MentionQuery(start: at, end: caret, text: text.substring(i, caret));
}

bool _insideCode(String text, int index) {
  var ticks = 0;
  for (var i = 0; i < index; i++) {
    if (text.codeUnitAt(i) == 0x60) ticks++;
  }
  return ticks.isOdd;
}

/// Whether [query] could be the start of a mention of everyone: `@room` as
/// Matrix writes it, `@everyone` and `@all` as other messengers do, or the
/// entry's own [label] in the user's language.
bool matchesEveryone(String query, {required String label}) {
  final q = query.toLowerCase();
  return [
    'room',
    'everyone',
    'all',
    label.toLowerCase(),
  ].any((word) => word.startsWith(q));
}

/// [value] with [query] replaced by `@room` and a space, the caret after it.
TextEditingValue insertRoomMention(TextEditingValue value, MentionQuery query) {
  final text = value.text;
  final spaced = query.end < text.length && _space.hasMatch(text[query.end]);
  final insert = spaced ? kRoomMention : '$kRoomMention ';
  final replaced = text.replaceRange(query.start, query.end, insert);
  return TextEditingValue(
    text: replaced,
    selection: TextSelection.collapsed(
      offset: query.start + insert.length + (spaced ? 1 : 0),
    ),
  );
}
