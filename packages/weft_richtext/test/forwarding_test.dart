import 'package:test/test.dart';
import 'package:weft_richtext/weft_richtext.dart';

void main() {
  group('forwardableText', () {
    test('keeps the formatted body, mentions and custom emoji', () {
      const html =
          '<a href="https://matrix.to/#/@ada:example.org">Ada</a>, '
          'meet at <b>six</b> '
          '<img data-mx-emoticon src="mxc://example.org/tea" alt=":tea:">';
      final text = forwardableText(
        body: 'Ada, meet at six :tea:',
        formattedBody: html,
      )!;

      expect(text.body, 'Ada, meet at six :tea:');
      expect(text.formattedBody, html);
      expect(text.userIds, ['@ada:example.org']);
      expect(text.toContent(), {
        'msgtype': 'm.text',
        'body': 'Ada, meet at six :tea:',
        'format': 'org.matrix.custom.html',
        'formatted_body': html,
        'm.mentions': {
          'user_ids': ['@ada:example.org'],
        },
      });
    });

    test('drops the reply fallback from both bodies', () {
      final text = forwardableText(
        body: '> <@bob:example.org> where?\n\nat <b>six</b>',
        formattedBody:
            '<mx-reply><blockquote>where?</blockquote></mx-reply>'
            'at <b>six</b>',
      )!;
      expect(text.body, 'at <b>six</b>');
      expect(text.formattedBody, 'at <b>six</b>');
    });

    test('never carries @room, and always carries m.mentions', () {
      final text = forwardableText(
        body: '@room lunch',
        formattedBody: '@room <i>lunch</i>',
      )!;
      expect(text.userIds, isEmpty);
      expect(text.toContent()['m.mentions'], isEmpty);
    });

    test('is null without formatting to keep', () {
      expect(forwardableText(body: 'hi'), isNull);
      expect(forwardableText(body: 'hi', formattedBody: '  '), isNull);
    });

    test('survives the trip through JSON', () {
      const text = FormattedText(
        body: 'b',
        formattedBody: '<b>b</b>',
        userIds: ['@a:x'],
      );
      expect(FormattedText.fromJson(text.toJson()), text);
      expect(FormattedText.fromJson('nope'), isNull);
    });
  });

  group('composerMarkdown', () {
    String? md(String html, [String body = '']) =>
        composerMarkdown(parseFormattedBody(html, body));

    test('is null for plain words', () {
      expect(md('<p>just words</p>'), isNull);
      expect(composerMarkdown(parseMessageDocument(body: 'hi')), isNull);
    });

    test('writes the inline formats the composer understands', () {
      expect(
        md('<b>bold</b> <i>it</i> <del>gone</del> <code>x</code>'),
        '**bold** *it* ~~gone~~ `x`',
      );
      expect(md('<span data-mx-spoiler>secret</span> left'), '||secret|| left');
    });

    test('keeps whitespace outside the markers', () {
      expect(md('a<b> bold </b>b'), r'a **bold** b');
    });

    test('escapes markdown in the words', () {
      expect(md('<b>x</b> 2*3_4'), r'**x** 2\*3\_4');
    });

    test('writes a mention as the link the send makes a pill of', () {
      expect(
        md('<a href="https://matrix.to/#/@ada:example.org">Ada</a> hi'),
        '[Ada](https://matrix.to/#/@ada:example.org) hi',
      );
    });

    test('writes links, and a custom emoji as its name', () {
      expect(
        md(
          '<a href="https://example.org/a">the page</a> '
          '<img data-mx-emoticon src="mxc://x/y" alt=":tea:">',
        ),
        '[the page](https://example.org/a) :tea:',
      );
    });

    test('writes blocks', () {
      expect(
        md(
          '<p>intro</p><blockquote>quoted</blockquote>'
          '<ul><li>one</li><li>two</li></ul>'
          '<ol start="3"><li>three</li></ol>'
          '<pre><code class="language-dart">var x;</code></pre>',
        ),
        'intro\n\n> quoted\n\n- one\n- two\n\n3. three\n\n```dart\nvar x;\n```',
      );
    });
  });
}
