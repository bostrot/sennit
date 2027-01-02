import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

void main() {
  test('escapes that are not text do not throw', () {
    for (final url in [
      'https://matrix.to/#/%23a%FF:example.org',
      'https://matrix.to/#/#a:example.org/%FF',
      'matrix:r/a%FF:example.org',
    ]) {
      expect(() => mentionTargetFromUrl(url), returnsNormally, reason: url);
    }
  });

  group('mentionTargetFromUrl and message links', () {
    test('a matrix.to link to a message keeps the message', () {
      expect(
        mentionTargetFromUrl(
          r'https://matrix.to/#/!abc:example.org/$ev1?via=example.org',
        ),
        const MentionTarget(
          '!abc:example.org',
          MentionKind.roomId,
          eventId: r'$ev1',
        ),
      );
    });

    test('reads a percent-encoded room and event, as Element writes them', () {
      expect(
        mentionTargetFromUrl(
          'https://matrix.to/#/%23team%3Aexample.org/%24ev1%3Aexample.org',
        ),
        const MentionTarget(
          '#team:example.org',
          MentionKind.roomAlias,
          eventId: r'$ev1:example.org',
        ),
      );
    });

    test('a matrix: uri to a message keeps the message', () {
      expect(
        mentionTargetFromUrl('matrix:roomid/abc:example.org/e/ev1?via=x.org'),
        const MentionTarget(
          '!abc:example.org',
          MentionKind.roomId,
          eventId: r'$ev1',
        ),
      );
    });

    test('a room link without a message names only the room', () {
      final target = mentionTargetFromUrl(
        'https://matrix.to/#/!abc:example.org?via=example.org',
      );
      expect(target?.id, '!abc:example.org');
      expect(target?.eventId, isNull);
    });

    test('a second part that is not an event is ignored', () {
      expect(
        mentionTargetFromUrl(
          'https://matrix.to/#/!abc:example.org/whatever',
        )?.eventId,
        isNull,
      );
      expect(
        mentionTargetFromUrl('matrix:roomid/abc:example.org/x/ev1')?.eventId,
        isNull,
      );
    });

    test('a user link never carries an event', () {
      expect(
        mentionTargetFromUrl(r'https://matrix.to/#/@anna:example.org/$ev1'),
        const MentionTarget('@anna:example.org', MentionKind.user),
      );
    });
  });

  group('message links in a body', () {
    test('a bare message link in plain text is a mention of it', () {
      final mention = parsePlainBody(
        r'see https://matrix.to/#/!abc:example.org/$ev1 please',
      ).mentions.single;
      expect(mention.targetId, '!abc:example.org');
      expect(mention.eventId, r'$ev1');
    });

    test('an anchor to a message keeps the message', () {
      final mention = parseFormattedBody(
        '<a href="https://matrix.to/#/!abc:example.org/\$ev1">this</a>',
        'this',
      ).mentions.single;
      expect(mention.display, 'this');
      expect(mention.eventId, r'$ev1');
    });
  });

  group('people the user knows by another name', () {
    const id = '@mara:hs';
    KnownPerson? people(String userId) => userId == id
        ? const KnownPerson(contactId: 'c', name: 'Mara S.')
        : null;
    Map<String, String> names(String html) =>
        mentionNamesIn(body: 'x', formattedBody: html, people: people);

    test('are found by the link, raw or encoded, and nobody else is', () {
      expect(names('<a href="https://matrix.to/#/$id">m</a>'), {id: 'Mara S.'});
      expect(names('<a href="https://matrix.to/#/%40mara%3Ahs">m</a>'), {
        id: 'Mara S.',
      });
      expect(names('<a href="https://matrix.to/#/@jule:hs">mara</a>'), isEmpty);
      expect(names('mara, mara'), isEmpty);
    });

    test('are renamed inside a block and a link, keeping an @', () {
      String text(String html) => plainMessageText(
        body: 'x',
        formattedBody: html,
        mentionNames: const {id: 'Mara S.'},
      );
      const link = '<a href="https://matrix.to/#/$id">';
      expect(text('Hi ${link}marasample</a>!'), 'Hi Mara S.!');
      expect(text('Hi $link@marasample</a>!'), 'Hi @Mara S.!');
      expect(
        text('<blockquote>${link}marasample</a></blockquote>'),
        contains('Mara S.'),
      );
      expect(text('marasample'), 'marasample');
    });
  });
}
