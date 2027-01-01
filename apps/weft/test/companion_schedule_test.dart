import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:weft/app/stores.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_notices.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

/// A zone's offset at an instant, as the scheduler asks for it.
/// Looked up on each call: the zone database is loaded in `setUpAll`, after
/// the groups are declared.
UtcOffsetAt zone(String name) =>
    (instant) =>
        tz.getLocation(name).timeZone(instant.millisecondsSinceEpoch).offset;

UtcOffsetAt fixed(Duration offset) =>
    (_) => offset;

CompanionMessage said(
  DateTime at, {
  bool ai = false,
  bool reachOut = false,
  String text = 'hi',
}) => CompanionMessage(
  id: '${at.millisecondsSinceEpoch}-$ai',
  fromCompanion: ai,
  text: text,
  at: at,
  reachOut: reachOut,
);

class FakeNotices implements CompanionNotices {
  final shown = <CompanionNotice>[];
  final scheduled = <CompanionNotice>[];
  var cancels = 0;

  @override
  Future<void> show(CompanionNotice notice) async => shown.add(notice);

  @override
  Future<void> schedule(CompanionNotice notice) async => scheduled.add(notice);

  @override
  Future<void> cancel() async => cancels++;
}

void main() {
  tzdata.initializeTimeZones();

  final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  const daily = CompanionSettings(frequency: CompanionFrequency.daily);

  group('quiet hours', () {
    test('a range inside one day', () {
      expect(inQuietHours(13 * 60, 12 * 60, 14 * 60), isTrue);
      expect(inQuietHours(14 * 60, 12 * 60, 14 * 60), isFalse);
      expect(inQuietHours(11 * 60 + 59, 12 * 60, 14 * 60), isFalse);
    });

    test('a range past midnight', () {
      expect(inQuietHours(23 * 60, 21 * 60, 9 * 60), isTrue);
      expect(inQuietHours(0, 21 * 60, 9 * 60), isTrue);
      expect(inQuietHours(8 * 60 + 59, 21 * 60, 9 * 60), isTrue);
      expect(inQuietHours(9 * 60, 21 * 60, 9 * 60), isFalse);
      expect(inQuietHours(15 * 60, 21 * 60, 9 * 60), isFalse);
    });

    test('the same start and end means none', () {
      for (var m = 0; m < 24 * 60; m += 37) {
        expect(inQuietHours(m, 600, 600), isFalse);
      }
    });

    test('a planned time inside them moves to their end, in local time', () {
      // 22:00 in Berlin (UTC+1 in winter) is 21:00 UTC.
      final planned = DateTime.utc(2026, 12, 20, 21);
      final moved = outOfQuietHours(planned, daily, zone('Europe/Berlin'));
      expect(moved, DateTime.utc(2026, 12, 21, 8), reason: '09:00 Berlin');
    });

    test('the same instant is quiet in one zone and not in another', () {
      final at = DateTime.utc(2026, 12, 20, 21); // 22:00 Berlin, 16:00 NYC
      expect(outOfQuietHours(at, daily, zone('Europe/Berlin')), isNot(at));
      expect(outOfQuietHours(at, daily, zone('America/New_York')), at);
      // And Tokyo, at 06:00 the next morning, waits until nine.
      expect(
        outOfQuietHours(at, daily, zone('Asia/Tokyo')),
        DateTime.utc(2026, 12, 21, 0),
      );
    });

    test('the end of the quiet hours holds across a clock change', () {
      // The night Berlin moves to summer time: 29 March 2026, 02:00 → 03:00.
      final planned = DateTime.utc(2026, 3, 28, 23); // 00:00 Berlin, UTC+1
      final moved = outOfQuietHours(planned, daily, zone('Europe/Berlin'));
      // 09:00 summer time is 07:00 UTC.
      expect(moved, DateTime.utc(2026, 3, 29, 7));
    });
  });

  group('when the companion writes first', () {
    final berlin = zone('Europe/Berlin');

    test('never while it is off', () {
      final conversation = [said(DateTime.utc(2026, 12, 1, 10), ai: true)];
      expect(
        nextReachOut(
          enabled: false,
          settings: daily,
          conversation: conversation,
          since: epoch,
          offsetAt: berlin,
        ),
        isNull,
      );
      expect(
        reachOutDue(
          enabled: false,
          settings: daily,
          conversation: conversation,
          since: epoch,
          now: DateTime.utc(2027, 1, 1, 12),
          offsetAt: berlin,
        ),
        isFalse,
        reason: 'a month later is still nothing',
      );
    });

    test('never when set to answer only', () {
      expect(
        nextReachOut(
          enabled: true,
          settings: const CompanionSettings(
            frequency: CompanionFrequency.never,
          ),
          conversation: [said(DateTime.utc(2026, 12, 1, 10))],
          since: epoch,
          offsetAt: berlin,
        ),
        isNull,
      );
    });

    test('after the gap, and within its spread', () {
      final last = DateTime.utc(2026, 12, 20, 11); // noon in Berlin
      for (final frequency in [
        CompanionFrequency.rarely,
        CompanionFrequency.fewTimesAWeek,
        CompanionFrequency.daily,
      ]) {
        final next = nextReachOut(
          enabled: true,
          settings: CompanionSettings(
            frequency: frequency,
            quietStart: 0,
            quietEnd: 0,
          ),
          conversation: [said(last)],
          since: epoch,
          offsetAt: berlin,
        )!;
        final wait = next.difference(last);
        expect(wait >= frequency.gap, isTrue, reason: frequency.name);
        expect(
          wait <= frequency.gap + frequency.spread,
          isTrue,
          reason: frequency.name,
        );
      }
    });

    test('the same plan on every run', () {
      final conversation = [said(DateTime.utc(2026, 12, 20, 11))];
      DateTime? plan() => nextReachOut(
        enabled: true,
        settings: daily,
        conversation: conversation,
        since: epoch,
        offsetAt: berlin,
      );
      expect(plan(), plan());
    });

    test('never inside the quiet hours', () {
      // Every hour of a few days as the last message: the plan never lands
      // between 21:00 and 09:00 local time, in Berlin or in Tokyo.
      for (final offsetAt in [
        berlin,
        zone('Asia/Tokyo'),
        fixed(Duration.zero),
      ]) {
        for (var h = 0; h < 72; h++) {
          final last = DateTime.utc(2026, 12, 18).add(Duration(hours: h));
          final next = nextReachOut(
            enabled: true,
            settings: daily,
            conversation: [said(last)],
            since: epoch,
            offsetAt: offsetAt,
          )!;
          expect(
            inQuietHours(localMinuteOfDay(next, offsetAt), 21 * 60, 9 * 60),
            isFalse,
            reason: 'last at $last',
          );
        }
      }
    });

    test('not due at night even when the time has passed', () {
      final conversation = [said(DateTime.utc(2026, 12, 10, 11))];
      // Ten days on, at 23:00 Berlin.
      final night = DateTime.utc(2026, 12, 20, 22);
      expect(
        reachOutDue(
          enabled: true,
          settings: daily,
          conversation: conversation,
          since: epoch,
          now: night,
          offsetAt: berlin,
        ),
        isFalse,
      );
      // At ten the next morning it is.
      expect(
        reachOutDue(
          enabled: true,
          settings: daily,
          conversation: conversation,
          since: epoch,
          now: DateTime.utc(2026, 12, 21, 9),
          offsetAt: berlin,
        ),
        isTrue,
      );
    });

    test('waits longer after an unanswered message, and stops after two', () {
      final user = said(DateTime.utc(2026, 12, 1, 11));
      final first = said(
        DateTime.utc(2026, 12, 2, 11),
        ai: true,
        reachOut: true,
      );
      final once = nextReachOut(
        enabled: true,
        settings: daily,
        conversation: [user, first],
        since: epoch,
        offsetAt: berlin,
      )!;
      expect(
        once.difference(first.at) >= CompanionFrequency.daily.gap * 2,
        isTrue,
      );
      final second = said(
        DateTime.utc(2026, 12, 4, 11),
        ai: true,
        reachOut: true,
      );
      expect(
        nextReachOut(
          enabled: true,
          settings: daily,
          conversation: [user, first, second],
          since: epoch,
          offsetAt: berlin,
        ),
        isNull,
      );
      // The user answers: it may write again.
      expect(
        nextReachOut(
          enabled: true,
          settings: daily,
          conversation: [user, first, second, said(DateTime.utc(2026, 12, 5))],
          since: epoch,
          offsetAt: berlin,
        ),
        isNotNull,
      );
    });
  });

  group('the service', () {
    late WeftStores stores;
    late FakeNotices notices;
    var on = true;
    var writes = 0;

    setUp(() {
      stores = WeftStores.inMemory();
      notices = FakeNotices();
      on = true;
      writes = 0;
    });
    tearDown(() => stores.dispose());

    CompanionService service({String reply = 'How did the choir go?'}) {
      final s = CompanionService(
        store: stores.settings,
        enabled: () => on,
        write: (conversation, {task, background = false}) async {
          writes++;
          return (
            answer: (
              text: reply,
              remember: <String>[],
              crisis: false,
              fromSennit: false,
              fromOthers: false,
            ),
            failure: null,
          );
        },
        notices: notices,
        words: () => (
          defaultName: 'Robin',
          intro: (name) => 'Hi, I am $name, an AI.',
          noticeTitle: (name) => '$name (AI)',
          hiddenBody: 'New message',
        ),
        offsetAt: zone('Europe/Berlin'),
        typingTime: (_) => Duration.zero,
      );
      addTearDown(s.dispose);
      return s;
    }

    group('after a restored backup', () {
      void restoreConversation(List<CompanionMessage> messages) =>
          stores.settings.setJson(kCompanionConversationKey, {
            'messages': [for (final m in messages) m.toJson()],
          });

      test('shows what was restored and does not write over it', () async {
        final now = DateTime.utc(2026, 12, 20, 12);
        await withClock(Clock.fixed(now), () async {
          final s = service();
          await s.switched();
          final before = now.subtract(const Duration(days: 3));
          restoreConversation([said(before, text: 'From the old phone')]);
          await s.restored();
          expect(
            s.snapshot.conversation.map((m) => m.text),
            contains('From the old phone'),
          );

          await s.send('And one more');
          final stored =
              '${stores.settings.getJson(kCompanionConversationKey)}';
          expect(stored, contains('From the old phone'));
          expect(stored, contains('And one more'));
        });
      });

      test('a message the other phone had prepared is taken back', () async {
        final now = DateTime.utc(2026, 12, 20, 12);
        await withClock(Clock.fixed(now), () async {
          on = false;
          final s = service();
          restoreConversation([
            said(now.subtract(const Duration(hours: 1))),
            said(
              now.add(const Duration(hours: 5)),
              ai: true,
              reachOut: true,
              text: 'Prepared there',
            ),
          ]);
          await s.restored();
          expect(s.prepared, isNull);
          expect(
            '${stores.settings.getJson(kCompanionConversationKey)}',
            isNot(contains('Prepared there')),
          );
          expect(notices.scheduled, isEmpty);
        });
      });
    });

    test('off: nothing is written, queued or shown', () async {
      on = false;
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
        final s = service();
        await s.switched();
        await s.plan();
        expect(s.snapshot.conversation, isEmpty);
        expect(writes, 0);
        expect(notices.scheduled, isEmpty);
        expect(notices.shown, isEmpty);
      });
    });

    test(
      'on: it introduces itself as an AI and prepares the next one',
      () async {
        final s = withClock(
          Clock.fixed(DateTime.utc(2026, 12, 20, 10)),
          () => service(),
        );
        await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
          await s.switched();
        });
        expect(s.snapshot.conversation.single.kind, CompanionMessageKind.intro);
        // Nothing is due within a day and a half of the introduction with
        // "a few times a week": nothing written yet.
        expect(writes, 0);
        await withClock(Clock.fixed(DateTime.utc(2026, 12, 22, 6)), () async {
          await s.plan();
        });
        expect(writes, 1);
        final queued = notices.scheduled.single;
        expect(queued.title, 'Robin (AI)');
        expect(queued.body, 'How did the choir go?');
        // Not in the conversation until its time.
        await withClock(Clock.fixed(DateTime.utc(2026, 12, 22, 6)), () async {
          expect(s.snapshot.conversation, hasLength(1));
          expect(s.prepared, isNotNull);
        });
        await withClock(Clock.fixed(queued.at!), () async {
          expect(s.snapshot.conversation, hasLength(2));
          expect(s.snapshot.conversation.last.reachOut, isTrue);
        });
      },
    );

    test('switching off takes back what was prepared', () async {
      final now = DateTime.utc(2026, 12, 22, 6);
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
        final s = service();
        await s.switched();
        await withClock(Clock.fixed(now), () async {
          await s.plan();
          expect(s.prepared, isNotNull);
          on = false;
          await s.switched();
          expect(s.prepared, isNull);
          expect(notices.cancels, greaterThan(0));
          // And nothing new while it stays off.
          final before = writes;
          await s.plan();
          expect(writes, before);
        });
      });
    });

    test('the user writing first takes back what was prepared', () async {
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
        final s = service(reply: 'Lovely to hear from you.');
        await s.switched();
        await withClock(Clock.fixed(DateTime.utc(2026, 12, 22, 6)), () async {
          await s.plan();
          expect(s.prepared, isNotNull);
          await s.send('Hello there');
          expect(s.snapshot.conversation.where((m) => m.reachOut), isEmpty);
          expect(s.snapshot.conversation.last.text, 'Lovely to hear from you.');
        });
      });
    });

    test('deleting its last message does not make it write at once', () async {
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
        final s = service(reply: 'Lovely to hear from you.');
        await s.switched();
        await s.send('Hello there');
        // Long after the next message would be due, counted from the greeting.
        await withClock(Clock.fixed(DateTime.utc(2027, 1, 20, 10)), () async {
          final before = writes;
          for (final m in s.snapshot.conversation) {
            await s.deleteMessage(m.id);
          }
          expect(
            s.snapshot.conversation.single.kind,
            CompanionMessageKind.intro,
          );
          expect(writes, before);
          expect(s.prepared, isNull);
        });
      });
    });

    test('the conversation is kept on this device only', () async {
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 20, 10)), () async {
        final s = service();
        await s.switched();
        await s.send('Hello');
      });
      expect(stores.settings.getJson(kCompanionConversationKey), isNotNull);
      // None of it is shared with the user's other devices, let alone
      // anywhere else.
      for (final key in [
        kCompanionEnabledKey,
        kCompanionSettingsKey,
        kCompanionConversationKey,
        kCompanionMemoryKey,
        kCompanionReadKey,
      ]) {
        expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
      }
    });
  });

  test('the reach-out instruction never asks for a reply', () {
    final task = companionReachOutTask(
      when: companionWhenPhrase(DateTime.utc(2026, 12, 21, 10)),
      hasHistory: true,
    );
    expect(task, contains('Monday morning'));
    expect(task, contains('never ask them to reply'));
  });
}
