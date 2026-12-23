import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'label_schedule.dart';
import 'rules.dart';

/// What this device alone mutes about one leg of a chat, in a form that can be
/// evaluated later and elsewhere: by the iOS notification service extension,
/// for a push that arrives while Sennit is closed.
///
/// The homeserver does not know of these mutes and pushes anyway: a mute with
/// an end, a muted network, a label's hours, mentions only. A mute it does
/// know of, `Chat.muted`, is deliberately not here. The server sends nothing
/// for it, and a copy would keep the chat quiet after it was unmuted on
/// another device.
///
/// [silences] agrees with [notificationsOffBy] for such a chat, which a test
/// holds it to; `PushMute.swift` is the same rule once more.
@immutable
class DeviceMute {
  const DeviceMute({
    this.off = false,
    this.muted = false,
    this.until,
    this.hours = const [],
    this.mentionsOnly = false,
    this.mentionsBypass = true,
  });

  /// The network is switched off: not even a mention gets through.
  final bool off;

  /// Muted until it is turned on again.
  final bool muted;

  /// Muted until then.
  final DateTime? until;

  /// The hours of the chat's labels: muted while none is active.
  final List<LabelSchedule> hours;

  /// Only a mention notifies.
  final bool mentionsOnly;

  /// Whether a mention gets through a mute.
  final bool mentionsBypass;

  /// Whether a mention can change the answer, which is when somebody has to
  /// know what the user is called.
  bool get heedsMentions => !off && (mentionsBypass || mentionsOnly);

  /// The mute on [chatId]'s leg on [network], or null when there is none.
  static DeviceMute? of({
    required String chatId,
    required ChatNetwork network,
    required NotificationPolicy policy,
    required DateTime now,
    LabelSchedules? labels,
  }) {
    final override = policy.overrideFor(chatId);
    final until = override.mutedUntil;
    final mute = DeviceMute(
      off: !policy.isNetworkEnabled(network),
      muted: policy.isNetworkMuted(network) || override.muted,
      until: until != null && now.isBefore(until) ? until : null,
      hours: labels?.mutingHours(chatId) ?? const [],
      mentionsOnly: override.mentionsOnly ?? policy.mentionsOnly,
      mentionsBypass: policy.mentionsBypassMute,
    );
    return mute.off ||
            mute.muted ||
            mute.until != null ||
            mute.hours.isNotEmpty ||
            mute.mentionsOnly
        ? mute
        : null;
  }

  /// Whether a message is kept quiet at [now].
  bool silences(DateTime now, {required bool mentioned}) {
    if (off) return true;
    if (!(mentioned && mentionsBypass)) {
      if (muted) return true;
      if (until case final until? when now.isBefore(until)) return true;
      if (hours.isNotEmpty && !hours.any((h) => h.isActiveAt(now))) return true;
    }
    return mentionsOnly && !mentioned;
  }

  /// `WeftNotificationShare.Mute` in `NotificationShare.swift`.
  Map<String, Object?> toJson() => {
    if (off) 'off': true,
    if (muted) 'muted': true,
    'until': ?until?.millisecondsSinceEpoch,
    if (hours.isNotEmpty)
      'hours': [
        for (final h in hours)
          {
            'days': h.days.toList()..sort(),
            'start': h.startMinute,
            'end': h.endMinute,
            'offset': h.offsetMinutes,
          },
      ],
    if (mentionsOnly) 'mentionsOnly': true,
    'mentions': mentionsBypass,
  };
}
