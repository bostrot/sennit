import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/sennit_web_providers.dart';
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

    test('stay on this device', () {
      expect(kSettingPrefixesExcludedFromBackup, contains(NowMarkStore.prefix));
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.settings.setString('${NowMarkStore.prefix}nora', '{}');
      expect(SennitWebController.sennitWebSettings(stores), isEmpty);
      expect(SyncPolicy.syncsSetting('${NowMarkStore.prefix}x'), isFalse);
    });

    test('are dropped once they say nothing, but not for an unknown chat', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      NowMarkStore.put(
        stores.settings,
        nora.id,
        markFor(nora, NowMarkKind.later, until: nowClock),
      );
      NowMarkStore.put(
        stores.settings,
        '!unknown:example.org',
        markFor(nora, NowMarkKind.noAnswer),
      );
      NowMarkStore.prune(stores.settings, nowScene(), nowClock);
      expect(NowMarkStore.read(stores.settings).keys, ['!unknown:example.org']);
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
