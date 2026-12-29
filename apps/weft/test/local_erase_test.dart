import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/auth_gate.dart';
import 'package:weft/features/auth/index_screens.dart';
import 'package:weft/features/auth/login_screen.dart';
import 'package:weft/features/lock/app_lock.dart';
import 'package:weft/services/account/account_deletion.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// Removing an account from a device that cannot be emptied, as when its disk
/// is full: the rest goes, the person is told, and nobody signs in before it
/// is finished.
void main() {
  late _Secrets secrets;
  late _Session session;

  setUp(() {
    secrets = _Secrets();
    session = _Session();
  });

  /// As a full disk does: nothing can be deleted from the index.
  void fillDisk(WeftDatabase db) => db.raw.execute(
    'CREATE TRIGGER stuck BEFORE DELETE ON settings '
    "BEGIN SELECT RAISE(ABORT, 'full'); END",
  );
  void makeRoom(WeftDatabase db) => db.raw.execute('DROP TRIGGER stuck');

  group('erasing this device', () {
    late Directory directory;
    late WeftStores stores;
    late ProviderContainer container;

    setUp(() async {
      directory = Directory.systemTemp.createTempSync('weft-erase-');
      stores = await WeftStores.open(
        directoryOverride: p.join(directory.path, 'weft.db'),
        secretStore: secrets,
      );
      stores
        ..llmApiKey = 'a token'
        ..settings.setString('saved', 'before');
      container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          matrixSessionProvider.overrideWithValue(session),
        ],
      );
    });
    tearDown(() {
      container.dispose();
      stores.dispose();
      directory.deleteSync(recursive: true);
    });

    void expectOwed() {
      expect(container.read(localEraseProvider), LocalErase.owed);
      expect(stores.db.eraseOwed, isTrue);
    }

    for (final (what, provider) in [
      ('removing the account', forgetAccountProvider),
      ('resetting the app lock', appLockResetProvider),
    ]) {
      test('by $what goes on past an index that stays', () async {
        fillDisk(stores.db);
        await container.read(provider)();
        expectOwed();
        expect(secrets.erased, 1);
        expect(session.cleared, 1);
        expect(stores.llmApiKey, isNull);

        makeRoom(stores.db);
        await container.read(localEraseProvider.notifier).erase();
        expect(container.read(localEraseProvider), LocalErase.none);
        expect(stores.db.eraseOwed, isFalse);
        expect(stores.settings.getString('saved'), isNull);
      });
    }

    test('goes on past a Matrix database that stays', () async {
      session.stuck = true;
      await container.read(forgetAccountProvider)();
      expectOwed();
      expect(secrets.erased, 1);
      expect(stores.settings.getString('saved'), isNull);
    });

    test('is owed as well when the secrets stay', () async {
      secrets.stuck = true;
      await container.read(forgetAccountProvider)();
      expectOwed();
      expect(stores.settings.getString('saved'), isNull);
    });

    test(
      'again spares who signed in after another window finished it',
      () async {
        fillDisk(stores.db);
        await container.read(forgetAccountProvider)();
        makeRoom(stores.db);
        File(p.join(directory.path, 'weft.db.erase-abc')).deleteSync();
        stores.settings.setString('saved', 'after');
        // This window only knows what it saw.
        expect(container.read(localEraseProvider), LocalErase.owed);
        await container.read(localEraseProvider.notifier).erase();
        expect(container.read(localEraseProvider), LocalErase.none);
        expect(secrets.erased, 1);
        expect(session.cleared, 1);
        expect(stores.settings.getString('saved'), 'after');
        // Its own account is gone from the device, and from its memory too.
        expect(session.forgotten, 1);
      },
    );

    test(
      'names the sign-in that is to go, and later only takes that',
      () async {
        session.stuck = true;
        await container.read(forgetAccountProvider)();
        expect(stores.db.eraseMarks, {'abc'});
        expect(session.asked, [null]);
        session.stuck = false;
        await container.read(localEraseProvider.notifier).erase();
        expect(session.asked, [
          null,
          {'abc'},
        ]);
        expect(stores.db.eraseOwed, isFalse);
      },
    );

    test('does not wait for good for a keychain that never answers', () async {
      secrets.silent = true;
      container.read(localEraseProvider.notifier).patience = const Duration(
        milliseconds: 20,
      );
      await container
          .read(forgetAccountProvider)()
          .timeout(const Duration(seconds: 5));
      expectOwed();
    });
  });

  Future<ProviderContainer> pumpGate(
    WidgetTester tester,
    WeftStores stores,
  ) async {
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => stores),
          matrixSessionProvider.overrideWithValue(session),
          sessionStateProvider.overrideWith(
            (ref) => Stream.value(WeftSessionState.loggedOut),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return MaterialApp(
              localizationsDelegates: weftLocalizationsDelegates,
              supportedLocales: weftSupportedLocales,
              theme: WeftTheme.build(surface: WeftSurface.touch),
              home: const AuthGate(),
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return container;
  }

  testWidgets('the gate says so in place of the sign-in, until it is done', (
    tester,
  ) async {
    final stores = WeftStores.inMemory(secretStore: secrets);
    addTearDown(stores.dispose);
    stores.settings.setString('saved', 'before');
    final container = await pumpGate(tester, stores);
    expect(find.byType(LoginScreen), findsOneWidget);

    fillDisk(stores.db);
    await tester.runAsync(() => container.read(forgetAccountProvider)());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(EraseOwedScreen), findsOneWidget);
    expect(find.text('Not everything could be removed yet'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);

    makeRoom(stores.db);
    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(EraseOwedScreen), findsNothing);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(stores.settings.getString('saved'), isNull);
  });

  testWidgets('the gate says so as well when an earlier start or another '
      'window left it', (tester) async {
    final directory = Directory.systemTemp.createTempSync('weft-erase-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final path = p.join(directory.path, 'weft.db');
    final stores = await tester.runAsync(
      () => WeftStores.open(directoryOverride: path, secretStore: secrets),
    );
    addTearDown(stores!.dispose);
    File('$path.erase').createSync();
    await pumpGate(tester, stores);
    expect(find.byType(EraseOwedScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });
}

class _Secrets extends SecretStore {
  int erased = 0;
  bool stuck = false;
  bool silent = false;

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> eraseAll() async {
    if (silent) return Completer<void>().future;
    if (stuck) throw const SecretsBusy();
    erased++;
  }
}

class _Session implements WeftMatrixSession {
  int cleared = 0;
  bool stuck = false;

  @override
  Future<void> logout() async => throw const SocketException('offline');

  @override
  Future<String?> prepareErase() async => 'abc';

  int forgotten = 0;

  @override
  Future<void> forgetRemoved() async => forgotten++;

  final asked = <Set<String>?>[];

  @override
  Future<void> clearLocalData({Set<String>? onlyOf}) async {
    asked.add(onlyOf);
    if (stuck) throw StateError('full');
    cleared++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
