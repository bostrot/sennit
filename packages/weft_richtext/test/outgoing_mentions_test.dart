import 'package:test/test.dart';
import 'package:weft_richtext/weft_richtext.dart';

void main() {
  String? roomNames(String id) =>
      const {'@alice:example.org': 'Alice Liddell'}[id];

  group('linkMentions', () {
    test('a bare matrix.to user link becomes a mention by room name', () {
      final linked = linkMentions(
        'ask https://matrix.to/#/@alice:example.org about it',
        displayNameFor: roomNames,
      );
      expect(linked.plain, 'ask Alice Liddell about it');
      expect(
        linked.markdown,
        'ask [Alice Liddell](https://matrix.to/#/@alice:example.org) about it',
      );
      expect(linked.userIds, ['@alice:example.org']);
    });

    test('a markdown link keeps the room name over its label', () {
      final linked = linkMentions(
        'thanks [Al](https://matrix.to/#/@alice:example.org)!',
        displayNameFor: roomNames,
      );
      expect(linked.plain, 'thanks Alice Liddell!');
      expect(linked.userIds, ['@alice:example.org']);
    });

    test('the label names someone the room does not know', () {
      final linked = linkMentions(
        '[Bob \\*B\\*](https://matrix.to/#/@bob:example.org) hi',
        displayNameFor: roomNames,
      );
      expect(linked.plain, 'Bob *B* hi');
      expect(
        linked.markdown,
        '[Bob \\*B\\*](https://matrix.to/#/@bob:example.org) hi',
      );
    });

    test('with neither a room name nor a label, the id is the name', () {
      final linked = linkMentions('hi https://matrix.to/#/@bob:example.org.');
      expect(linked.plain, 'hi @bob:example.org.');
      // The id is escaped so the renderer does not pill it a second time.
      expect(
        linked.markdown,
        'hi [\\@bob:example.org](https://matrix.to/#/@bob:example.org).',
      );
    });

    test('percent-encoded links, via and matrix: uris all count', () {
      final linked = linkMentions(
        'a https://matrix.to/#/%40alice%3Aexample.org?via=example.org '
        'b <matrix:u/bob:example.org> '
        'c [Carol](matrix:u/carol:example.org)',
      );
      expect(linked.userIds, [
        '@alice:example.org',
        '@bob:example.org',
        '@carol:example.org',
      ]);
      expect(linked.plain, 'a @alice:example.org b @bob:example.org c Carol');
    });

    test('someone named twice is mentioned once', () {
      final linked = linkMentions(
        'https://matrix.to/#/@alice:example.org and '
        'https://matrix.to/#/@alice:example.org',
        displayNameFor: roomNames,
      );
      expect(linked.plain, 'Alice Liddell and Alice Liddell');
      expect(linked.userIds, ['@alice:example.org']);
    });

    test('room and event links stay links', () {
      const body =
          'see https://matrix.to/#/#room:example.org and '
          'https://matrix.to/#/!abc:example.org/\$event';
      final linked = linkMentions(body);
      expect(linked.isEmpty, isTrue);
      expect(linked.plain, body);
      expect(linked.markdown, body);
    });

    test('links in code are samples, not pings', () {
      const body =
          'write `https://matrix.to/#/@alice:example.org` or\n'
          '```\nhttps://matrix.to/#/@bob:example.org\n```';
      expect(linkMentions(body).isEmpty, isTrue);
    });

    test('a message with no links comes back as written', () {
      final linked = linkMentions('**hello** @room');
      expect(linked.isEmpty, isTrue);
      expect(linked.plain, '**hello** @room');
    });
  });

  test('permalinkFor writes the id as it is', () {
    expect(
      permalinkFor('@alice:example.org'),
      'https://matrix.to/#/@alice:example.org',
    );
  });

  group('messagePermalink', () {
    test('names the room and the message, with the servers to ask', () {
      expect(
        messagePermalink(
          '!abc:example.org',
          r'$ev1',
          via: ['example.org', 'matrix.org'],
        ),
        r'https://matrix.to/#/!abc:example.org/$ev1'
        '?via=example.org&via=matrix.org',
      );
    });

    test('drops blank and repeated servers and keeps three', () {
      expect(
        messagePermalink(
          '!abc',
          r'$ev1',
          via: ['a.org', '', 'a.org', ' b.org ', 'c.org', 'd.org'],
        ),
        r'https://matrix.to/#/!abc/$ev1?via=a.org&via=b.org&via=c.org',
      );
    });

    test('has no query without a server', () {
      expect(
        messagePermalink('!abc:example.org', r'$ev1'),
        r'https://matrix.to/#/!abc:example.org/$ev1',
      );
    });

    test('reads back as the same message', () {
      final link = messagePermalink(
        '!abc:example.org',
        r'$ev1',
        via: ['example.org:8448'],
      );
      expect(
        mentionTargetFromUrl(link),
        const MentionTarget(
          '!abc:example.org',
          MentionKind.roomId,
          eventId: r'$ev1',
        ),
      );
    });
  });
}
