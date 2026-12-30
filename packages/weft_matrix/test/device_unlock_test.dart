import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// When a confirmed device asks for the account's secrets, how often, and what
/// it does once they are there. The real devices are in
/// `apps/weft/integration_test/second_device_test.dart`.
void main() {
  late _Account account;
  late DeviceUnlock unlock;
  late int arrivals;

  void run(void Function(FakeAsync time) body) => fakeAsync((time) {
    account = _Account(time);
    unlock = DeviceUnlock(account, gap: Duration.zero);
    arrivals = 0;
    unlock.arrivals.listen((_) => arrivals++);
    body(time);
    unlock.dispose();
    time.flushMicrotasks();
  });

  test('asks at once, then less and less often, and goes on', () {
    run((time) {
      account.now = UnlockStanding.missing;
      unlock.check();
      time.elapse(const Duration(hours: 1));
      expect(unlock.waiting.value, isTrue);
      expect(account.asked.take(6), [
        Duration.zero,
        const Duration(seconds: 3),
        const Duration(seconds: 13),
        const Duration(seconds: 43),
        const Duration(seconds: 163),
        const Duration(seconds: 763),
      ]);
      expect(account.asked.length, inInclusiveRange(7, 12));
    });
  });

  test('opens the messages once the secrets have come, and stops', () {
    run((time) {
      account.now = UnlockStanding.missing;
      unlock.check();
      time.elapse(const Duration(seconds: 1));
      account.now = UnlockStanding.complete;
      unlock.check();
      time.elapse(const Duration(hours: 1));
      expect(unlock.waiting.value, isFalse);
      expect(account.asked, [Duration.zero]);
      expect((arrivals, account.opened), (1, 1));
    });
  });

  test('sees them arrive even when it never had to wait', () {
    run((time) {
      unlock.check();
      time.flushMicrotasks();
      account.now = UnlockStanding.complete;
      unlock.check();
      time.flushMicrotasks();
      expect((arrivals, account.opened), (1, 1));
    });
  });

  test('a device that had them all along does nothing', () {
    run((time) {
      account.now = UnlockStanding.complete;
      unlock
        ..check()
        ..check();
      time.elapse(const Duration(minutes: 1));
      expect((arrivals, account.opened), (0, 0));
      expect(account.asked, isEmpty);
    });
  });

  test('an unconfirmed device asks nobody', () {
    run((time) {
      unlock.check();
      time.elapse(const Duration(hours: 1));
      expect(account.asked, isEmpty);
      expect(unlock.waiting.value, isFalse);
    });
  });

  test('tries again for messages the server could not be asked about', () {
    run((time) {
      account
        ..now = UnlockStanding.missing
        ..failures = 2;
      unlock.check();
      time.flushMicrotasks();
      account.now = UnlockStanding.complete;
      unlock.check();
      time.elapse(const Duration(minutes: 1));
      expect(account.opened, 3);
      expect(arrivals, 1);
    });
  });

  test('a question that could not be sent is asked again', () {
    run((time) {
      account
        ..now = UnlockStanding.missing
        ..offline = true;
      unlock.check();
      time.elapse(const Duration(seconds: 1));
      expect(unlock.waiting.value, isTrue);
      account.offline = false;
      time.elapse(const Duration(seconds: 3));
      expect(account.asked, hasLength(2));
    });
  });
}

class _Account implements UnlockAccount {
  _Account(this._time);

  final FakeAsync _time;
  UnlockStanding now = UnlockStanding.nothing;
  bool offline = false;
  int failures = 0;
  int opened = 0;
  final asked = <Duration>[];

  @override
  Future<UnlockStanding> standing() async => now;

  @override
  Future<void> ask() async {
    asked.add(_time.elapsed);
    if (offline) throw StateError('offline');
  }

  @override
  Future<bool> openMessages() async => ++opened > failures;
}
