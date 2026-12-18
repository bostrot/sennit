import 'package:test/test.dart';
import 'package:weft_notify/weft_notify.dart';

void main() {
  group('custom notification sounds', () {
    test('a chat plays its own sound, else the one every chat plays', () {
      final policy = NotificationPolicy(sound: 'bell-1a2b3c4d.wav')
          .withChatOverride(
            'a',
            const ChatNotificationOverride(sound: 'ping-00ff00ff.wav'),
          );
      expect(policy.soundFor('a'), 'ping-00ff00ff.wav');
      expect(policy.soundFor('b'), 'bell-1a2b3c4d.wav');
      expect(NotificationPolicy().soundFor('a'), isNull);
      expect(policy.soundsInUse, {'bell-1a2b3c4d.wav', 'ping-00ff00ff.wav'});
    });

    test('sounds survive a round trip through JSON', () {
      final policy = NotificationPolicy(sound: 'bell-1a2b3c4d.wav')
          .withChatOverride(
            'a',
            const ChatNotificationOverride(sound: 'ping-00ff00ff.wav'),
          );
      expect(NotificationPolicy.fromJson(policy.toJson()), policy);
    });

    test('a chat with only a sound keeps its entry', () {
      expect(const ChatNotificationOverride(sound: 'x.wav').isEmpty, isFalse);
      final cleared = const ChatNotificationOverride(
        sound: 'x.wav',
      ).copyWith(sound: null);
      expect(cleared.isEmpty, isTrue);
    });

    test('the sound can be reset to the default', () {
      final policy = NotificationPolicy(sound: 'bell.wav');
      expect(policy.copyWith(sound: null).sound, isNull);
      expect(policy.copyWith(enabled: false).sound, 'bell.wav');
    });

    test('a stored value that is not a plain file name is ignored', () {
      for (final bad in ['../secret', '/etc/passwd', '.hidden', '', 'a b', 3]) {
        expect(
          NotificationPolicy.fromJson({'sound': bad}).sound,
          isNull,
          reason: '$bad',
        );
        expect(
          ChatNotificationOverride.fromJson({'sound': bad})?.sound,
          isNull,
          reason: '$bad',
        );
      }
    });
  });
}
