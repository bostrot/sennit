import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/todo/todo_stats_screen.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_stats.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show TodoScore, TodoScorePeer;

import 'golden_harness.dart';
import 'recording_repository.dart';
import 'todo_fixtures.dart';

/// Someone invented on the leaderboard.
typedef BoardPeer = ({
  String id,
  String name,
  int points,
  int total,
  int streak,
  bool picture,
});

BoardPeer boardPeer(
  String id,
  String name,
  int points, {
  int total = 120,
  int streak = 2,
  bool picture = true,
}) => (
  id: id,
  name: name,
  points: points,
  total: total,
  streak: streak,
  picture: picture,
);

/// The scenes the page has to look good in.
abstract final class BoardPeers {
  static final List<BoardPeer> one = [boardPeer('nora', 'Nora Lind', 19)];

  static final List<BoardPeer> few = [
    boardPeer('nora', 'Nora Lind', 26, total: 310, streak: 6),
    boardPeer('theo', 'Theo Falk', 19, total: 190, streak: 3),
    boardPeer('sofia', 'Sofia Brandt', 9, total: 260, picture: false),
    boardPeer('emil', 'Emil Haug', 4, total: 40, streak: 1),
  ];

  /// Two on the same points in front, two on the user's.
  static final List<BoardPeer> ties = [
    boardPeer('nora', 'Nora Lind', 26, total: 310),
    boardPeer('theo', 'Theo Falk', 26, total: 190),
    boardPeer('sofia', 'Sofia Brandt', 16, total: 900, picture: false),
    boardPeer('emil', 'Emil Haug', 16, total: 40),
  ];

  static final List<BoardPeer> longNames = [
    boardPeer(
      'max',
      'Maximiliana Wolkenstein-Trostburg from the climbing hall',
      26,
      picture: false,
    ),
    boardPeer('ali', 'عبد الرحمن بن سليمان الأندلسي', 19, picture: false),
    boardPeer('one', 'Donaudampfschifffahrtsgesellschaft', 9, picture: false),
  ];

  static final List<BoardPeer> many = [
    for (var i = 0; i < 24; i++)
      boardPeer(
        'p$i',
        [
          'Nora Lind',
          'Theo Falk',
          'Sofia Brandt',
          'Emil Haug',
          'Mila Roth',
          'Jonas Beck',
          'Ida Storm',
          'Paul Winter',
          'Lea Sommer',
          'Finn Moor',
          'Ella Kranz',
          'Oskar Thal',
        ][i % 12],
        i < 20 ? 44 - 2 * i : 0,
        total: 400 - 10 * i,
        picture: i.isEven,
      ),
  ];

  /// Nobody has a point this week.
  static final List<BoardPeer> asleep = [
    boardPeer('nora', 'Nora Lind', 0, total: 310, streak: 0),
    boardPeer('theo', 'Theo Falk', 0, total: 190, streak: 0),
  ];
}

/// A log over [weeks] weeks, sixteen points of it this week, with a streak of
/// three days, and [goal] to reach. [scale] times the points of a day this
/// week, for a week that is fuller.
WeftStores boardStores({
  int weeks = 6,
  int goal = 20,
  bool share = false,
  bool thisWeek = true,
}) {
  final stores = WeftStores.inMemory();
  final settings = stores.settings
    ..setString(TodoGamificationSettings.weeklyGoal, '$goal');
  if (share) settings.setBool(TodoGamificationSettings.share, value: true);
  var id = 0;
  void done(int daysAgo, int difficulty, {String? chat, int? due}) {
    final at = todoDay(-daysAgo).add(const Duration(hours: 9));
    TodoStore.logCompletion(
      settings,
      TodoItem(
        id: 'done-${id++}',
        title: 'Done',
        createdAt: at,
        done: true,
        doneAt: at,
        difficulty: difficulty,
        due: due == null ? null : todoDay(-daysAgo + due),
        chatId: chat,
        chatTitle: chat == null ? null : 'Nora Lind',
      ),
    );
  }

  const nora = '!nora:example.org';
  if (thisWeek) {
    // Monday, then Thursday to today, which is a Saturday.
    done(5, 2, chat: nora);
    done(2, 1);
    done(2, 2, due: 1);
    done(1, 5);
    done(0, 1, chat: nora);
    done(0, 2, due: 0);
  }
  for (var week = 1; week < weeks; week++) {
    final monday = 5 + 7 * week;
    done(monday, 1 + week % 5, chat: week.isEven ? nora : null);
    done(monday - 2, 3, due: week == 3 ? -1 : 2);
    if (week.isEven) done(monday - 3, 4);
    if (week == 2) done(monday - 4, 5, due: 0);
    if (week == 4) done(monday - 1, 2);
  }
  return stores;
}

