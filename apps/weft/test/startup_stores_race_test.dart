import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/call_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/call/call_overlay.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show IndexKeyUnavailableException;

/// The grey screen of 15 December.
///
/// Restoring the Matrix session is local and takes milliseconds; opening the
/// stores is several keystore reads on one platform thread and, on a busy
/// phone, took longer. The session said "signed in" first, the call service —
/// built for the overlay that wraps every screen — read the stores, which
/// were not open, and failed. It only *read* them, so nothing ever rebuilt it:
/// the overlay rethrew that failure on every frame, and a release build drew
/// Flutter's grey error box over the whole window until the process died. On
/// the next start the same race could go the same way, which is why force
/// stopping did not help.
void main() {
  group('the session waits for the stores', () {
    late Completer<WeftStores> stores;
    late _InstantSession session;
    late ProviderContainer container;

    setUp(() {
      stores = Completer<WeftStores>();
      session = _InstantSession();
      container = ProviderContainer(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => stores.future),
          matrixSessionProvider.overrideWithValue(session),
          onlyWindowProvider.overrideWithValue(() async {}),
        ],
      );
      addTearDown(container.dispose);
    });

    test('and does not restore the login before they are open', () async {
      // As in the app, where the root widget starts opening the stores on
      // its first frame, before the auth gate asks for the session.
      container.listen(storesBootstrapProvider, (_, _) {});
      var ready = false;
      unawaited(
        container
            .read(sessionBootstrapProvider.future)
            .then((_) => ready = true),
      );
      await pumpEventQueue();

      // The race: a session that is up while the stores are not is the
      // window in which a synchronous read of the stores fails for good.
      expect(session.initialized, isFalse);
      expect(ready, isFalse);

      final opened = WeftStores.inMemory();
      addTearDown(opened.dispose);
      stores.complete(opened);
      await pumpEventQueue();

      expect(session.initialized, isTrue);
      expect(ready, isTrue);
      expect(
        container.read(sessionBootstrapProvider).value,
        WeftSessionState.ready,
      );
    });
  });

  group('a key store that does not answer', () {
    /// The app from the root widget down, as far as this is about: it asks
    /// for the stores on its first frame and starts everything that needs
    /// them when the session says it begins.
    ({ProviderContainer container, _InstantSession session, List<Object> work})
    start(Future<WeftStores> Function() open) {
      final session = _InstantSession();
      final work = <Object>[];
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => open()),
          matrixSessionProvider.overrideWithValue(session),
          onlyWindowProvider.overrideWithValue(() async {}),
        ],
      );
      addTearDown(container.dispose);
      container
        ..listen(storesBootstrapProvider, (_, _) {}, onError: (_, _) {})
        ..listen(sessionStateProvider, (before, now) {
          if (!sessionBegins(before?.value, now.value)) return;
          // What notifications, device sync, reminders and the rest do.
          try {
            work.add(container.read(storesProvider));
          } on Object {
            work.add('nothing to work with');
          }
        }, onError: (_, _) {});
      return (container: container, session: session, work: work);
    }

    WeftStores working() {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      return stores;
    }

    test('starts everything once it does, without a restart', () async {
      var silent = true;
      final stores = working();
      final app = start(
        () async =>
            silent ? throw const IndexKeyUnavailableException() : stores,
      );
      await pumpEventQueue();
      expect(app.session.initialized, isFalse);
      expect(app.work, isEmpty);

      // Asked again twice in vain, as the waiting screen does.
      for (var i = 0; i < 2; i++) {
        app.container.invalidate(storesBootstrapProvider);
        await pumpEventQueue();
        expect(app.work, isEmpty);
      }

      silent = false;
      app.container.invalidate(storesBootstrapProvider);
      await pumpEventQueue();
      expect(app.session.initialized, isTrue);
      expect(app.work, [stores]);
      expect(
        app.container.read(sessionStateProvider).value,
        WeftSessionState.ready,
      );
    });

    test('that is only slow delays the start and nothing else', () async {
      final late = Completer<WeftStores>();
      final app = start(() => late.future);
      await pumpEventQueue();
      expect(app.work, isEmpty);
      final stores = working();
      late.complete(stores);
      await pumpEventQueue();
      expect(app.work, [stores]);
    });
  });

  group('a call service that failed', () {
    testWidgets('costs the calls, not the app', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            callServiceProvider.overrideWith(
              (ref) =>
                  throw StateError('Stores read before bootstrap completed'),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            builder: (context, child) =>
                CallOverlay(child: child ?? const SizedBox.shrink()),
            home: const Scaffold(body: Center(child: Text('the inbox'))),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('the inbox'), findsOneWidget);
      expect(find.byType(ErrorWidget), findsNothing);
    });
  });
}

/// A session whose restore is instant and local, as it is on a phone.
class _InstantSession extends WeftMatrixSession {
  bool initialized = false;

  @override
  Future<WeftSessionState> initialize() async {
    initialized = true;
    return WeftSessionState.ready;
  }

  @override
  Stream<WeftSessionState> get states => const Stream.empty();
}
