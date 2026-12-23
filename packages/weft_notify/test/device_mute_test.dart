import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

/// The mutes an iPhone applies while Sennit is closed must be the ones Sennit
/// applies while it runs.
void main() {
  const chat = Chat(
    id: 'c',
    title: 'Forum',
    sources: [ChatSource(roomId: '!r', network: ChatNetwork.telegram)],
  );
  final now = DateTime.utc(2026, 12, 23, 12);
  final labels = LabelSchedules(
    labelsByChat: const {
      'c': {'Work'},
    },
    schedules: {'Work': LabelSchedule()},
  );

  final base = [
    NotificationPolicy(),
    NotificationPolicy(mentionsOnly: true),
    NotificationPolicy(mutedNetworks: const {ChatNetwork.telegram}),
    NotificationPolicy(disabledNetworks: const {ChatNetwork.telegram}),
  ];
  final policies = [
    for (final policy in base)
      for (final bypass in [true, false])
        for (final chatPolicy in [
          policy,
          policy.muteChat('c'),
          policy.muteChat('c', until: now.add(const Duration(hours: 1))),
          policy.withChatOverride(
            'c',
            const ChatNotificationOverride(mentionsOnly: false),
          ),
        ])
          chatPolicy.copyWith(mentionsBypassMute: bypass),
  ];

  test('agrees with the rule the app decides by, now and later', () {
    for (final policy in policies) {
      for (final book in [null, labels]) {
        final mute = DeviceMute.of(
          chatId: 'c',
          network: ChatNetwork.telegram,
          policy: policy,
          now: now,
          labels: book,
        );
        // At once, after the timed mute, in the night and on a Saturday.
        for (final hours in [0, 1, 14, 72]) {
          final at = now.add(Duration(hours: hours));
          for (final mentioned in [true, false]) {
            expect(
              mute?.silences(at, mentioned: mentioned) ?? false,
              notificationsOffBy(
                    chat: chat,
                    source: chat.sources.single,
                    network: ChatNetwork.telegram,
                    policy: policy,
                    now: at,
                    labels: book,
                    mentioned: mentioned,
                    mentionsBypassMute: policy.mentionsBypassMute,
                  ) !=
                  null,
              reason: '$policy, labels: $book, at $at, mentioned: $mentioned',
            );
          }
        }
      }
    }
  });

  test('a mute that has run out is none', () {
    expect(
      DeviceMute.of(
        chatId: 'c',
        network: ChatNetwork.telegram,
        policy: NotificationPolicy().muteChat('c', until: now),
        now: now,
      ),
      isNull,
    );
  });

  test('is written the way the extension reads it', () {
    final mute = DeviceMute(
      off: true,
      muted: true,
      until: now,
      hours: [
        LabelSchedule(days: const {1, 5}, offsetMinutes: 60),
      ],
      mentionsOnly: true,
      mentionsBypass: false,
    );
    expect(mute.toJson(), {
      'off': true,
      'muted': true,
      'until': now.millisecondsSinceEpoch,
      'hours': [
        {
          'days': [1, 5],
          'start': 540,
          'end': 1080,
          'offset': 60,
        },
      ],
      'mentionsOnly': true,
      'mentions': false,
    });
  });
}
