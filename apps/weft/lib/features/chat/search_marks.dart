/// The words a conversation's search found, marked in the messages they are in.
///
/// Tinting the whole bubble says *which* message matched; in a long one the
/// reader still had to find the word. This is the marker pen over it.
library;

import 'package:flutter/widgets.dart';
import 'package:weft_design/weft_design.dart';

/// What to mark, and in which messages.
///
/// Both halves, because a message that says only one of two searched words is
/// not a match, and marking the word there would claim that it is.
@immutable
class SearchMarks {
  SearchMarks({
    required Iterable<String> terms,
    required Iterable<String> eventIds,
  }) : _eventIds = eventIds.toSet(),
       _pattern = _patternFor(terms);

  const SearchMarks._none() : _eventIds = const {}, _pattern = null;

  static const SearchMarks none = SearchMarks._none();

  final Set<String> _eventIds;
  final RegExp? _pattern;

  /// Matched on the text as written, never on a lowercased copy: "İ" is longer
  /// in lower case, and every mark after one would sit a letter off.
  ///
  /// Accents and vowel signs written after a letter go with it, so that a mark
  /// never ends inside what the reader sees as one character.
  static RegExp? _patternFor(Iterable<String> terms) {
    // Longest first: "pan" must not take the front of "pancake".
    final words = terms.where((t) => t.isNotEmpty).toSet().toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (words.isEmpty) return null;
    return RegExp(
      '(?:${words.map(RegExp.escape).join('|')})'
      r'[\p{M}\u200C\u200D]*',
      caseSensitive: false,
      unicode: true,
    );
  }

  /// Where the searched words are in [text], in order.
  List<TextRange> rangesIn(String text) => [
    for (final match in _pattern?.allMatches(text) ?? const <RegExpMatch>[])
      TextRange(start: match.start, end: match.end),
  ];

  /// The marks for the message [eventId], or null when it has none.
  static SearchMarks? of(BuildContext context, String? eventId) {
    if (eventId == null) return null;
    final marks = context
        .dependOnInheritedWidgetOfExactType<SearchMarksScope>()
        ?.marks;
    return marks != null && marks._eventIds.contains(eventId) ? marks : null;
  }

  /// [spans], one paragraph's leaves in order, with the searched words marked.
  ///
  /// A word can run across leaves ("pan**cake**"), so it is looked for in the
  /// paragraph and marked in each leaf it touches.
  ///
  /// A leaf with a recogniser is marked whole. Cut up, one link would become
  /// three for a screen reader. A leaf with a [TextSpan.semanticsLabel] is a
  /// covered spoiler: it is neither marked nor matched, since a mark would
  /// tell what is under it.
  List<InlineSpan> applyTo(List<InlineSpan> spans) {
    final text = StringBuffer();
    final starts = <int>[];
    for (final span in spans) {
      starts.add(text.length);
      text.write(_markable(span) ? (span as TextSpan).text : '\uFFFC');
    }
    final ranges = rangesIn(text.toString());
    if (ranges.isEmpty) return spans;

    return [
      for (final (i, span) in spans.indexed)
        if (span is TextSpan && _markable(span))
          ..._markLeaf(span, starts[i], ranges)
        else
          span,
    ];
  }

  static bool _markable(InlineSpan span) =>
      span is TextSpan && span.text != null && span.semanticsLabel == null;

  static Iterable<TextSpan> _markLeaf(
    TextSpan leaf,
    int start,
    List<TextRange> ranges,
  ) sync* {
    final text = leaf.text!;
    final own = [
      for (final range in ranges)
        if (range.end > start && range.start < start + text.length)
          TextRange(
            start: (range.start - start).clamp(0, text.length),
            end: (range.end - start).clamp(0, text.length),
          ),
    ];
    if (own.isEmpty) {
      yield leaf;
      return;
    }
    TextSpan piece(String text, {required bool marked}) => TextSpan(
      text: text,
      style: marked
          ? (leaf.style ?? const TextStyle()).merge(_ink)
          : leaf.style,
      recognizer: leaf.recognizer,
    );
    if (leaf.recognizer != null) {
      yield piece(text, marked: true);
      return;
    }
    var at = 0;
    for (final range in own) {
      if (range.start > at) {
        yield piece(text.substring(at, range.start), marked: false);
      }
      yield piece(range.textInside(text), marked: true);
      at = range.end;
    }
    if (at < text.length) yield piece(text.substring(at), marked: false);
  }

  /// Its own ink as well as its own fill: a bubble's text, a link and a
  /// network's colour are each made for the bubble, not for this.
  static const TextStyle _ink = TextStyle(
    color: WeftPalette.onSearchMark,
    backgroundColor: WeftPalette.searchMark,
    decorationColor: WeftPalette.onSearchMark,
  );
}

/// Hands [marks] to the messages under it.
///
/// Inherited rather than passed down: the words are drawn several widgets
/// below the list, under a bubble or a picture, and only those that draw text
/// have to be rebuilt when the search moves on.
class SearchMarksScope extends InheritedWidget {
  const SearchMarksScope({
    super.key,
    required this.marks,
    required super.child,
  });

  final SearchMarks marks;

  @override
  bool updateShouldNotify(SearchMarksScope oldWidget) =>
      !identical(marks, oldWidget.marks);
}
