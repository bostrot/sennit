import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/services/now/now_forgotten.dart';
import 'package:weft/services/now/now_marks.dart';
import 'package:weft/services/now/now_queue.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart'
    show kSettingPrefixesExcludedFromBackup;
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/now_fixtures.dart';

void main() {
  List<String> titles(NowQueue queue) => [
    for (final chat in queue.waiting) chat.title,
  ];
  NowQueue queueOf(List<Chat> chats, {Map<String, NowMark> marks = const {}}) =>
      nowQueue(chats, now: nowClock, marks: marks);
  NowMark markFor(Chat chat, NowMarkKind kind, {DateTime? until}) => NowMark(
    kind: kind,
    eventId: chat.lastMessage!.eventId,
    sentAt: chat.lastMessage!.timestamp,
    until: until,
  );

  group('who is waiting', () {
    test('questions first, then whoever has waited longest', () {
      expect(titles(queueOf(nowScene())), [
        'Nora Lind',
        'Theo Falk',
        'Ida Holm',
      ]);
    });

    test('not for a greeting that only comes back', () {
      Chat back({int unread = 1, bool only = true}) {
        final chat = nowChat(
          'nora',
          'Nora Lind',
          'Yes, a happy new year to you too! :)',
          unread: unread,
        );
        final at = chat.lastMessage!.timestamp;
        return chat.copyWith(
          openSince: only ? at : at.subtract(const Duration(minutes: 1)),
        );
      }

      expect(titles(queueOf([back()])), isEmpty);
      expect(titles(queueOf([back(unread: 0)])), isEmpty);
      // What she wrote before it may be a question.
      expect(titles(queueOf([back(unread: 2)])), ['Nora Lind']);
      expect(titles(queueOf([back(only: false)])), ['Nora Lind']);
      expect(
        titles(queueOf([nowChat('theo', 'Theo Falk', 'Happy new year!')])),
        ['Theo Falk'],
      );
    });

    test('not after an answer, in the archive or muted', () {
      expect(
        titles(
          queueOf([
            nowChat('a', 'Answered', 'See you there?', own: true),
            nowChat('b', 'Archived', 'Are you there?', archived: true),
            nowChat('c', 'Muted', 'Are you there?', muted: true),
          ]),
        ),
        isEmpty,
      );
    });

    test('a group only while a mention in it is unread', () {
      Chat group({required bool mention, int unread = 4}) => nowChat(
        'choir',
        'Choir',
        'Who brings the cake?',
        group: true,
        mention: mention,
        unread: unread,
      );
      expect(titles(queueOf([group(mention: false)])), isEmpty);
      expect(titles(queueOf([group(mention: true, unread: 0)])), isEmpty);
      expect(titles(queueOf([group(mention: true)])), ['Choir']);
    });

    test('nothing older than a reply reminder would be', () {
      expect(
        titles(
          queueOf([
            nowChat(
              'old',
              'Old',
              'Are you there?',
              ago: kNowMaxAge + const Duration(minutes: 1),
            ),
          ]),
        ),
        isEmpty,
      );
    });

    test('what the app knows better is left out', () {
      final queue = nowQueue(
        nowScene(),
        now: nowClock,
        leftOut: (chat) => chat.title == 'Nora Lind',
      );
      expect(titles(queue), ['Theo Falk', 'Ida Holm']);
    });
  });

  group('put off and put away', () {
    final nora = nowScene()[1];

    test('gone until its time, which the queue names', () {
      final until = nowClock.add(const Duration(hours: 1));
      final marks = {nora.id: markFor(nora, NowMarkKind.later, until: until)};
      final queue = queueOf(nowScene(), marks: marks);
      expect(titles(queue), isNot(contains('Nora Lind')));
      expect(queue.later, 1);
      expect(queue.next, until);
      expect(
        titles(nowQueue(nowScene(), now: until, marks: marks)),
        contains('Nora Lind'),
      );
    });

    test('the next message is asked about again', () {
      final marks = {nora.id: markFor(nora, NowMarkKind.noAnswer)};
      expect(titles(queueOf([nora], marks: marks)), isEmpty);
      final again = nowChat(
        'nora',
        'Nora Lind',
        'Or shall I call them?',
        event: r'$second',
        ago: const Duration(minutes: 1),
      );
      expect(titles(queueOf([again], marks: marks)), ['Nora Lind']);
      // An older one is not news: the last was deleted.
      final before = nowChat(
        'nora',
        'Nora Lind',
        'Hello?',
        event: r'$earlier',
        ago: const Duration(hours: 2),
      );
      expect(titles(queueOf([before], marks: marks)), isEmpty);
    });

    test('are stored with ids and times, not words, and read back', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final mark = markFor(nora, NowMarkKind.later, until: nowClock);
      NowMarkStore.put(stores.settings, nora.id, mark);
      expect(NowMarkStore.read(stores.settings), {nora.id: mark});
      final raw = stores.settings.getString('${NowMarkStore.prefix}${nora.id}');
      expect(raw, isNot(contains('clinic')));
      expect(raw, isNot(contains('Nora')));

      stores.settings.setString('${NowMarkStore.prefix}x', 'not json');
      expect(NowMarkStore.read(stores.settings).keys, [nora.id]);
    });

    test('go to the other devices, but into no backup', () {
      expect(kSettingPrefixesExcludedFromBackup, contains(NowMarkStore.prefix));
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      const key = '${NowMarkStore.prefix}!nora:example.org';
      stores.settings.setString(key, '{}');
      expect(SennitWebController.sennitWebSettings(stores), {key: '{}'});
      expect(SyncPolicy.syncsSetting(key), isTrue);
      expect(NowMarkStore.isShared(key), isTrue);
      expect(NowMarkStore.isShared('${NowMarkStore.prefix}quiet/!a:b'), isTrue);
      expect(NowMarkStore.isShared('${NowMarkStore.prefix}todo/s12'), isTrue);
      // The number of a thread of text messages is this phone's own.
      expect(
        NowMarkStore.isShared('${NowMarkStore.prefix}sms:thread:4'),
        isFalse,
      );
      expect(
        NowMarkStore.isShared('${NowMarkStore.prefix}quiet/merged:c1'),
        isFalse,
      );
    });

    test('are dropped once they can say nothing any more', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final settings = stores.settings;
      final mark = markFor(nora, NowMarkKind.noAnswer);
      NowMarkStore.put(
        settings,
        nora.id,
        markFor(nora, NowMarkKind.later, until: nowClock),
      );
      NowMarkStore.put(settings, '!unknown:example.org', mark);
      expect(NowMarkStore.tidy(settings, nowScene(), nowClock), isTrue);
      expect(NowMarkStore.read(settings).keys, ['!unknown:example.org']);
      expect(NowMarkStore.tidy(settings, nowScene(), nowClock), isFalse);

      final past = mark.sentAt.add(kNowMarkKept + const Duration(minutes: 1));
      expect(NowMarkStore.tidy(settings, nowScene(), past), isTrue);
      expect(NowMarkStore.read(settings), isEmpty);
      // By then nothing would ask about it.
      expect(kNowMarkKept, greaterThan(kNowMaxAge));
      expect(kNowMarkKept, greaterThan(kNowAskedMaxAge));
      for (final kind in NowOwedKind.values) {
        final back = nowOwedBack(kind, nowClock) ?? nowClock;
        expect(back.difference(nowClock), lessThanOrEqualTo(kNowLongestLater));
      }
    });

    test('of a merged chat hold under any of its rooms', () {
      const mine = '!nora-signal:example.org';
      const theirs = '!nora-telegram:example.org';
      final merged = Chat(
        id: 'merged:here',
        title: 'Nora Lind',
        unreadCount: 1,
        sources: const [
          ChatSource(roomId: mine, network: ChatNetwork.signal),
          ChatSource(roomId: theirs, network: ChatNetwork.telegram),
        ],
        lastMessage: nora.lastMessage,
      );
      final mark = markFor(nora, NowMarkKind.noAnswer);
      expect(titles(queueOf([merged])), ['Nora Lind']);
      for (final id in [mine, theirs, merged.id]) {
        expect(queueOf([merged], marks: {id: mark}).waiting, isEmpty);
      }

      // Kept by this device's own name for the chat before marks were synced.
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      NowMarkStore.put(stores.settings, merged.id, mark);
      NowMarkStore.put(stores.settings, 'quiet/${merged.id}', mark);
      expect(NowMarkStore.tidy(stores.settings, const [], nowClock), isFalse);
      expect(NowMarkStore.tidy(stores.settings, [merged], nowClock), isTrue);
      expect(NowMarkStore.read(stores.settings), {
        mine: mark,
        'quiet/$mine': mark,
      });
    });

    test('of two answers to one question the same counts on both', () {
      NowMark at(int minute, NowMarkKind kind, [int? until]) => NowMark(
        kind: kind,
        eventId: '\$$minute',
        sentAt: nowClock.add(Duration(minutes: minute)),
        until: until == null ? null : nowClock.add(Duration(hours: until)),
      );
      String raw(NowMark mark) => jsonEncode(mark.toJson());
      void wins(NowMark winner, NowMark other) {
        for (final (mine, theirs) in [(winner, other), (other, winner)]) {
          expect(
            NowMarkStore.merge(mine: raw(mine), theirs: raw(theirs)),
            raw(winner),
          );
        }
      }

      // About the newer message; no answer before later; the later "later".
      wins(at(5, NowMarkKind.later, 1), at(0, NowMarkKind.noAnswer));
      wins(at(0, NowMarkKind.noAnswer), at(0, NowMarkKind.later, 9));
      wins(at(0, NowMarkKind.later, 9), at(0, NowMarkKind.later, 1));

      // An answer beats an undo, and one that cannot be read.
      final one = raw(at(0, NowMarkKind.noAnswer));
      expect(NowMarkStore.merge(base: one, theirs: one), one);
      expect(NowMarkStore.merge(base: one, mine: one), one);
      expect(NowMarkStore.merge(mine: '{}', theirs: one), one);
      expect(NowMarkStore.merge(mine: one, theirs: '{}'), one);
      expect(NowMarkStore.merge(base: one), isNull);
    });
  });

  group('the round', () {
    NowRound next(NowRound round, List<Chat> chats, {bool settled = true}) =>
        round.moveTo(queueOf(chats), settled: (_) => settled);

    test('counts who was dealt with', () {
      var round = next(const NowRound(), nowScene());
      expect((round.left, round.total), (3, 3));
      round = next(round, [nowScene()[0], nowScene()[2]]);
      expect(round.front?.title, 'Theo Falk');
      expect((round.left, round.done.length, round.total), (2, 1, 3));
    });

    test('not who left some other way, nor who is back', () {
      var round = next(const NowRound(), nowScene());
      round = next(round, [nowScene()[0]], settled: false);
      expect((round.left, round.total), (1, 1));
      round = next(round, const []);
      expect((round.left, round.total), (0, 1));
      round = next(round, [nowScene()[0]]);
      expect((round.left, round.done.length), (1, 0));
    });

    test('whoever is in front stays there', () {
      var round = next(const NowRound(), nowScene());
      round = next(round, [
        nowChat(
          'zoe',
          'Zoe Berg',
          'Did you find my keys?',
          ago: const Duration(hours: 6),
        ),
        ...nowScene(),
      ]);
      expect(round.front?.title, 'Nora Lind');
      expect(round.queue.waiting[1].title, 'Zoe Berg');
    });
  });

  test('about how long it takes', () {
    expect(
      [
        for (final n in [1, 3, 4, 9]) nowMinutes(n),
      ],
      [1, 1, 2, 3],
    );
  });

  test('when tonight is', () {
    DateTime at(int hour, [int minute = 0]) =>
        DateTime(2026, 8, 15, hour, minute);
    expect(nowLater(at(9)), (at: at(18), tomorrow: false));
    expect(nowLater(at(17)), (at: at(18), tomorrow: false));
    expect(nowLater(at(17, 1)), (at: at(21), tomorrow: false));
    expect(nowLater(at(20)), (at: at(21), tomorrow: false));
    expect(nowLater(at(20, 1)), (at: DateTime(2026, 8, 16, 8), tomorrow: true));
  });
}
