import 'package:test/test.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/fixtures.dart';

/// Work on weekdays, 09:00 → 18:00 in Berlin's winter time (+01:00).
LabelSchedule work({
  bool hide = true,
  bool mute = true,
  int startMinute = 9 * 60,
  int endMinute = 18 * 60,
  Set<int>? days,
}) => LabelSchedule(
  days:
      days ??
      const {
        DateTime.monday,
        DateTime.tuesday,
        DateTime.wednesday,
        DateTime.thursday,
        DateTime.friday,
      },
  startMinute: startMinute,
  endMinute: endMinute,
  offsetMinutes: 60,
  hideOutside: hide,
  muteOutside: mute,
);

/// 2026-01-15 is a Thursday. [hour] is Berlin time.
DateTime thursdayAt(int hour, [int minute = 0]) =>
    DateTime.utc(2026, 1, 15, hour - 1, minute);

void main() {
  group('LabelSchedule.isActiveAt', () {
    test('is on inside the hours on a chosen day, in the stored offset', () {
      final s = work();
      expect(s.isActiveAt(thursdayAt(9)), isTrue);
      expect(s.isActiveAt(thursdayAt(17, 59)), isTrue);
      // The end is exclusive, like quiet hours.
      expect(s.isActiveAt(thursdayAt(18)), isFalse);
      expect(s.isActiveAt(thursdayAt(8, 59)), isFalse);
    });

    test('reads the hours in the stored offset, not the clock zone', () {
      // 08:30 UTC is 09:30 in Berlin: on, although 08:30 is before nine.
      expect(work().isActiveAt(DateTime.utc(2026, 1, 15, 8, 30)), isTrue);
      expect(
        work()
            .copyWith(offsetMinutes: 0)
            .isActiveAt(DateTime.utc(2026, 1, 15, 8, 30)),
        isFalse,
      );
    });

    test('a day not chosen is off all day', () {
      // Saturday 2026-01-17, noon in Berlin.
      expect(work().isActiveAt(DateTime.utc(2026, 1, 17, 11)), isFalse);
    });

    test('the weekday is the local one, not the UTC one', () {
      // Friday 23:30 UTC is Saturday 00:30 in Berlin; an all-Friday label is
      // already off there.
      final friday = work(
        days: const {DateTime.friday},
        startMinute: 0,
        endMinute: 0,
      );
      expect(friday.isActiveAt(DateTime.utc(2026, 1, 16, 22, 30)), isTrue);
      expect(friday.isActiveAt(DateTime.utc(2026, 1, 16, 23, 30)), isFalse);
    });

    test('hours past midnight belong to the day they start on', () {
      // Friday 22:00 → 02:00.
      final late = work(
        days: const {DateTime.friday},
        startMinute: 22 * 60,
        endMinute: 2 * 60,
      );
      // Saturday 01:00 Berlin: still Friday's shift.
      expect(late.isActiveAt(DateTime.utc(2026, 1, 17, 0)), isTrue);
      // Friday 01:00 Berlin belongs to Thursday, which is not chosen.
      expect(late.isActiveAt(DateTime.utc(2026, 1, 16, 0)), isFalse);
      expect(late.isActiveAt(DateTime.utc(2026, 1, 16, 21, 30)), isTrue);
    });

    test('equal start and end is the whole of each chosen day', () {
      final allDay = work(startMinute: 0, endMinute: 0);
      expect(allDay.isActiveAt(thursdayAt(3)), isTrue);
      expect(allDay.isActiveAt(DateTime.utc(2026, 1, 17, 11)), isFalse);
    });

    test('survives a JSON round trip and ignores junk', () {
      final s = work(hide: false);
      expect(LabelSchedule.fromJson(s.toJson()), s);
      expect(LabelSchedule.fromJson('nope'), isNull);
      expect(LabelSchedule.fromJson({'startMinute': 1}), isNull);
      expect(
        LabelSchedule.fromJson({
          'days': [1, 9, 'x'],
          'startMinute': 0,
          'endMinute': 60,
        })?.days,
        {1},
      );
    });
  });

  group('LabelSchedules', () {
    final book = LabelSchedules(
      labelsByChat: {
        'work-chat': {'Work'},
        'both': {'Work', 'Family'},
        'clients': {'Work', 'Clients'},
      },
      schedules: {
        'Work': work(),
        'Clients': work(hide: false, days: const {DateTime.saturday}),
      },
    );
    final evening = thursdayAt(20);

    test('a chat is off when its only label is outside its hours', () {
      expect(book.isHiddenAt('work-chat', evening), isTrue);
      expect(book.isMutedAt('work-chat', evening), isTrue);
      expect(book.isHiddenAt('work-chat', thursdayAt(10)), isFalse);
      expect(book.isMutedAt('work-chat', thursdayAt(10)), isFalse);
    });

    test('a label without hours keeps the chat on', () {
      expect(book.isHiddenAt('both', evening), isFalse);
      expect(book.isMutedAt('both', evening), isFalse);
    });

    test('each choice needs every label to make it', () {
      // Clients mutes but does not hide.
      expect(book.isMutedAt('clients', evening), isTrue);
      expect(book.isHiddenAt('clients', evening), isFalse);
    });

    test('an unlabelled chat is never off', () {
      expect(book.isHiddenAt('other', evening), isFalse);
      expect(LabelSchedules.none.isMutedAt('work-chat', evening), isFalse);
    });

    test('names the labels whose chats leave the inbox', () {
      expect(book.hiddenLabelsAt(evening), {'Work'});
      expect(book.hiddenLabelsAt(thursdayAt(10)), isEmpty);
    });

    test('reads both settings blobs as the app writes them', () {
      final read = LabelSchedules.fromJson(
        labels: {
          'chats': {
            'work-chat': ['Work'],
          },
        },
        schedules: LabelSchedules.schedulesToJson({'Work': work()}),
      );
      expect(read.isMutedAt('work-chat', evening), isTrue);
      expect(
        LabelSchedules.fromJson(labels: null, schedules: null),
        same(LabelSchedules.none),
      );
    });
  });

  group('evaluateNotification', () {
    final id = chat().id;
    LabelSchedules book(LabelSchedule schedule) => LabelSchedules(
      labelsByChat: {
        id: {'Work'},
      },
      schedules: {'Work': schedule},
    );

    NotificationDecision decideAt(
      DateTime at, {
      required LabelSchedules labels,
      String body = 'hello',
      NotificationPolicy? policy,
    }) => evaluateNotification(
      message: msg(body: body, timestamp: at),
      chat: chat(),
      policy: policy ?? NotificationPolicy(),
      now: at,
      lastReadAt: null,
      ownUserIds: ownUserIds,
      ownDisplayNames: ownDisplayNames,
      labels: labels,
    );

    test('outside the hours a muting label suppresses', () {
      expect(
        reasonFor(decideAt(thursdayAt(20), labels: book(work()))),
        NotificationSuppression.labelOffHours,
      );
    });

    test('inside the hours it notifies', () {
      expect(
        decideAt(thursdayAt(10), labels: book(work())),
        const NotifyDecision(),
      );
    });

    test('a label that only hides does not mute', () {
      expect(
        decideAt(thursdayAt(20), labels: book(work(mute: false))).delivers,
        isTrue,
      );
    });

    test('a mention breaks through, as it does a mute', () {
      expect(
        decideAt(thursdayAt(20), labels: book(work()), body: 'Ada, look'),
        const NotifyDecision(mentioned: true),
      );
    });

    test('unless mentions do not break through mutes', () {
      expect(
        reasonFor(
          decideAt(
            thursdayAt(20),
            labels: book(work()),
            body: 'Ada, look',
            policy: NotificationPolicy(mentionsBypassMute: false),
          ),
        ),
        NotificationSuppression.labelOffHours,
      );
    });

    test('a chat muted on its own reads as muted', () {
      expect(
        reasonFor(
          decideAt(
            thursdayAt(20),
            labels: book(work()),
            policy: NotificationPolicy().muteChat(id),
          ),
        ),
        NotificationSuppression.chatMuted,
      );
    });
  });
}
