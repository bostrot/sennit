import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/chat/chat_search.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/chat/search_marks.dart';
import 'package:weft_design/weft_design.dart';

/// Where the marker pen goes over a searched word, and where it must not.
void main() {
  setUp(clearMessageDocumentCache);

  SearchMarks marksFor(String query) =>
      SearchMarks(terms: chatSearchTerms(query), eventIds: const [r'$1']);

  List<String> marked(String query, String text) => [
    for (final range in marksFor(query).rangesIn(text)) range.textInside(text),
  ];

  group('rangesIn', () {
    test('every occurrence, whatever its case', () {
      expect(marked('pancake', 'Pancake? PANCAKES!'), ['Pancake', 'PANCAKE']);
    });

    test('several words, the longer one first where both fit', () {
      expect(marked('pan pancake', 'a pan for a pancake'), ['pan', 'pancake']);
    });

    test('a query is words, not a pattern', () {
      expect(marked('1.5', '1.5 or 125'), ['1.5']);
      expect(marked('c++x', 'c++x ccx'), ['c++x']);
    });

    test('a letter that grows in lower case does not shift the mark', () {
      expect(marked('pancake', 'İİİ pancake'), ['pancake']);
    });

    test('accents and vowel signs stay with their letter', () {
      expect(marked('cafe', 'cafe\u0301 time'), ['cafe\u0301']);
      expect(marked('क', 'कि'), ['कि']);
    });

    test('nothing to look for marks nothing', () {
      expect(marked('  ', 'anything'), isEmpty);
      expect(SearchMarks.none.rangesIn('anything'), isEmpty);
    });
  });

  Future<void> pump(
    WidgetTester tester,
    String query,
    String formatted, {
    String eventId = r'$1',
    void Function(String url, String label)? onTapLink,
  }) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: weftLocalizationsDelegates,
      theme: WeftTheme.build(),
      home: Scaffold(
        body: SearchMarksScope(
          marks: marksFor(query),
          child: RichTextView(
            document: parseMessageBody(body: 'x', formattedBody: formatted),
            eventId: eventId,
            baseStyle: const TextStyle(fontSize: 14, color: Colors.black),
            accent: Colors.blue,
            onTapLink: onTapLink,
          ),
        ),
      ),
    ),
  );

  List<TextSpan> markedSpans(WidgetTester tester) {
    final found = <TextSpan>[];
    for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
      rich.text.visitChildren((span) {
        if (span is TextSpan &&
            span.style?.backgroundColor == WeftPalette.searchMark) {
          found.add(span);
        }
        return true;
      });
    }
    return found;
  }

  testWidgets('a word is marked across bold, a list and code', (tester) async {
    await pump(
      tester,
      'pancake',
      '<p>one pan<b>cake</b></p><ul><li>two pancakes</li></ul>'
          '<pre><code>pancake()</code></pre>',
    );
    expect(markedSpans(tester).map((s) => s.text), [
      'pan',
      'cake',
      'pancake',
      'pancake',
    ]);
    expect(markedSpans(tester)[1].style?.fontWeight, FontWeight.w700);
    expect(markedSpans(tester).map((s) => s.style?.color).toSet(), {
      WeftPalette.onSearchMark,
    });
  });

  testWidgets('a message that is not a match has no marks', (tester) async {
    await pump(tester, 'pancake', 'a pancake', eventId: r'$2');
    expect(markedSpans(tester), isEmpty);
  });

  testWidgets('a covered spoiler does not give its word away', (tester) async {
    await pump(
      tester,
      'pancake',
      'pancake <span data-mx-spoiler>pancake</span>',
    );
    expect(markedSpans(tester), hasLength(1));

    // Once the reader has uncovered it, it is a word like any other.
    late TextSpan covered;
    for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.semanticsLabel != null) covered = span;
        return true;
      });
    }
    (covered.recognizer! as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(markedSpans(tester), hasLength(2));
  });

  testWidgets('a link is marked whole, stays one link and opens', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final opened = <String>[];
    await pump(
      tester,
      'pancake',
      'the <a href="https://example.org/">best pancake house</a> in town',
      onTapLink: (url, _) => opened.add(url),
    );
    expect(markedSpans(tester).single.text, 'best pancake house');
    expect(find.semantics.byLabel('best pancake house'), findsOneWidget);
    (markedSpans(tester).single.recognizer! as TapGestureRecognizer).onTap!();
    expect(opened, ['https://example.org/']);
    semantics.dispose();
  });

  testWidgets('a screen reader hears the sentence in one piece', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, 'pancake', 'the pancake place');
    expect(find.bySemanticsLabel('the pancake place'), findsOneWidget);
    semantics.dispose();
  });
}
