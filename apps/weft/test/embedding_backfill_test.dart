import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/background/background_work.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';

/// The search backfill draining on its own.
///
/// It used to run only when the search screen's button was pressed, so the
/// "still being embedded" notice came back on every visit. These run the real
/// `SearchStore` against an in-memory database with a scripted provider, and
/// real timers shortened to milliseconds.
void main() {
  late WeftStores stores;
  late _ScriptedProvider provider;
  late EmbeddingBackfill backfill;

  setUp(() {
    stores = WeftStores.inMemory();
    provider = _ScriptedProvider();
    backfill = EmbeddingBackfill(
      store: stores.search,
      provider: provider,
      settle: const Duration(milliseconds: 1),
      firstRetry: const Duration(milliseconds: 50),
      maxRetry: const Duration(milliseconds: 200),
    );
  });

  tearDown(() {
    backfill.dispose();
    stores.dispose();
  });

  void index(String eventId, String body) => stores.search.indexMessage(
    WeftMessage(
      eventId: eventId,
      roomId: '!room:example.org',
      network: ChatNetwork.whatsapp,
      senderId: '@grace:example.org',
      senderName: 'Grace',
      timestamp: DateTime.utc(2026, 11, 17),
      kind: MessageKind.text,
      isOwn: false,
      body: body,
    ),
    chatId: '!room:example.org',
  );

  Future<void> until(bool Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('drains what was queued before it started, unasked', () async {
    for (var i = 0; i < 40; i++) {
      index('\$$i', 'message $i');
    }

    backfill.start();
    await until(() => backfill.pending == 0 && !backfill.running);

    expect(provider.embedded, 40);
  });

  test('a newly indexed message is embedded without anyone asking', () async {
    backfill.start();
    await until(() => !backfill.running);

    index(r'$new', 'arrived later');
    await until(() => backfill.pending == 0 && provider.embedded == 1);
  });

  test('an endpoint failure pauses, costs no attempts, and resumes', () async {
    index(r'$1', 'hello');
    index(r'$2', 'there');
    provider.failNext(
      const EmbeddingException(
        'slow down',
        statusCode: 429,
        failure: EmbeddingFailure.rateLimited,
      ),
      times: 6,
    );

    backfill.start();
    await until(() => backfill.pausedReason != null);
    expect(backfill.pending, 2, reason: 'still waiting, not written off');

    // Six refusals is more than the five attempts a row gets: had they been
    // held against the messages, both would be retired for good by now.
    await until(() => backfill.pending == 0);
    expect(backfill.pausedReason, isNull);
    expect(provider.embedded, 2);
  });

  test('only the message the endpoint rejected is held against', () async {
    index(r'$good', 'fine');
    index(r'$bad', 'poison');
    index(r'$also', 'also fine');
    provider.rejects = 'poison';

    backfill.start();
    await until(() => backfill.pending == 0 && !backfill.running);

    expect(provider.embedded, 2);
    expect(backfill.pausedReason, isNull);
    expect(
      stores.search.nextEmbeddingBatch(),
      isEmpty,
      reason: 'the poison row sank past its attempts instead of looping',
    );
  });

  test(
    'an endpoint that rejects every message is paused, not believed',
    () async {
      index(r'$1', 'hello');
      index(r'$2', 'there');
      provider.rejectsAll = true;

      backfill.start();
      await until(() => backfill.pausedReason != null);

      expect(
        stores.search.nextEmbeddingBatch(),
        hasLength(2),
        reason: 'a wrong model name must not retire the whole history',
      );
    },
  );

  // Signing out, or a model change, disposes the backfill and closes the
  // stores while a batch may still be out at the endpoint. The pass that
  // comes back must not read the queue from the closed database.
  test(
    'a backfill disposed mid-batch leaves the closed stores alone',
    () async {
      final closing = WeftStores.inMemory();
      final doomed = EmbeddingBackfill(
        store: closing.search,
        provider: provider,
        settle: const Duration(milliseconds: 1),
      );
      closing.search.indexMessage(
        WeftMessage(
          eventId: r'$1',
          roomId: '!room:example.org',
          network: ChatNetwork.whatsapp,
          senderId: '@grace:example.org',
          senderName: 'Grace',
          timestamp: DateTime.utc(2026, 11, 17),
          kind: MessageKind.text,
          isOwn: false,
          body: 'hello',
        ),
        chatId: '!room:example.org',
      );
      provider.onEmbed = () {
        doomed.dispose();
        closing.dispose();
      };

      doomed.start();
      await until(() => provider.calls == 1);
      // Let the batch come back and the pass look at what is left.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.embedded, 1);
    },
  );

  test('retryNow ends a pause early', () async {
    index(r'$1', 'hello');
    provider.failNext(const EmbeddingException('unreachable'), times: 1);
    final patient = EmbeddingBackfill(
      store: stores.search,
      provider: provider,
      settle: const Duration(milliseconds: 1),
      firstRetry: const Duration(hours: 1),
    );
    addTearDown(patient.dispose);

    patient.start();
    await until(() => patient.pausedReason != null);

    await patient.retryNow();
    expect(patient.pending, 0);
    expect(patient.pausedReason, isNull);
  });

  // The backgrounded process is the one the built-in connection posts
  // notifications from. Indexing there is nobody's search and everybody's
  // battery, and it once took the whole process down with it.
  group('in the background', () {
    late ValueNotifier<bool> foreground;
    late EmbeddingBackfill gated;

    setUp(() {
      foreground = ValueNotifier(true);
      gated = EmbeddingBackfill(
        store: stores.search,
        provider: provider,
        foreground: foreground,
        settle: const Duration(milliseconds: 1),
        firstRetry: const Duration(milliseconds: 20),
        maxRetry: const Duration(milliseconds: 20),
      );
    });

    tearDown(() {
      gated.dispose();
      foreground.dispose();
    });

    test('nothing drains, and coming back catches up', () async {
      foreground.value = false;
      for (var i = 0; i < 40; i++) {
        index('\$$i', 'message $i');
      }

      gated.start();
      index(r'$late', 'arrived while away');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.calls, 0);
      expect(gated.running, isFalse);

      foreground.value = true;
      await until(() => gated.pending == 0 && !gated.running);
      expect(provider.embedded, 41);
    });

    test('a drain under way stops after the batch it is on', () async {
      for (var i = 0; i < 100; i++) {
        index('\$$i', 'message $i');
      }
      provider.onEmbed = () => foreground.value = false;

      gated.start();
      await until(() => provider.calls == 1 && !gated.running);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(provider.calls, 1, reason: 'no batch after the app left');
      expect(gated.pending, 68);

      provider.onEmbed = null;
      foreground.value = true;
      await until(() => gated.pending == 0 && !gated.running);
    });

    test('a retry after an endpoint failure waits for the app', () async {
      index(r'$1', 'hello');
      provider.failNext(
        // No failure kind: a socket that never connected, as in Doze.
        const EmbeddingException('unreachable'),
        times: 1,
      );

      gated.start();
      await until(() => gated.pausedReason != null);
      foreground.value = false;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(provider.calls, 1, reason: 'the retry timer must not fire');

      foreground.value = true;
      await until(() => gated.pending == 0);
      expect(gated.pausedReason, isNull);
    });
  });

  group('kept running after the app is left', () {
    late ValueNotifier<bool> foreground;
    late _RecordingHost host;
    late BackgroundWork work;
    late EmbeddingBackfill kept;
    late bool batteryLow;

    setUp(() {
      batteryLow = false;
      foreground = ValueNotifier(true);
      host = _RecordingHost();
      work = BackgroundWork(host: host, inFront: foreground);
      kept = EmbeddingBackfill(
        store: stores.search,
        provider: provider,
        foreground: foreground,
        work: work,
        settle: const Duration(milliseconds: 1),
        batteryLow: () async => batteryLow,
        batteryEvery: Duration.zero,
      );
      for (var i = 0; i < 100; i++) {
        index('\$$i', 'message $i');
      }
    });

    tearDown(() {
      kept.dispose();
      work.dispose();
      foreground.dispose();
    });

    test('a drain goes on to its end, then lets go', () async {
      provider.onEmbed = () => foreground.value = false;
      kept.start();
      await until(() => kept.pending == 0 && !kept.running);
      await work.settled;
      expect(provider.embedded, 100);
      expect(host.shown, isNotEmpty);
      expect(host.stops, 1);

      // Nothing new starts out there.
      index(r'$late', 'arrived while away');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kept.pending, 1);
    });

    test('it stops when the system ends the time, and catches up', () async {
      provider.onEmbed = () {
        if (provider.calls == 1) foreground.value = false;
        if (provider.calls == 2) host.onStopped();
      };
      kept.start();
      await until(() => provider.calls == 2 && !kept.running);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(provider.calls, 2);

      provider.onEmbed = null;
      foreground.value = true;
      await until(() => kept.pending == 0 && !kept.running);
      expect(provider.embedded, 100, reason: 'nothing twice');
    });

    test('a low battery stops it out there, not in front', () async {
      batteryLow = true;
      provider.onEmbed = () {
        if (provider.calls == 2) foreground.value = false;
      };
      kept.start();
      await until(() => provider.calls == 2 && !kept.running);
      await work.settled;
      expect(kept.pending, greaterThan(0));
      expect(host.shown, isNotEmpty);
      expect(host.stops, 1, reason: 'nothing runs, so nothing is held');

      foreground.value = true;
      await until(() => kept.pending == 0 && !kept.running);
      expect(provider.embedded, 100, reason: 'nothing twice');
    });

    test('the battery is asked again on the way, not only once', () async {
      provider.onEmbed = () {
        if (provider.calls == 1) foreground.value = false;
        if (provider.calls == 2) batteryLow = true;
      };
      kept.start();
      await until(() => provider.calls == 2 && !kept.running);
      await work.settled;
      expect(kept.pending, 36, reason: 'fine when the app was left, low since');
      expect(host.stops, 1);
    });

    test('Pause holds it until the user goes on', () async {
      provider.onEmbed = () => kept.pause();
      kept.start();
      await until(() => provider.calls == 1 && !kept.running);
      index(r'$more', 'one more');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(kept.paused, isTrue);
      expect(provider.calls, 1);

      provider.onEmbed = null;
      await kept.retryNow();
      expect(kept.paused, isFalse);
      expect(kept.pending, 0);
    });
  });

  test('an unreachable endpoint never starts a foreground service', () async {
    // The crash this guards: a backlog of 100 or more used to begin a
    // background-work job before the first request, and an endpoint that
    // failed at once ended it again — on Android, a foreground service
    // stopped before it could call startForeground, which kills the app.
    for (var i = 0; i < 150; i++) {
      index('\$$i', 'message $i');
    }
    provider.failNext(
      // No failure kind: a socket that never connected, as in Doze.
      const EmbeddingException('unreachable'),
      times: 1000,
    );
    final host = _RecordingHost();
    final foreground = ValueNotifier(true);
    addTearDown(foreground.dispose);
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        embeddingProviderProvider.overrideWithValue(provider),
        backgroundWorkProvider.overrideWithValue(BackgroundWork(host: host)),
        appInForegroundProvider.overrideWithValue(foreground),
      ],
    );
    addTearDown(container.dispose);

    final provided = container.read(embeddingBackfillProvider)!;
    await until(() => provided.pausedReason != null);

    expect(host.shown, isEmpty);
  });

  testWidgets('the app counts as in front until it is hidden', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final foreground = container.read(appInForegroundProvider);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(foreground.value, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(foreground.value, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(foreground.value, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(foreground.value, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(foreground.value, isTrue);
  });
}

class _RecordingHost implements BackgroundWorkHost {
  final shown = <BackgroundWorkStatus>[];

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    shown.add(status);
    return allowed;
  }

  bool allowed = true;
  int stops = 0;
  late void Function() onStopped;

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> tell(String title, {String? body, String? link}) async {}

  @override
  Future<void> resumeLater({
    required bool pending,
    required bool wifiOnly,
  }) async {}

  @override
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  }) => this.onStopped = onStopped;
}

class _ScriptedProvider implements EmbeddingProvider {
  final _inner = const HashingEmbeddingProvider(dimensions: 16);

  int embedded = 0;
  int calls = 0;
  void Function()? onEmbed;
  String? rejects;
  bool rejectsAll = false;
  EmbeddingException? _failure;
  int _failures = 0;

  void failNext(EmbeddingException error, {required int times}) {
    _failure = error;
    _failures = times;
  }

  @override
  String get modelId => _inner.modelId;

  @override
  int get dimensions => _inner.dimensions;

  @override
  Future<List<Int8List>> embed(List<String> texts) async {
    calls++;
    onEmbed?.call();
    if (_failures > 0) {
      _failures--;
      throw _failure!;
    }
    if (rejectsAll || rejects != null && texts.contains(rejects)) {
      throw const EmbeddingException(
        'input rejected',
        statusCode: 400,
        failure: EmbeddingFailure.other,
      );
    }
    embedded += texts.length;
    return _inner.embed(texts);
  }

  @override
  void dispose() {}
}
