import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart';

/// The score writer against rooms as they are after a start: known from the
/// database, but with most of their state not in memory yet.
const me = '@me:example.org';
const anna = '@anna:example.org';
const roomId = '!dm:example.org';

class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    required super.httpClient,
  });

  @override
  String? get userID => me;

  @override
  String? get prevBatch => 'b';
}

Map<String, Object?> stateEvent(
  String type,
  Map<String, Object?> content, {
  String stateKey = '',
  String sender = anna,
  String? id,
  int ts = 1,
}) => {
  'type': type,
  'state_key': stateKey,
  'content': content,
  'sender': sender,
  'event_id': id ?? '\$${type}_$stateKey',
  'origin_server_ts': ts,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final score = TodoScore(
    week: DateTime(2026, 12, 21),
    weekPoints: 12,
    totalPoints: 80,
    level: 3,
    streak: 4,
  );

  late List<Map<String, Object?>> writes;
  late DateTime now;
  late http.Response Function() answer;
  late sdk.Client client;

  setUp(() async {
    writes = [];
    now = DateTime(2026, 12, 23, 12);
    answer = () => http.Response(jsonEncode({'event_id': r'$x'}), 200);
    final name = 'score-${DateTime.now().microsecondsSinceEpoch}';
    final dir = Directory.systemTemp.createTempSync('score');
    client =
        _SignedInClient(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase('${dir.path}/sdk.sqlite'),
            ),
            httpClient: MockClient((request) async {
              if (request.method == 'PUT' &&
                  request.url.path.contains(kTodoScoreStateType)) {
                writes.add(jsonDecode(request.body) as Map<String, Object?>);
                return answer();
              }
              return http.Response('{}', 200);
            }),
          )
          ..baseUri = Uri.parse('https://example.org')
          ..bearerToken = 'token';
  });

  Future<void> sync({
    int myLevel = 0,
    int joined = 2,
    bool direct = true,
    List<Map<String, Object?>> scores = const [],
  }) => client.handleSync(
    sdk.SyncUpdate.fromJson({
      'next_batch': 'b',
      'account_data': {
        'events': [
          {
            'type': 'm.direct',
            'content': {
              if (direct) anna: [roomId],
            },
          },
        ],
      },
      'rooms': {
        'join': {
          roomId: {
            'summary': {
              'm.joined_member_count': joined,
              'm.invited_member_count': 0,
            },
            'state': {
              'events': [
                stateEvent('m.room.create', {'room_version': '10'}),
                stateEvent('m.room.power_levels', {
                  'users': {anna: 100, me: myLevel},
                  'state_default': 50,
                }),
                for (final user in [me, anna])
                  stateEvent(
                    'm.room.member',
                    {'membership': 'join'},
                    stateKey: user,
                    sender: user,
                  ),
                ...scores,
              ],
            },
          },
        },
      },
    }),
  );

  Map<String, Object?> scoreOf(
    String user,
    Map<String, Object?> content, {
    String? id,
    int ts = 1,
  }) => stateEvent(
    kTodoScoreStateType,
    content,
    stateKey: user,
    sender: user,
    id: id,
    ts: ts,
  );

  TodoScoreChannel open() => TodoScoreChannel(client, now: () => now);

  http.Response refusal() =>
      http.Response(jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'no'}), 403);

  final numbers = {'share': true, ...score.toContent()};

  TodoScore more(int points, {required DateTime changed}) => TodoScore(
    week: score.week,
    weekPoints: points,
    totalPoints: points,
    level: 1,
    streak: 1,
    changed: changed,
  );

  group('a chat not opened since the start', () {
    test('is not asked where the user may not set state', () async {
      await sync();
      expect(client.rooms.single.partial, isTrue);
      final channel = open();
      for (var i = 0; i < 3; i++) {
        await channel.publish(share: true, score: score);
      }
      expect(writes, isEmpty);
    });

    test('keeps its score instead of a bare "I share"', () async {
      await sync(
        myLevel: 100,
        scores: [scoreOf(me, numbers), scoreOf(anna, numbers)],
      );
      await open().publish(share: true, score: score);
      expect(writes, isEmpty);
    });

    test('shows the contact on the leaderboard', () async {
      await sync(scores: [scoreOf(anna, numbers)]);
      expect((await open().peers()).single.score, score);
    });

    test('has the score taken back when sharing is off', () async {
      await sync(myLevel: 100, scores: [scoreOf(me, numbers)]);
      final round = await open().publish(share: false);
      expect(writes, [
        {'share': false},
      ]);
      expect(round.complete, isTrue);
    });

    test('also when it is no direct chat any more', () async {
      await sync(myLevel: 100, direct: false, scores: [scoreOf(me, numbers)]);
      await open().publish(share: false);
      expect(writes, [
        {'share': false},
      ]);
    });
  });

  group('a refusal', () {
    test('ends the attempts until the power levels change', () async {
      await sync(myLevel: 100);
      answer = refusal;
      final channel = open();
      for (var i = 0; i < 3; i++) {
        final round = await channel.publish(share: true, score: score);
        expect(round.failed, isFalse);
      }
      expect(writes, hasLength(1));

      await sync(myLevel: 60);
      await channel.publish(share: true, score: score);
      expect(writes, hasLength(2));
    });

    test('to take a score back is noted, and that is the end', () async {
      await sync(scores: [scoreOf(me, numbers)]);
      final round = await open().publish(share: false);
      expect(writes, isEmpty);
      expect(round.notTakenBack, {roomId});
      expect(round.complete, isTrue);
    });
  });

  test('offline, the score is taken back on a later try', () async {
    await sync(myLevel: 100, scores: [scoreOf(me, numbers)]);
    final works = answer;
    answer = () => throw http.ClientException('offline');
    final channel = open();
    final offline = await channel.publish(share: false);
    expect(offline.failed, isTrue);
    expect(offline.complete, isFalse);

    answer = works;
    expect((await channel.publish(share: false)).complete, isTrue);
    expect(writes.last, {'share': false});
  });

  test('a share that may have arrived is taken back', () async {
    await sync(myLevel: 100);
    final works = answer;
    answer = () => throw http.ClientException('connection lost');
    final channel = open();
    await channel.publish(share: true, score: score);
    answer = works;
    await channel.publish(share: false);
    expect(writes.last, {'share': false});
  });

  test('too many requests passes on how long to wait', () async {
    await sync(myLevel: 100);
    answer = () => http.Response(
      jsonEncode({'errcode': 'M_LIMIT_EXCEEDED', 'retry_after_ms': 90000}),
      429,
    );
    final round = await open().publish(share: true, score: score);
    expect(round.failed, isTrue);
    expect(round.retryAfter, const Duration(seconds: 90));
  });

  group('a direct chat with more than two people', () {
    test('gets no score', () async {
      await sync(myLevel: 100, joined: 3, scores: [scoreOf(anna, numbers)]);
      await open().publish(share: true, score: score);
      expect(writes, isEmpty);
    });

    test('has an old one taken back', () async {
      await sync(myLevel: 100, joined: 3, scores: [scoreOf(me, numbers)]);
      await open().publish(share: true, score: score);
      expect(writes, [<String, Object?>{}]);
    });
  });

  test('new numbers go out every ten minutes at most', () async {
    await sync(myLevel: 100, scores: [scoreOf(anna, numbers)]);
    final channel = open();
    await channel.publish(share: true, score: more(1, changed: now));
    expect(writes, hasLength(1));

    now = now.add(const Duration(minutes: 4));
    final early = await channel.publish(
      share: true,
      score: more(2, changed: now),
    );
    expect(writes, hasLength(1));
    expect(early.nextDue, const Duration(minutes: 6));

    now = now.add(const Duration(minutes: 6));
    await channel.publish(share: true, score: more(3, changed: now));
    expect(writes, hasLength(2));
    expect(writes.last['week_points'], 3);

    // Taking them back does not wait.
    await channel.publish(share: false);
    expect(writes.last, {'share': false});
  });

  test('two devices with different points settle on the newest', () async {
    final phone = more(9, changed: now.subtract(const Duration(hours: 2)));
    final laptop = more(4, changed: now.subtract(const Duration(hours: 1)));
    await sync(myLevel: 100, scores: [scoreOf(anna, numbers)]);
    // Each round starts afresh and long after the last, so that nothing but
    // the rule keeps the two apart.
    for (var round = 0; round < 3; round++) {
      for (final device in [phone, laptop]) {
        final before = writes.length;
        now = now.add(const Duration(hours: 1));
        await open().publish(share: true, score: device);
        if (writes.length == before) continue;
        await sync(
          myLevel: 100,
          scores: [
            scoreOf(
              me,
              writes.last,
              id: '\$write${writes.length}',
              ts: now.millisecondsSinceEpoch,
            ),
          ],
        );
      }
    }
    expect(writes.map((w) => w['week_points']), [9, 4]);
  });
}
