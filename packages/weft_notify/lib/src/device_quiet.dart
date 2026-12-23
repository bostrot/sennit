import 'package:meta/meta.dart';

import 'rules.dart';

/// What the policy says about the whole device: the main switch and quiet
/// hours, for the iOS notification service extension to apply to a push that
/// arrives while Sennit is closed. `DeviceMute` is the same for one chat.
///
/// The window goes over as times of day without an offset. The extension
/// reads them on the phone's clock when the push arrives, so summer time and a
/// flight need nothing from the app. `PushQuiet.swift` applies the rule, held
/// to [evaluateNotification] by the cases both read (`quiet_cases.json`).
@immutable
class DeviceQuiet {
  const DeviceQuiet({this.off = false, this.hours});

  DeviceQuiet.of(NotificationPolicy policy)
    : this(off: !policy.enabled, hours: policy.quietHours);

  /// The main switch is off: no message notifies, not even a mention.
  final bool off;
  final QuietHours? hours;

  /// Whether a mention can change the answer; see `DeviceMute.heedsMentions`.
  bool get heedsMentions => !off && (hours?.allowMentions ?? false);

  /// The fields of `WeftNotificationShare.Directory` this is about.
  Map<String, Object?> toJson() => {
    if (off) 'off': true,
    if (hours case final hours?)
      'quiet': {
        'start': hours.startMinute,
        'end': hours.endMinute,
        'mentions': hours.allowMentions,
        'silent': hours.deliverSilently,
      },
  };
}
