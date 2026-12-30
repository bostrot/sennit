import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// The to-do leaderboard's handshake: nothing for a chat the user never
/// shared in, only "I share" until both sides do, the numbers once they do,
/// and a take-back when the user stops.
void main() {
  final score = TodoScore(
    week: DateTime(2026, 12, 14),
    weekPoints: 12,
    totalPoints: 80,
    level: 3,
    streak: 4,
  );

  group('todoScoreUpdate', () {
    test('sharing off, never shared: nothing is written', () {
      expect(todoScoreUpdate(share: false, mine: null, theirs: null), isNull);
      expect(
        todoScoreUpdate(
          share: false,
          mine: {'share': false},
          theirs: {'share': true},
        ),
        isNull,
      );
    });

    test('sharing on, the contact does not: only that the user shares', () {
      expect(
        todoScoreUpdate(share: true, score: score, mine: null, theirs: null),
        {'share': true},
      );
      expect(
        todoScoreUpdate(
          share: true,
          score: score,
          mine: null,
          theirs: {'share': false},
        ),
        {'share': true},
      );
    });

    test('both share: the numbers, and nothing but numbers', () {
      final update = todoScoreUpdate(
        share: true,
        score: score,
        mine: {'share': true},
        theirs: {'share': true},
      );
      expect(update, {
        'share': true,
        'week': '2026-12-14',
        'week_points': 12,
        'total_points': 80,
        'level': 3,
        'streak': 4,
      });
    });

    test('the same score again is not written again', () {
      final mine = todoScoreContent(
        share: true,
        score: score,
        peerShares: true,
      );
      expect(
        todoScoreUpdate(
          share: true,
          score: score,
          mine: mine,
          theirs: {'share': true},
        ),
        isNull,
      );
    });

    test('a contact who stops sharing gets the numbers taken back', () {
      final mine = todoScoreContent(
        share: true,
        score: score,
        peerShares: true,
      );
      expect(
        todoScoreUpdate(
          share: true,
          score: score,
          mine: mine,
          theirs: {'share': false},
        ),
        {'share': true},
      );
    });

    test('switching sharing off takes everything back', () {
      final mine = todoScoreContent(
        share: true,
        score: score,
        peerShares: true,
      );
      expect(
        todoScoreUpdate(share: false, mine: mine, theirs: {'share': true}),
        {'share': false},
      );
    });
  });

  group('TodoScoreState', () {
    test('reads a shared score', () {
      final state = TodoScoreState.fromContent(
        todoScoreContent(share: true, score: score, peerShares: true),
      );
      expect(state?.share, isTrue);
      expect(state?.score, score);
    });

    test('has no score while not sharing, whatever the content says', () {
      final state = TodoScoreState.fromContent({
        'share': false,
        ...score.toContent(),
      });
      expect(state?.share, isFalse);
      expect(state?.score, isNull);
    });

    test('ignores what is not a score', () {
      expect(TodoScoreState.fromContent(null), isNull);
      expect(TodoScoreState.fromContent({'points': 3}), isNull);
      expect(
        TodoScore.fromContent({...score.toContent(), 'week_points': -1}),
        isNull,
      );
      expect(
        TodoScore.fromContent({...score.toContent(), 'week': 'monday'}),
        isNull,
      );
    });
  });

  group('two devices of the user', () {
    TodoScore of(int points, {int? changed, int? day}) => TodoScore(
      week: DateTime(2026, 12, 14),
      weekPoints: points,
      totalPoints: points,
      level: 1,
      streak: 1,
      changed: changed == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(changed),
      day: day == null ? null : DateTime(2026, 12, day),
    );
    Map<String, Object?>? update(TodoScore mine, TodoScore there, {int? at}) =>
        todoScoreUpdate(
          share: true,
          score: mine,
          mine: todoScoreContent(share: true, score: there, peerShares: true),
          mineAt: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
          theirs: {'share': true},
        );

    test('the newest change of the points wins, also with fewer points', () {
      final older = of(20, changed: 1000, day: 16);
      final newer = of(5, changed: 2000, day: 16);
      expect(update(newer, older), isNotNull);
      expect(update(older, newer), isNull);
    });

    test('the same change: the later day wins, and a tie writes nothing', () {
      final before = of(20, changed: 1000, day: 16);
      final after = of(0, changed: 1000, day: 17);
      expect(update(after, before), isNotNull);
      expect(update(before, after), isNull);
      final tie = of(7, changed: 1000, day: 16);
      expect(update(tie, before), isNull);
      expect(update(before, tie), isNull);
    });

    test('a clock running ahead does not win for ever', () {
      final ahead = of(20, changed: 900000, day: 16);
      expect(update(of(5, changed: 2000, day: 16), ahead, at: 1500), isNotNull);
    });

    test('a score from an older version counts from when it was written', () {
      expect(update(of(5, changed: 1000), of(20), at: 1500), isNull);
      expect(update(of(5, changed: 2000), of(20), at: 1500), isNotNull);
    });

    test('the newer choice on sharing holds', () {
      Map<String, Object?>? share(int? on, {int? off}) => todoScoreUpdate(
        share: true,
        score: score,
        mine: {'share': false, 'changed': ?off},
        theirs: null,
        shareChanged: on == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(on),
      );
      expect(share(1000, off: 2000), isNull);
      expect(share(3000, off: 2000), {'share': true});
      // Nobody noted when, before that was noted.
      expect(share(null), {'share': true});
    });
  });

  test('last week\'s points are not this week\'s', () {
    expect(score.weekPointsFor(DateTime(2026, 12, 14)), 12);
    expect(score.weekPointsFor(DateTime(2026, 12, 21)), 0);
  });
}