/// The leaderboard's direct chats, as the chat list has them.
class BoardRepository extends RecordingChatRepository {
  BoardRepository(super.inner, this.people, this.pictures);

  final List<BoardPeer> people;
  final List<String> pictures;

  @override
  Stream<List<Chat>> watchChats() => Stream.value([
    for (final (index, p) in people.indexed)
      Chat(
        id: '!${p.id}:example.org',
        title: p.name,
        avatarUrl: p.picture && pictures.isNotEmpty
            ? pictures[index % pictures.length]
            : null,
        sources: [
          ChatSource(
            roomId: '!${p.id}:example.org',
            network: ChatNetwork.matrix,
          ),
        ],
      ),
  ]);
}

/// Drawn faces, decoded, so that a picture is in the first frame.
Future<List<String>> boardPictures(WidgetTester tester) async {
  const looks = [
    (Color(0xFF7FB7BE), Color(0xFFF3D9B1), Color(0xFF3D405B)),
    (Color(0xFFF2B880), Color(0xFFC98686), Color(0xFF52489C)),
    (Color(0xFFB8D8BA), Color(0xFFE8B796), Color(0xFF7A3E48)),
    (Color(0xFFD5C6E0), Color(0xFFF7DDC4), Color(0xFF276678)),
  ];
  final urls = <String>[];
  for (final (ground, skin, shirt) in looks) {
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(ground, BlendMode.src)
        ..drawCircle(const Offset(80, 64), 32, Paint()..color = skin)
        ..drawCircle(const Offset(80, 166), 64, Paint()..color = shirt);
      final image = await recorder.endRecording().toImage(160, 160);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    urls.add('data:image/png;base64,${base64Encode(bytes!)}');
  }
  return urls;
}

/// The page with [people] sharing their points, or alone without any.
Future<void> pumpBoard(
  WidgetTester tester, {
  required WeftStores stores,
  List<BoardPeer> people = const [],
  WeftDesign design = WeftDesign.current,
  WeftThemeMode mode = WeftThemeMode.light,
  WeftSurface surface = WeftSurface.touch,
  WeftGoldenVariant variant = weftGoldenBaseline,
  Size size = const Size(390, 844),
  bool pictures = true,
  bool settle = true,
  bool reduceMotion = false,
}) async {
  addTearDown(stores.dispose);
  final demo = DemoChatRepository();
  addTearDown(demo.dispose);
  final urls = pictures ? await boardPictures(tester) : const <String>[];
  for (final url in urls) {
    // Every size the page draws a face in.
    for (final cache in [null, ...boardFaceSizes]) {
      await primeImage(
        tester,
        ResizeImage.resizeIfNeeded(cache, null, weftAvatarImage(url)),
      );
    }
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await pumpWeft(
    tester,
    ProviderScope(
      overrides: [
        todoLeaderboardProvider.overrideWith((ref) async* {
          final stats = ref.watch(todoStatsProvider);
          if (!ref.watch(todoGamificationProvider).share) {
            yield const <TodoLeaderboardEntry>[];
            return;
          }
          yield rankTodoLeaderboard(
            own: todoScoreOf(stats),
            now: stats.now,
            peers: [
              for (final p in people)
                TodoScorePeer(
                  userId: '@${p.id}:example.org',
                  roomId: '!${p.id}:example.org',
                  score: TodoScore(
                    week: weekStart(stats.now),
                    weekPoints: p.points,
                    totalPoints: p.total,
                    level: TodoLevel.of(p.total).level,
                    streak: p.streak,
                  ),
                ),
            ],
          );
        }),
      ],
      child: const TodoStatsScreen(),
    ),
    size: size,
    mode: mode,
    design: design,
    surface: surface,
    variant: variant,
    stores: stores,
    repository: BoardRepository(demo, people, urls),
    settle: settle,
    reduceMotion: reduceMotion,
  );
}

/// What an avatar decodes its picture at, for every size the page has.
final List<int> boardFaceSizes = [
  for (final size in [36, 40, 48, 52, 56, 60, 72, 76]) size * 3,
];
