import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:weft/app/stores.dart';
import 'package:weft/services/occasions/occasion_notices.dart';
import 'package:weft/services/occasions/occasion_service.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  setUpAll(tzdata.initializeTimeZones);

  const anna = OccasionTarget(
    chatId: '!anna:example.org',
    birthday: YearlyDate(3, 14, year: 1990),
  );
  const settings = OccasionSettings();

  group('YearlyDate', () {
    test('reads and writes both forms', () {
      expect(
        YearlyDate.parse('1990-03-14'),
        const YearlyDate(3, 14, year: 1990),
      );
      expect(YearlyDate.parse('--03-14'), const YearlyDate(3, 14));
      expect(const YearlyDate(3, 4).encode(), '--03-04');
      expect(const YearlyDate(3, 4, year: 1990).encode(), '1990-03-04');
    });

    test('refuses days that do not exist', () {
      expect(YearlyDate.parse('--02-30'), isNull);
      expect(YearlyDate.parse('--04-31'), isNull);
      expect(YearlyDate.parse('1990-02-29'), isNull, reason: 'not a leap year');
      expect(YearlyDate.parse('--13-01'), isNull);
      expect(YearlyDate.parse('soon'), isNull);
    });

    test('February 29 is a birthday, on the 28th in other years', () {
      final leapling = YearlyDate.parse('2000-02-29')!;
      expect(leapling.dayIn(2028), (2, 29));
      expect(leapling.dayIn(2027), (2, 28));
      expect(leapling.dayIn(2100), (2, 28), reason: '2100 is no leap year');
      expect(leapling.ageIn(2027), 27);
    });
  });

  group('planOccasions', () {
    test('nothing before the set time, then once', () {
      final early = planOccasions(
        now: DateTime(2027, 3, 14, 8, 59),
        settings: settings,
        targets: [anna],
      );
      expect(early.due, isEmpty);
      expect(early.next?.day, const CalendarDay(2027, 3, 14));
      expect(early.next?.minuteOfDay, 9 * 60);

      final onTime = planOccasions(
        now: DateTime(2027, 3, 14, 9),
        settings: settings,
        targets: [anna],
      );
      expect(onTime.due, hasLength(1));
      expect(onTime.due.single.kind, OccasionKind.birthday);
      expect(onTime.due.single.age, 37);
      expect(onTime.due.single.send, isFalse, reason: 'a draft by default');
      expect(onTime.next?.day, const CalendarDay(2028, 3, 14));

      final again = planOccasions(
        now: DateTime(2027, 3, 14, 9, 5),
        settings: settings,
        targets: [anna],
        handled: {onTime.due.single.key},
      );
      expect(again.due, isEmpty, reason: 'prepared once per day');
    });

    test('a leapling is greeted on February 28 outside leap years', () {
      const leapling = OccasionTarget(
        chatId: 'leap',
        birthday: YearlyDate(2, 29),
      );
      List<DueOccasion> on(DateTime now) =>
          planOccasions(now: now, settings: settings, targets: [leapling]).due;
      expect(on(DateTime(2027, 2, 28, 10)), hasLength(1));
      expect(on(DateTime(2027, 3, 1, 10)), isEmpty);
      expect(on(DateTime(2028, 2, 28, 10)), isEmpty);
      expect(on(DateTime(2028, 2, 29, 10)), hasLength(1));
      final next = planOccasions(
        now: DateTime(2027, 3, 1, 10),
        settings: settings,
        targets: [leapling],
      ).next;
      expect(next?.day, const CalendarDay(2028, 2, 29));
    });

    test('the set time is the user’s local time, wherever they are', () {
      final berlin = tz.getLocation('Europe/Berlin');
      final newYork = tz.getLocation('America/New_York');
      final tokyo = tz.getLocation('Asia/Tokyo');
      // 08:30 UTC on the birthday: 09:30 in Berlin, 03:30 in New York, 17:30
      // in Tokyo.
      final instant = DateTime.utc(2027, 3, 14, 8, 30);
      bool due(tz.Location where) => planOccasions(
        now: tz.TZDateTime.from(instant, where),
        settings: settings,
        targets: [anna],
      ).due.isNotEmpty;
      expect(due(berlin), isTrue);
      expect(due(newYork), isFalse, reason: 'still the night before 09:00');
      expect(due(tokyo), isTrue);
      // 23:30 UTC on the 14th is already the 15th in Tokyo: the day is over
      // there, and nothing is due.
      expect(
        planOccasions(
          now: tz.TZDateTime.from(DateTime.utc(2027, 3, 14, 23, 30), tokyo),
          settings: settings,
          targets: [anna],
        ).due,
        isEmpty,
      );
    });

    test('a flight across zones does not prepare it twice', () {
      final first = planOccasions(
        now: tz.TZDateTime.from(
          DateTime.utc(2027, 3, 14, 8, 30),
          tz.getLocation('Europe/Berlin'),
        ),
        settings: settings,
        targets: [anna],
      ).due.single;
      // Landed in New York, where it is 09:30 on the same day.
      final landed = planOccasions(
        now: tz.TZDateTime.from(
          DateTime.utc(2027, 3, 14, 13, 30),
          tz.getLocation('America/New_York'),
        ),
        settings: settings,
        targets: [anna],
        handled: {first.key},
      );
      expect(landed.due, isEmpty);
    });

    test('the day clocks change still prepares at the set time', () {
      final berlin = tz.getLocation('Europe/Berlin');
      // Summer time began at 02:00 on 28 March 2027.
      const target = OccasionTarget(chatId: 'dst', birthday: YearlyDate(3, 28));
      bool dueAt(int hourUtc) => planOccasions(
        now: tz.TZDateTime.from(DateTime.utc(2027, 3, 28, hourUtc), berlin),
        settings: settings,
        targets: [target],
      ).due.isNotEmpty;
      expect(dueAt(6), isFalse, reason: '08:00 summer time');
      expect(dueAt(7), isTrue, reason: '09:00 summer time');
    });

    test('a missed set time is caught up once the same day, never sent', () {
      const auto = OccasionTarget(
        chatId: '!anna:example.org',
        birthday: YearlyDate(3, 14),
        autoSend: true,
      );
      final within = planOccasions(
        now: DateTime(2027, 3, 14, 9, 45),
        settings: settings,
        targets: [auto],
      ).due.single;
      expect(within.send, isTrue, reason: 'within the grace');

      final late = planOccasions(
        now: DateTime(2027, 3, 14, 18),
        settings: settings,
        targets: [auto],
      ).due.single;
      expect(late.send, isFalse, reason: 'caught up as a draft, never sent');

      final nextDay = planOccasions(
        now: DateTime(2027, 3, 15, 0, 5),
        settings: settings.copyWith(minuteOfDay: 0),
        targets: [auto],
      );
      expect(nextDay.due, isEmpty, reason: 'yesterday is not caught up');
    });

    test('holidays only for the chosen chats, and only once chosen', () {
      const group = OccasionTarget(chatId: 'family', holidays: true);
      const other = OccasionTarget(chatId: 'work');
      final christmas = DateTime(2026, 12, 25, 10);
      expect(
        planOccasions(
          now: christmas,
          settings: settings,
          targets: [group, other],
        ).due,
        isEmpty,
        reason: 'no holiday is on until the user picks it',
      );
      final due = planOccasions(
        now: christmas,
        settings: settings.copyWith(holidays: {Holiday.christmas}),
        targets: [group, other],
      ).due;
      expect(due.map((d) => d.chatId), ['family']);
      expect(due.single.holiday, Holiday.christmas);
      final newYear = planOccasions(
        now: DateTime(2027, 1, 1, 9),
        settings: settings.copyWith(holidays: {Holiday.newYear}),
        targets: [group],
      ).due;
      expect(newYear.single.holiday, Holiday.newYear);
    });

    test('nothing at all while switched off', () {
      final plan = planOccasions(
        now: DateTime(2027, 3, 14, 10),
        settings: settings.copyWith(enabled: false),
        targets: [anna],
      );
      expect(plan.due, isEmpty);
      expect(plan.next, isNull);
    });
  });

  test('upcoming birthdays are listed soonest first, across the new year', () {
    final list = upcomingBirthdays(
      today: const CalendarDay(2026, 12, 20),
      targets: const [
        OccasionTarget(chatId: 'b', birthday: YearlyDate(1, 5, year: 1996)),
        OccasionTarget(chatId: 'a', birthday: YearlyDate(12, 20)),
        OccasionTarget(chatId: 'c', birthday: YearlyDate(6, 1)),
      ],
    );
    expect(list.map((e) => e.chatId), ['a', 'b']);
    expect(list[1].day, const CalendarDay(2027, 1, 5));
    expect(list[1].age, 31);
  });

  test('a birthday nobody agreed to is a draft, a holiday still goes', () {
    OccasionPlan plan({required bool confirmed}) => planOccasions(
      now: DateTime(2026, 12, 25, 9, 5),
      settings: const OccasionSettings(holidays: {Holiday.christmas}),
      targets: [
        OccasionTarget(
          chatId: 'a',
          birthday: const YearlyDate(12, 25),
          holidays: true,
          autoSend: true,
          sendBirthday: confirmed,
        ),
      ],
    );
    Map<OccasionKind, bool> sends(OccasionPlan plan) => {
      for (final due in plan.due) due.kind: due.send,
    };
    expect(sends(plan(confirmed: false)), {
      OccasionKind.birthday: false,
      OccasionKind.holiday: true,
    });
    expect(sends(plan(confirmed: true)), {
      OccasionKind.birthday: true,
      OccasionKind.holiday: true,
    });
  });

  test('one person is greeted once a year, in whichever chat', () {
    OccasionPlan plan(CalendarDay greeted, {String chat = 'b'}) =>
        planOccasions(
          now: DateTime(2026, 12, 21, 9, 5),
          settings: const OccasionSettings(),
          targets: const [
            OccasionTarget(
              chatId: 'a',
              birthday: YearlyDate(12, 21),
              autoSend: true,
              samePerson: {'a', 'b'},
            ),
          ],
          handled: {occasionKey(chat, OccasionKind.birthday, greeted)},
        );
    // Today, in the other chat: done.
    expect(plan(const CalendarDay(2026, 12, 21)).due, isEmpty);
    // Yesterday, before the date was corrected: not by itself again.
    expect(plan(const CalendarDay(2026, 12, 20)).due.single.send, isFalse);
    // Last year's, and somebody else's, do not count.
    expect(plan(const CalendarDay(2025, 12, 21)).due.single.send, isTrue);
    expect(
      plan(const CalendarDay(2026, 12, 21), chat: 'c').due.single.send,
      isTrue,
    );
  });

  group('settings', () {
    test('survive a round trip and ignore what they do not know', () {
      final s = const OccasionSettings()
          .copyWith(
            minuteOfDay: 8 * 60 + 30,
            autoSend: true,
            holidays: {Holiday.newYear},
            holidayChats: {'family'},
          )
          .withChatAutoSend('anna', on: false)
          .withTemplate(OccasionKind.birthday, text: 'Alles Gute, {name}!');
      final back = OccasionSettings.fromJson({
        ...s.toJson(),
        'holidays': ['new_year', 'midsummer'],
      });
      expect(back, s);
      expect(back.sendsAutomatically('anna'), isFalse);
      expect(back.sendsAutomatically('ben'), isTrue);
      expect(back.templateFor(OccasionKind.birthday), 'Alles Gute, {name}!');
      expect(
        back
            .withTemplate(OccasionKind.birthday)
            .templateFor(OccasionKind.birthday),
        isNull,
      );
    });

    test('templates fill in the name, or leave it out cleanly', () {
      expect(
        fillGreetingTemplate('Happy birthday, {name}! 🎂', name: 'Anna'),
        'Happy birthday, Anna! 🎂',
      );
      expect(
        fillGreetingTemplate('Happy birthday, {name}! 🎂'),
        'Happy birthday! 🎂',
      );
      expect(fillGreetingTemplate('{name}，生日快乐！'), '生日快乐！');
      expect(
        fillGreetingTemplate('عيد ميلاد سعيد، {name}!'),
        'عيد ميلاد سعيد!',
      );
    });
  });

  group('OccasionService', () {
    late WeftStores stores;
    late _FakeNotices notices;
    late OccasionSettings current;
    late List<(String, String)> sent;
    late List<(String, String)> drafts;
    late bool unlocked;
    late bool? goesOut;
    late List<(String, DateTime)> attempts;
    late List<String> settled;
    late YearlyDate birthday;
    DateTime? settledSince;
    Future<void>? sending;
    Future<String?> Function(DueOccasion, Chat)? write;
    OccasionService? service;

    Chat chat({WeftMessage? last}) => Chat(
      id: '!anna:example.org',
      title: 'Anna Müller',
      sources: const [
        ChatSource(roomId: '!anna:example.org', network: ChatNetwork.signal),
      ],
      lastMessage: last,
    );

    OccasionService make() => service = OccasionService(
      store: stores.settings,
      settings: () => current,
      targets: (chats) => [
        for (final c in chats)
          OccasionTarget(
            chatId: c.id,
            birthday: birthday,
            autoSend: current.sendsAutomatically(c.id),
          ),
      ],
      template: (due, chat) => 'Happy birthday!',
      write: write,
      send: (chat, text, {required id, required until}) async {
        attempts.add((id, until));
        await sending;
        if (goesOut ?? false) sent.add((chat.id, text));
        return goesOut;
      },
      settleSend: (chat, text, {required id, required since}) async {
        settled.add(id);
        settledSince = since;
        return goesOut;
      },
      saveDraft: (chat, text) => drafts.add((chat.id, text)),
      notices: notices,
      words: () => (
        title: (kind, holiday, name) =>
            name == null ? 'Birthday today' : 'Birthday: $name',
        ready: 'Greeting ready',
        sent: 'Greeting sent',
        notSent: 'Greeting not sent',
        upcoming: 'Open the chat',
      ),
      nameOf: (chat) => chat.title,
      mayAutoSend: () => unlocked,
    );

    setUp(() {
      stores = WeftStores.inMemory();
      notices = _FakeNotices();
      current = const OccasionSettings();
      sent = [];
      drafts = [];
      unlocked = true;
      goesOut = true;
      attempts = [];
      settled = [];
      birthday = const YearlyDate(3, 14);
      settledSince = null;
      sending = null;
      write = null;
    });
    tearDown(() {
      service?.dispose();
      stores.dispose();
    });

    Future<void> runAt(DateTime at, OccasionService s, List<Chat> chats) =>
        withClock(Clock.fixed(at), () async {
          await s.onChats(chats);
          await s.settle();
        });

    test('drafts the greeting and says it is ready', () async {
      write = (due, chat) async => 'Alles Gute, Anna! 🎂';
      await runAt(DateTime(2027, 3, 14, 9, 1), make(), [chat()]);
      expect(sent, isEmpty);
      expect(drafts, [('!anna:example.org', 'Alles Gute, Anna! 🎂')]);
      expect(notices.shown.single.title, 'Birthday: Anna Müller');
      expect(notices.shown.single.body, 'Greeting ready');
      expect(notices.shown.single.chatId, '!anna:example.org');
    });

    test('falls back to the template when the AI has nothing', () async {
      write = (due, chat) async => throw StateError('offline');
      await runAt(DateTime(2027, 3, 14, 9, 1), make(), [chat()]);
      expect(drafts.single.$2, 'Happy birthday!');
    });

    test('sends on time when asked, and says so', () async {
      current = const OccasionSettings(autoSend: true);
      await runAt(DateTime(2027, 3, 14, 9, 10), make(), [chat()]);
      expect(sent, [('!anna:example.org', 'Happy birthday!')]);
      expect(drafts, isEmpty);
      expect(notices.shown.single.body, 'Greeting sent');
    });

    test('one that does not get out is a draft, and says so', () async {
      current = const OccasionSettings(autoSend: true);
      goesOut = false;
      final s = make();
      await runAt(DateTime(2027, 3, 14, 9, 10), s, [chat()]);
      expect(sent, isEmpty);
      expect(drafts, [('!anna:example.org', 'Happy birthday!')]);
      expect(notices.shown.single.body, 'Greeting not sent');
      // Nor is it tried again when the connection is back.
      goesOut = true;
      await runAt(DateTime(2027, 3, 14, 9, 30), s, [chat()]);
      expect(attempts, hasLength(1));
      expect(settled, isEmpty);
    });

    test('has an hour to get out, and never past midnight', () async {
      current = const OccasionSettings(autoSend: true);
      await runAt(DateTime(2027, 3, 14, 9, 10), make(), [chat()]);
      expect(attempts.single.$2, DateTime(2027, 3, 14, 10));
      stores.settings.remove(kOccasionLedgerKey);
      current = current.copyWith(minuteOfDay: 23 * 60 + 30);
      await runAt(DateTime(2027, 3, 14, 23, 40), make(), [chat()]);
      expect(attempts.last.$2, DateTime(2027, 3, 15));
    });

    // Where this runs; none in a zone that does not change its clocks.
    final changes = [
      for (var i = 1; i <= 365; i++)
        if (DateTime(2027, 1, i + 1).difference(DateTime(2027, 1, i)) !=
            const Duration(days: 1))
          DateTime(2027, 1, i),
    ];
    for (final spring in [true, false]) {
      final day = changes
          .where(
            (day) =>
                DateTime(
                      day.year,
                      day.month,
                      day.day + 1,
                    ).difference(day).inHours <
                    24 ==
                spring,
          )
          .firstOrNull;
      final skip = day == null ? 'no such day in this time zone' : null;

      test('has its hour when the clocks change, spring: $spring', () async {
        current = const OccasionSettings(autoSend: true);
        birthday = YearlyDate(day!.month, day.day);
        final at = DateTime(day.year, day.month, day.day, 9, 0, 5);
        await runAt(at, make(), [chat()]);
        expect(attempts.single.$2, DateTime(day.year, day.month, day.day, 10));
      }, skip: skip);

      test('reminds in time when the clocks change, spring: $spring', () async {
        birthday = YearlyDate(day!.month, day.day);
        await runAt(DateTime(day.year, day.month, day.day - 1, 20), make(), [
          chat(),
        ]);
        expect(
          notices.scheduled.single.at,
          DateTime(day.year, day.month, day.day, 9),
        );
      }, skip: skip);

      testWidgets('left open when the clocks change, spring: $spring', (
        tester,
      ) async {
        current = const OccasionSettings(autoSend: true);
        birthday = YearlyDate(day!.month, day.day);
        final opened = DateTime(day.year, day.month, day.day, 0, 30);
        final start = tester.binding.clock.now();
        DateTime now() =>
            opened.add(tester.binding.clock.now().difference(start));
        await withClock(Clock(now), () async {
          final s = make();
          await s.onChats([chat()]);
          await tester.pump(
            DateTime(day.year, day.month, day.day, 8, 59).difference(opened),
          );
          expect(attempts, isEmpty);
          await tester.pump(const Duration(minutes: 2));
          expect(attempts, hasLength(1));
          await tester.pump(const Duration(hours: 3));
          expect(attempts, hasLength(1));
          expect(s.plannings, lessThan(5));
          s.dispose();
        });
      }, skip: skip != null);
    }

    test('what nobody can say yet is looked at again', () async {
      current = const OccasionSettings(autoSend: true);
      goesOut = null;
      final s = make();
      await runAt(DateTime(2027, 3, 14, 9, 10), s, [chat()]);
      expect(drafts, isEmpty);
      expect(notices.shown, isEmpty);
      goesOut = true;
      await runAt(DateTime(2027, 3, 14, 9, 12), s, [chat()]);
      expect(attempts, hasLength(1));
      expect(settled, [attempts.single.$1]);
      expect(notices.shown.single.body, 'Greeting sent');
      expect(drafts, isEmpty);
    });

    for (final gotOut in [true, false]) {
      test('stopped while sending, it got out: $gotOut', () async {
        current = const OccasionSettings(autoSend: true);
        sending = Completer<void>().future;
        final stopped = make();
        await withClock(
          Clock.fixed(DateTime(2027, 3, 14, 9, 10)),
          () => stopped.onChats([chat()]),
        );
        await pumpEventQueue();
        expect(attempts, hasLength(1));
        stopped.dispose();

        goesOut = gotOut;
        await runAt(DateTime(2027, 3, 17, 12), make(), [chat()]);
        expect(attempts, hasLength(1));
        expect(settled, [attempts.single.$1]);
        expect(settledSince, DateTime(2027, 3, 14));
        expect(drafts, hasLength(gotOut ? 0 : 1));
        expect(
          notices.shown.single.body,
          gotOut ? 'Greeting sent' : 'Greeting not sent',
        );
        expect(notices.shown.single.title, 'Birthday: Anna Müller');

        await runAt(DateTime(2027, 3, 17, 13), make(), [chat()]);
        expect(settled, hasLength(1));
      });
    }

    for (final (automatic, body) in [
      (true, 'Greeting not sent'),
      (false, 'Greeting ready'),
    ]) {
      test('stopped while the AI writes, automatic: $automatic', () async {
        current = OccasionSettings(autoSend: automatic);
        final answer = Completer<String?>();
        write = (due, chat) => answer.future;
        final stopped = make();
        await withClock(
          Clock.fixed(DateTime(2027, 3, 14, 9, 10)),
          () => stopped.onChats([chat()]),
        );
        await pumpEventQueue();
        expect(drafts, isEmpty);
        stopped.dispose();

        await runAt(DateTime(2027, 3, 14, 9, 20), make(), [chat()]);
        // Too late: what was started in its place has seen to it.
        answer.complete('Alles Gute!');
        await pumpEventQueue();
        await runAt(DateTime(2027, 3, 14, 9, 30), make(), [chat()]);
        expect(attempts, isEmpty);
        expect(settled, isEmpty);
        expect(drafts, [('!anna:example.org', 'Happy birthday!')]);
        expect(notices.shown.single.body, body);
        expect(stores.settings.getJson(kOccasionSendingKey), isNull);
      });
    }

    test('never sends late: caught up later that day as a draft', () async {
      current = const OccasionSettings(autoSend: true);
      await runAt(DateTime(2027, 3, 14, 15), make(), [chat()]);
      expect(sent, isEmpty);
      expect(drafts, hasLength(1));
    });

    test('never sends without Pro', () async {
      current = const OccasionSettings(autoSend: true);
      unlocked = false;
      await runAt(DateTime(2027, 3, 14, 9, 10), make(), [chat()]);
      expect(sent, isEmpty);
      expect(drafts, hasLength(1));
    });

    test('does not send when the user already wrote today', () async {
      current = const OccasionSettings(autoSend: true);
      final greeted = WeftMessage(
        eventId: r'$own',
        roomId: '!anna:example.org',
        network: ChatNetwork.signal,
        senderId: '@me:example.org',
        senderName: 'Me',
        timestamp: DateTime(2027, 3, 14, 9, 2),
        kind: MessageKind.text,
        isOwn: true,
        body: '🎂',
      );
      await runAt(DateTime(2027, 3, 14, 9, 10), make(), [chat(last: greeted)]);
      expect(sent, isEmpty);
      expect(drafts, hasLength(1));
    });

    test('prepares once, across passes and a restart', () async {
      await runAt(DateTime(2027, 3, 14, 9, 1), make(), [chat()]);
      await runAt(DateTime(2027, 3, 14, 9, 30), service!, [chat()]);
      service!.dispose();
      await runAt(DateTime(2027, 3, 14, 12), make(), [chat()]);
      expect(drafts, hasLength(1));
      expect(notices.shown, hasLength(1));
    });

    test('hides the name while previews are off', () async {
      final s = OccasionService(
        store: stores.settings,
        settings: () => current,
        targets: (chats) => [
          for (final c in chats)
            OccasionTarget(chatId: c.id, birthday: const YearlyDate(3, 14)),
        ],
        template: (due, chat) => 'Happy birthday!',
        send: (chat, text, {required id, required until}) async => true,
        settleSend: (chat, text, {required id, required since}) async => true,
        saveDraft: (chat, text) {},
        notices: notices,
        words: () => (
          title: (kind, holiday, name) =>
              name == null ? 'Birthday today' : 'Birthday: $name',
          ready: 'Greeting ready',
          sent: 'Greeting sent',
          notSent: 'Greeting not sent',
          upcoming: 'Open the chat',
        ),
        nameOf: (chat) => chat.title,
        showNames: () => false,
      );
      service = s;
      await runAt(DateTime(2027, 3, 14, 9, 1), s, [chat()]);
      expect(notices.shown.single.title, 'Birthday today');
    });

    test('queues the next day’s reminder with the OS, once', () async {
      final s = make();
      await runAt(DateTime(2027, 3, 13, 20), s, [chat()]);
      expect(notices.scheduled, hasLength(1));
      expect(notices.scheduled.single.at, DateTime(2027, 3, 14, 9));
      expect(notices.scheduled.single.body, 'Open the chat');
      await withClock(
        Clock.fixed(DateTime(2027, 3, 13, 20, 5)),
        () => s.replan(),
      );
      expect(notices.scheduled, hasLength(1));
      // Switched off: taken back.
      current = current.copyWith(enabled: false);
      await withClock(
        Clock.fixed(DateTime(2027, 3, 13, 20, 6)),
        () => s.replan(),
      );
      expect(notices.cancelled, [notices.scheduled.single.id]);
    });
  });

  test('notice ids are stable and in their own range', () {
    final id = occasionNoticeId('birthday|2027-03-14|!anna:example.org');
    expect(id, occasionNoticeId('birthday|2027-03-14|!anna:example.org'));
    expect(id & 0x30000000, 0x30000000);
    expect(
      id,
      isNot(occasionNoticeId('birthday|2028-03-14|!anna:example.org')),
    );
  });
}

class _FakeNotices implements OccasionNotices {
  final List<OccasionNotice> shown = [];
  final List<OccasionNotice> scheduled = [];
  final List<int> cancelled = [];

  @override
  Future<void> show(OccasionNotice notice) async => shown.add(notice);

  @override
  Future<void> schedule(OccasionNotice notice) async => scheduled.add(notice);

  @override
  Future<void> cancel(int id) async => cancelled.add(id);
}
