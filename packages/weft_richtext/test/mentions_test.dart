import 'package:test/test.dart';
import 'package:weft_richtext/weft_richtext.dart';

void main() {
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
}
