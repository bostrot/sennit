import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/diagnostics/log_scrubber.dart';

void main() {
  group('scrubLogLine removes', () {
    test('Matrix user, room, alias and event ids', () {
      final out = scrubLogLine(
        'weft: send to !AbCdEf:example.org by @alice:matrix.example.com '
        r'in #team:example.org failed for $Hn3kR9-vZqW_8xYtP0aLm2bC4dE6fG8hJ',
      );
      expect(out, isNot(contains('alice')));
      expect(out, isNot(contains('AbCdEf')));
      expect(out, isNot(contains('team')));
      expect(out, isNot(contains('example')));
      expect(out, isNot(contains('Hn3kR9')));
      expect(out, contains('@<user>'));
      expect(out, contains('!<room>'));
      expect(out, contains('#<alias>'));
      expect(out, contains(r'$<event>'));
    });

    test('ids percent-encoded in an API path, and the host', () {
      final out = scrubLogLine(
        'PUT https://matrix.private.home/_matrix/client/v3/rooms/'
        '%21abc%3Aprivate.home/send/m.room.message/123?access_token=xyz',
      );
      expect(out, isNot(contains('private.home')));
      expect(out, isNot(contains('abc')));
      expect(out, isNot(contains('xyz')));
      expect(out, contains('/_matrix/client/v3/rooms/'));
    });

    test('tokens and secrets', () {
      // Fake values, put together at run time so secret scanners do not
      // mistake the fixture for a real credential.
      final access = ['sy', 't_', 'FAKE', '_not_a_real_token'].join();
      final refresh = ['sy', 'r_', 'FAKE', '_refresh'].join();
      final scheme = ['Bear', 'er'].join();
      final out = scrubLogLine(
        'Authorization: $scheme $access '
        'refresh $refresh {"access_token": "secretvalue1", '
        '"recovery_key": "EsTc 1234 abcd"}',
      );
      expect(out, isNot(contains('syt_')));
      expect(out, isNot(contains('syr_')));
      expect(out, isNot(contains('FAKE')));
      expect(out, isNot(contains('secretvalue1')));
      expect(out, isNot(contains('EsTc')));
    });

    test('message bodies in JSON and Dart maps', () {
      final json = scrubLogLine(
        r'{"type":"m.room.message","content":{"body":"meet at 5, \"ok\"?",'
        '"msgtype":"m.text"}}',
      );
      expect(json, isNot(contains('meet at')));
      expect(json, contains('m.text'));
      final map = scrubLogLine(
        '{content: {body: Hello, how are you, msgtype: m.text}, '
        'displayname: Alice Smith}',
      );
      expect(map, isNot(contains('Hello')));
      expect(map, isNot(contains('how are you')));
      expect(map, isNot(contains('Alice')));
      expect(map, contains('msgtype: m.text'));
    });

    test('e-mail addresses and phone numbers', () {
      final out = scrubLogLine(
        'invite jane.doe+x@mail.example.de and +49 151 23456789, '
        'sms:+4915123456789 or 4915123456789@s.whatsapp.net, tel:+1555123',
      );
      expect(out, isNot(contains('jane')));
      expect(out, isNot(contains('23456789')));
      expect(out, isNot(contains('1555123')));
    });

    test('keys and other random blobs', () {
      final out = scrubLogLine(
        'megolm key 9Xk2Lp3Qr8Zt5Vw1Ny7Bm4Hc6Jd0Fg2Ks9Pa3Re5Tu imported, '
        'sha 0123456789abcdef0123456789abcdef',
      );
      expect(out, isNot(contains('9Xk2Lp3')));
      expect(out, isNot(contains('0123456789abcdef')));
    });

    test('device paths and attachment names', () {
      final out = scrubLogLine(
        'upload /data/user/0/com.bostrot.weft/cache/IMG_20261213.jpg failed; '
        'retry Holiday photo.png and file:///Users/jane/Downloads/x.pdf',
      );
      expect(out, isNot(contains('com.bostrot')));
      expect(out, isNot(contains('IMG_')));
      expect(out, isNot(contains('Holiday photo')));
      expect(out, isNot(contains('jane')));
    });

    test("Sennit's own chat ids", () {
      final out = scrubLogLine('open merged:contact-42 and sms:thread:17');
      expect(out, isNot(contains('contact-42')));
      expect(out, isNot(contains('17')));
    });

    test('IP addresses', () {
      expect(scrubLogLine('connect 192.168.1.20 failed'), contains('<ip>'));
    });
  });

  group('scrubLogLine keeps', () {
    test('stack frames', () {
      const frame =
          '#0      SyncLoop._run (package:weft/services/notifications/'
          'background_sync.dart:212:7)\n'
          '#1      _rootRunUnary (dart:async/zone.dart:1525:13)';
      expect(scrubLogLine(frame), frame);
    });

    test('ordinary error text, versions and times', () {
      const line =
          'weft: sync failed: SocketException: Connection refused, '
          'version 1.0.34 at 2026-12-13 20:00:39 took 1500 ms';
      expect(scrubLogLine(line), line);
    });

    test('a short line', () {
      expect(
        scrubLogLine('weft: push woke the daemon'),
        'weft: push woke the daemon',
      );
    });
  });

  test('cuts a very long entry', () {
    final out = scrubLogLine('x ' * 20000);
    expect(out.length, lessThanOrEqualTo(kMaxLogEntryLength + 2));
  });

  group('no user content survives in', () {
    // Synthetic lines in the shape the app and the SDK write; none comes
    // from a real log.
    const secrets = [
      'Klara',
      'Bahnhof',
      'dinner',
      'pizza',
      'Lisbon',
      'Mama',
      'Grandma',
      'quarterly',
      'holiday',
    ];

    void expectClean(String out) {
      for (final word in secrets) {
        expect(out, isNot(contains(word)), reason: out);
      }
    }

    test('a smart replies line that quotes the model', () {
      final out = scrubLogLine(
        'weft: smart replies: nothing usable in "Sure Klara, dinner at the '
        'Bahnhof at 8? I can bring pizza."',
      );
      expectClean(out);
      expect(out, contains('weft: smart replies: nothing usable in'));
    });

    test('model output in curly, low and guillemet quotes', () {
      final out = scrubLogLine(
        'reply “Klara says dinner” and „Bahnhof um acht“ or «pizza ce soir»',
      );
      expectClean(out);
    });

    test('a memory update and learn facts line with fact text', () {
      expectClean(
        scrubLogLine(
          'weft: memory update: 12 lines sent, adds ["Klara moved to Lisbon", '
          '"Mama likes pizza"], finish stop',
        ),
      );
      expectClean(
        scrubLogLine(
          "weft: learn facts: 40 messages loaded, 12 sent, 'Grandma turns 90 "
          "in quarterly review', 1 changed",
        ),
      );
    });

    test('an exception that quotes the text it could not parse', () {
      final out = scrubLogLine(
        'weft: smart replies failed: FormatException: Unexpected character '
        '(at character 1)\n'
        'Sure Klara, dinner at the Bahnhof works\n'
        '^\n'
        '\n'
        '#0      _ChunkedJsonParser.fail (dart:convert-patch/convert_patch.dart:1463:5)\n'
        '#1      parseSmartReplies (package:weft/services/ai/smart_replies.dart:120:7)',
      );
      expectClean(out);
      expect(out, contains('FormatException: Unexpected character'));
      expect(out, contains('(at character 1)'));
      expect(
        out,
        contains(
          '#1      parseSmartReplies '
          '(package:weft/services/ai/smart_replies.dart:120:7)',
        ),
      );
    });

    test('an exception with a message body from the server', () {
      final out = scrubLogLine(
        'weft: send failed: MatrixException: M_FORBIDDEN: event '
        '{"type":"m.room.message","content":{"msgtype":"m.text",'
        '"body":"holiday photos for Mama"}} was refused in '
        '!AbCdEfGhIjKlMnOpQrSt by @klara:example.org',
      );
      expectClean(out);
      expect(out, contains('M_FORBIDDEN'));
      expect(out, contains('"type"'));
      expect(out, contains('"m.room.message"'));
      expect(out, contains('!<room>'));
      expect(out, contains('@<user>'));
    });

    test('an SDK line naming a room and a media file', () {
      final out = scrubLogLine(
        'Room "Klara & Mama" state: avatar '
        'mxc://example.org/AbCdEf from https://media.example.org/x/y.jpg',
      );
      expectClean(out);
      expect(out, contains('mxc://<media>'));
      expect(out, contains('https://<host>/<path>'));
    });

    test('the SDK naming the account it signed in as', () {
      final out = scrubLogLine(
        'Successfully connected as alicesmith with https://matrix.example.org',
      );
      expect(out, isNot(contains('alicesmith')));
      expect(out, 'Successfully connected as <user> with https://<host>');
    });
  });

  group('the quote rule keeps', () {
    test('Dart type names in a type error', () {
      const line =
          "type 'Null' is not a subtype of type 'Map<String, dynamic>' "
          'in type cast';
      expect(scrubLogLine(line), line);
    });

    test("an apostrophe in ordinary text", () {
      const line = "weft: could not remove this device's pusher, it's gone";
      expect(scrubLogLine(line), line);
    });

    test('short quoted words and error codes', () {
      const line = 'weft: answered "ok" with "M_LIMIT_EXCEEDED"';
      expect(scrubLogLine(line), line);
    });
  });

  group('describeForLog', () {
    test('says the length and the shape, not the words', () {
      expect(describeForLog('Sure Klara, dinner at 8?'), '24 chars, not JSON');
      expect(
        describeForLog('{"replies": []}'),
        '15 chars, JSON object, 1 keys',
      );
      expect(describeForLog('["a", "b"]'), '10 chars, JSON list of 2');
      expect(describeForLog('```json\n{'), '9 chars, not JSON, fenced');
      expect(describeForLog('  '), 'empty');
      expect(describeForLog(null), 'no text');
    });
  });

  group('describeFileForLog', () {
    test('keeps only the kind of file', () {
      expect(describeFileForLog('/tmp/Klara holiday.JPG'), '<file>.jpg');
      expect(describeFileForLog('notes'), '<file>');
      expect(describeFileForLog(null), '<file>');
    });
  });
}
