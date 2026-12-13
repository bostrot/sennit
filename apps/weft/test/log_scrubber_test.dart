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
}
