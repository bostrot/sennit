import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
// The SDK does not export it.
// ignore: implementation_imports
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

/// When the app writes the to-do score, and that switching sharing off goes
/// on until every score is taken back, and then stops.
class _Client extends Fake implements sdk.Client {
  @override
  String? get userID => '@me:example.org';

  @override
  final CachedStreamController<sdk.SyncUpdate> onSync =
      CachedStreamController();
}

class _Session extends WeftMatrixSession {
  @override
  final sdk.Client client = _Client();

  @override
  bool get isInitialized => true;
}

class _Channel extends Fake implements TodoScoreChannel {
  final List<bool> rounds = [];
  final List<DateTime?> changed = [];
  TodoScoreRound answer = const TodoScoreRound(complete: true);

  @override
  Future<TodoScoreRound> publish({
    required bool share,
    TodoScore? score,
    DateTime? shareChanged,
  }) async {
    rounds.add(share);
    changed.add(score?.changed);
    return answer;
  }
}

void main() {
  late SettingsStore settings;
  late WeftStores stores;
  late _Session session;
  late _Channel channel;

  setUp(() {
    stores = WeftStores.inMemory();
    settings = stores.settings;
    session = _Session();
    channel = _Channel();
  });

  /// One run of the app; returns how to end it.
  void Function() start() {
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        matrixSessionProvider.overrideWithValue(session),
        todoScoreChannelProvider.overrideWithValue(channel),
      ],
    );
    container.read(todoScorePublisherProvider)!.start();
    return container.dispose;
  }

  Future<void> syncs(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      session.client.onSync.add(sdk.SyncUpdate(nextBatch: '$i'));
      await tester.pump(const Duration(seconds: 6));
    }
  }

  testWidgets('scores left by an older version are taken back once', (
    tester,
  ) async {
    settings.setBool(TodoGamificationSettings.share, value: false);
    var stop = start();
    await syncs(tester, 5);
    expect(channel.rounds, [false]);
    stop();

    // Not again after a restart.
    stop = start();
    await syncs(tester, 3);
    expect(channel.rounds, [false]);
    stop();
  });

  testWidgets('taking back goes on after being offline and a restart', (
    tester,
  ) async {
    channel.answer = const TodoScoreRound(failed: true);
    var stop = start();
    await tester.pump(const Duration(seconds: 6));
    expect(channel.rounds, hasLength(1));
    // Not with every sync, but after a minute.
    await syncs(tester, 5);
    expect(channel.rounds, hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    stop();

    final before = channel.rounds.length;
    channel.answer = const TodoScoreRound(complete: true);
    stop = start();
    await syncs(tester, 3);
    expect(channel.rounds, hasLength(before + 1));
    stop();
  });

  testWidgets('a chat that keeps the score is noted, and that is the end', (
    tester,
  ) async {
    channel.answer = const TodoScoreRound(
      complete: true,
      notTakenBack: {'!a:example.org'},
    );
    final stop = start();
    await syncs(tester, 4);
    expect(channel.rounds, [false]);
    expect(settings.getJson(TodoGamificationSettings.takenBack)?['kept'], [
      '!a:example.org',
    ]);
    stop();
  });

  testWidgets('switching off after sharing takes the scores back again', (
    tester,
  ) async {
    final stop = start();
    await syncs(tester, 1);
    settings.setBool(TodoGamificationSettings.share, value: true);
    await syncs(tester, 1);
    settings.setBool(TodoGamificationSettings.share, value: false);
    await syncs(tester, 3);
    expect(channel.rounds, [false, true, false]);
    stop();
  });

  testWidgets('syncs in quick succession do not put a round off', (
    tester,
  ) async {
    final stop = start();
    for (var i = 0; i < 8; i++) {
      session.client.onSync.add(sdk.SyncUpdate(nextBatch: '$i'));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(channel.rounds, isNotEmpty);
    stop();
  });

  test('the points changed when a tick was set or taken back', () {
    final item = TodoItem(
      id: 'a',
      title: 'Buy milk',
      createdAt: DateTime(2026, 12, 1),
      done: true,
      doneAt: DateTime(2026, 12, 2),
    );
    DateTime? changed() => TodoStore.pointsChanged(
      settings,
      TodoStore.readLog(settings),
    )?.toLocal();
    expect(changed(), isNull);

    // Counted later, as after an update: when it was done.
    TodoStore.put(settings, item);
    TodoStore.migrate(settings);
    expect(changed(), DateTime(2026, 12, 2));

    final open = TodoItem(
      id: 'a',
      title: 'Buy milk',
      createdAt: DateTime(2026),
    );
    TodoStore.logCompletion(settings, open, now: DateTime(2026, 12, 5));
    expect(changed(), DateTime(2026, 12, 5));

    // Nothing counted differently: no change.
    TodoStore.logCompletion(settings, open, now: DateTime(2026, 12, 6));
    expect(changed(), DateTime(2026, 12, 5));

    TodoStore.clearLog(settings, now: DateTime(2026, 12, 7));
    expect(changed(), DateTime(2026, 12, 7));
  });
}
