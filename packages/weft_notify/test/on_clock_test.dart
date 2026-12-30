import 'package:test/test.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/fixtures.dart';

/// Quiet hours set in winter, read once the clocks have moved.
void main() {
  final policy = NotificationPolicy(
    quietHours: nightly(offsetMinutes: 60, deliverSilently: true),
  );

  test('quiet hours end at the same time of day in summer', () {
    // 07:30 in summer, an hour earlier by the clock of the day they were set.
    final morning = DateTime.utc(2026, 7, 1, 5, 30);
    expect(policy.quietHours!.isActiveAt(morning), isTrue);
    final summer = policy.onClock(const Duration(hours: 2)).quietHours!;
    expect(summer.isActiveAt(morning), isFalse);
    expect(summer.isActiveAt(DateTime.utc(2026, 7, 1, 20, 30)), isTrue);
    expect(summer.deliverSilently, isTrue);
  });

  test(
    'a policy on this clock already, or without quiet hours, is as it was',
    () {
      expect(policy.onClock(const Duration(hours: 1)), same(policy));
      final none = NotificationPolicy();
      expect(none.onClock(const Duration(hours: 5)), same(none));
    },
  );
}
