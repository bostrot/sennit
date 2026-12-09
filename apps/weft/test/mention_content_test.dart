import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/mention_content.dart';

void main() {
  String? roomNames(String id) =>
      const {'@alice:example.org': 'Alice Liddell'}[id];

  test('a plain message with a user link sends a real mention', () {
    final content = mentionTextContent(
      'ask https://matrix.to/#/@alice:example.org about it',
      displayNameFor: roomNames,
      ownUserId: '@me:example.org',
    )!;

    expect(content['body'], 'ask Alice Liddell about it');
    expect(content['format'], 'org.matrix.custom.html');
    expect(
      content['formatted_body'],
      'ask <a href="https://matrix.to/#/@alice:example.org">Alice Liddell</a> '
      'about it',
    );
    expect(content['m.mentions'], {
      'user_ids': ['@alice:example.org'],
    });
  });

  test('markdown around a mention is still formatted', () {
    final content = mentionTextContent(
      '**Heads up** [Bob](https://matrix.to/#/@bob:example.org), _now_',
      displayNameFor: roomNames,
    )!;

    expect(content['body'], '**Heads up** Bob, _now_');
    expect(
      content['formatted_body'],
      '<strong>Heads up</strong> '
      '<a href="https://matrix.to/#/@bob:example.org">Bob</a>, <em>now</em>',
    );
  });

  test('an id used as the name is not pilled twice', () {
    final content = mentionTextContent(
      'hi https://matrix.to/#/@bob:example.org',
    )!;

    expect(
      content['formatted_body'],
      'hi <a href="https://matrix.to/#/@bob:example.org">@bob:example.org</a>',
    );
  });

  test('the user is never mentioned, the replied-to sender always', () {
    final content = mentionTextContent(
      'https://matrix.to/#/@me:example.org and @room',
      ownUserId: '@me:example.org',
      replyTo: '@carol:example.org',
    )!;

    expect(content['m.mentions'], {
      'room': true,
      'user_ids': ['@carol:example.org'],
    });
  });

  test('without a user link the SDK sends the message as usual', () {
    expect(mentionTextContent('just **text**'), isNull);
    expect(mentionTextContent('see https://matrix.to/#/#room:x.org'), isNull);
    expect(
      mentionTextContent('/me waves at https://matrix.to/#/@a:example.org'),
      isNull,
    );
  });

  test('linkedUserIds lists who a message names', () {
    expect(
      linkedUserIds(
        '[A](https://matrix.to/#/@a:example.org) https://matrix.to/#/@b:x.org',
      ),
      ['@a:example.org', '@b:x.org'],
    );
  });
}
