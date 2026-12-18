import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

WeftMessage _message({required String body, String? formattedBody}) =>
    WeftMessage(
      eventId: r'$e',
      roomId: '!r:example.org',
      network: ChatNetwork.matrix,
      senderId: '@a:example.org',
      senderName: 'Alice',
      timestamp: DateTime.utc(2026, 12, 18),
      kind: MessageKind.text,
      isOwn: false,
      body: body,
      formattedBody: formattedBody,
    );

void main() {
  group('hideSpoilers', () {
    test('masks each spoiler once, whatever is inside it', () {
      final document = parseFormattedBody(
        'the ending: <span data-mx-spoiler>she <b>leaves</b> '
            '<a href="https://matrix.to/#/@bob:example.org">Bob</a></span>!',
        'x',
      );
      expect(hideSpoilers(document, '[S]').plainText, 'the ending: [S]!');
      expect(spoilerTexts(document), ['she leaves Bob']);
    });

    test('a custom emoji under a spoiler is hidden with it', () {
      final document = parseFormattedBody(
        '<span data-mx-spoiler><img src="mxc://example.org/a" alt=":cake:">'
            '</span>',
        'x',
      );
      final image = document.children.single as RichImage;
      expect(image.style.spoiler, isTrue);
      expect(hideSpoilers(document, '[S]').plainText, '[S]');
    });

    test('a line break inside a spoiler keeps it one spoiler', () {
      final document = parseFormattedBody(
        'a <span data-mx-spoiler>one<br />two</span> b',
        'x',
      );
      expect(spoilerTexts(document), ['one\ntwo']);
      expect(hideSpoilers(document, '[S]').plainText, 'a [S] b');
    });

    test('two spoilers are two masks', () {
      final document = parseFormattedBody(
        '<span data-mx-spoiler>she</span> and '
            '<span data-mx-spoiler>him</span>',
        'x',
      );
      expect(hideSpoilers(document, '[S]').plainText, '[S] and [S]');
    });

    test('plainMessageText masks only when asked to', () {
      const html = 'see <span data-mx-spoiler>the twist</span>';
      expect(plainMessageText(body: 'x', formattedBody: html), 'see the twist');
      expect(
        plainMessageText(body: 'x', formattedBody: html, spoilerMask: '[S]'),
        'see [S]',
      );
    });
  });

  group('markdownSpoilerRanges', () {
    test('finds bars around words', () {
      expect(markdownSpoilerRanges('a ||b c|| d ||e||'), [(2, 9), (12, 17)]);
    });

    test('skips code spans, escapes and bars that open on a space', () {
      expect(markdownSpoilerRanges('`||a||` and ||b||'), [(12, 17)]);
      expect(markdownSpoilerRanges(r'\||a||'), isEmpty);
      expect(markdownSpoilerRanges('a || b ||'), isEmpty);
    });

    test('a blank line closes nothing that opened before it', () {
      expect(markdownSpoilerRanges('||a\n\nb||'), isEmpty);
    });
  });

  group('spoilerFallbackBody', () {
    test('puts the fallback where each spoiler was, the rest as typed', () {
      expect(
        spoilerFallbackBody(
          body: '**Ending:** ||she leaves|| and ||he stays||',
          formattedBody:
              '<strong>Ending:</strong> <span data-mx-spoiler="">she leaves'
              '</span> and <span data-mx-spoiler="">he stays</span>',
        ),
        '**Ending:** [Spoiler] and [Spoiler]',
      );
    });

    test('masks the formatted text when the markdown does not line up', () {
      final body = spoilerFallbackBody(
        body: 'something else entirely',
        formattedBody: 'it is <span data-mx-spoiler="">a secret</span>',
      );
      expect(body, 'it is [Spoiler]');
      expect(body, isNot(contains('secret')));
    });

    test('leaves a message without a spoiler alone', () {
      expect(
        spoilerFallbackBody(body: '**hi**', formattedBody: '<b>hi</b>'),
        '**hi**',
      );
    });

    test('withSpoilerFallback touches only a spoilered body', () {
      final plain = {'body': 'a', 'formatted_body': '<b>a</b>'};
      expect(withSpoilerFallback(plain), same(plain));
      expect(
        withSpoilerFallback({
          'msgtype': 'm.text',
          'body': '||x||',
          'format': 'org.matrix.custom.html',
          'formatted_body': '<span data-mx-spoiler="">x</span>',
        }),
        {
          'msgtype': 'm.text',
          'body': '[Spoiler]',
          'format': 'org.matrix.custom.html',
          'formatted_body': '<span data-mx-spoiler="">x</span>',
        },
      );
    });

    test('mayHaveSpoiler is false for commands and bar-less text', () {
      expect(mayHaveSpoiler('a ||b||'), isTrue);
      expect(mayHaveSpoiler('/me ||b||'), isFalse);
      expect(mayHaveSpoiler('a | b'), isFalse);
    });
  });

  group('editableMessageText', () {
    test('puts the spoilers back between their bars', () {
      expect(
        editableMessageText(
          body: '**Ending:** [Spoiler] and [Spoiler]',
          formattedBody:
              '<strong>Ending:</strong> <span data-mx-spoiler="">she | leaves'
              '</span> and <span data-mx-spoiler="">he stays</span>',
        ),
        r'**Ending:** ||she \| leaves|| and ||he stays||',
      );
    });

    test('returns the body when the two do not line up', () {
      expect(
        editableMessageText(
          body: 'literally [Spoiler]',
          formattedBody: 'literally <b>[Spoiler]</b>',
        ),
        'literally [Spoiler]',
      );
      expect(editableMessageText(body: 'plain'), 'plain');
    });
  });

  group('previews', () {
    final spoilered = _message(
      body: 'the twist: she was the cat all along',
      formattedBody:
          'the twist: <span data-mx-spoiler>she was the cat all along</span>',
    );

    test('spoilerSafePreview hides the words another client spelled out', () {
      expect(spoilerSafePreview(spoilered).body, 'the twist: [Spoiler]');
      final plain = _message(body: 'hello');
      expect(spoilerSafePreview(plain), same(plain));
    });

    test('a reply chip quotes the spoiler as the fallback', () {
      expect(replyPreviewText(spoilered), 'the twist: [Spoiler]');
      expect(threadTitleFromRoot(spoilered), 'the twist: [Spoiler]');
    });
  });
}
