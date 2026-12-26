import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/inbox/inbox_preview.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/services/account/account_deletion.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/push_registration.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'support/first_start_parts.dart';

/// The pages between signing in and the chat list, and what they leave for
/// later.
void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  final firstDay = DateTime(2026, 3, 1, 22);
  final nextDay = DateTime(2026, 3, 2, 7);

  group('what is kept', () {
    test('a new user starts with Clean, without having chosen it', () {
      final start = FirstStart(stores.settings)..creating();
      expect(start.open, isTrue);
      expect(stores.settings.getString(WeftSettings.design), isNull);
      final container = ProviderContainer(
        overrides: [storesProvider.overrideWithValue(stores)],
      );
      addTearDown(container.dispose);
      expect(container.read(appearanceProvider).design, WeftDesign.clean);
    });

    test('somebody who used Sennit here before keeps their design', () {
      stores.settings.setBool(WeftSettings.onboardingDone, value: true);
      FirstStart(stores.settings).creating();
      expect(stores.settings.getString(WeftSettings.designDefault), isNull);
    });

    test('a sign-up that came to nothing leaves nothing behind', () {
      FirstStart(stores.settings)
        ..creating()
        ..notCreated();
      expect(stores.settings.getString(WeftSettings.designDefault), isNull);
      expect(FirstStart(stores.settings).createdHere, isFalse);
    });

    test('what can wait, waits for another day', () {
      final start = FirstStart(stores.settings)..creating();
      expect(start.laterDay(nextDay), isFalse, reason: 'not through yet');
      start.finish(firstDay);
      expect(start.open, isFalse);
      expect(start.laterDay(firstDay), isFalse);
      expect(start.laterDay(nextDay), isTrue);
    });

    test('an install from before is not made to wait', () {
      stores.settings.setBool(WeftSettings.onboardingDone, value: true);
      expect(FirstStart(stores.settings).laterDay(firstDay), isTrue);
    });
  });

  group('the pages', () {
    var done = false;
    late VoidCallback connected;

    Future<void> pump(WidgetTester tester, {bool storeBuild = true}) async {
      done = false;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            storesProvider.overrideWithValue(stores),
            clockProvider.overrideWithValue(() => firstDay),
            ownUserIdProvider.overrideWithValue('@anna:example.org'),
            offerSennitPushProvider.overrideWithValue(storeBuild),
            pushTransportProvider.overrideWith(
              (ref) async => storeBuild ? _Push() : null,
            ),
            notificationServiceProvider.overrideWith((ref) async => null),
            firstStartPartsProvider.overrideWithValue(
              fakeFirstStartParts(
                messengers: (onConnected) {
                  connected = onConnected;
                  return const Text('messengers');
                },
              ),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: FirstStartScreen(onDone: () => done = true),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    testWidgets('a new account: design, messengers, notifications', (
      tester,
    ) async {
      FirstStart(stores.settings).creating();
      await pump(tester);
      expect(find.text('preview clean'), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      await tap(tester, 'Bold');
      expect(find.text('preview bold'), findsOneWidget);
      expect(stores.settings.getString(WeftSettings.design), 'bold');

      await tap(tester, 'Continue');
      expect(find.text('Connect your messengers'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      connected();
      await tester.pumpAndSettle();
      await tap(tester, 'Continue');

      expect(find.text('Get told about new messages?'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
      await tap(tester, 'Not now');
      expect(done, isTrue);
      expect(stores.settings.getString(WeftSettings.notifyPushMode), isNull);
      expect(FirstStart(stores.settings).open, isFalse);
    });

    testWidgets('going on without a tap chooses no design', (tester) async {
      FirstStart(stores.settings).creating();
      await pump(tester);
      await tap(tester, 'Continue');
      expect(stores.settings.getString(WeftSettings.design), isNull);
      expect(stores.settings.getString(WeftSettings.designDefault), 'clean');
    });

    testWidgets('an account from before: no messengers, and its design', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('preview ${WeftDesign.current.id}'), findsOneWidget);
      await tap(tester, 'Continue');
      expect(find.text('Get told about new messages?'), findsOneWidget);
    });

    testWidgets('a restart goes on where it was left, and back works', (
      tester,
    ) async {
      FirstStart(stores.settings).creating();
      await pump(tester);
      await tap(tester, 'Continue');
      await pump(tester);
      expect(find.text('Connect your messengers'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Choose your look'), findsOneWidget);
    });

    testWidgets('a build without a gateway explains its own connection', (
      tester,
    ) async {
      FirstStart(stores.settings)
        ..creating()
        ..page = 2;
      await pump(tester, storeBuild: false);
      expect(find.text('Never sent'), findsNothing);
      expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
    });

    testWidgets('turning notifications on agrees to what the page says', (
      tester,
    ) async {
      FirstStart(stores.settings)
        ..creating()
        ..page = 2;
      await pump(tester);
      expect(find.text('Never sent'), findsOneWidget);
      await tester.tap(find.text('Turn on notifications'));
      // The spinner stays until the chat list takes the page's place.
      await tester.pump(const Duration(seconds: 1));
      expect(
        stores.settings.getString(WeftSettings.notifyPushMode),
        PushGatewayMode.sennit.name,
      );
      expect(done, isTrue);
    });
  });

  for (final design in WeftDesign.offered) {
    testWidgets('the preview draws ${design.id} and touches nothing', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(780, 1400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final before = stores.settings.all();
      final app = ReceivePort();
      IsolateNameServer.removePortNameMapping(kAppClientPortName);
      IsolateNameServer.registerPortWithName(app.sendPort, kAppClientPortName);
      addTearDown(() {
        IsolateNameServer.removePortNameMapping(kAppClientPortName);
        app.close();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storesProvider.overrideWithValue(stores)],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(design: design),
            home: InboxPreview(design: design),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(tester.takeException(), isNull);
      // Whoever waits longest comes first in Now.
      final first = design == WeftDesign.now ? 'Noah' : 'Mia';
      expect(find.text(first), findsWidgets);
      expect(stores.settings.all(), before);
      // A picture has no account: it neither opens the app's database nor
      // takes the app's place as the one with the client.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(InboxShell)),
      );
      expect(
        container.read(sessionBootstrapProvider).value,
        WeftSessionState.loggedOut,
      );
      expect(container.read(matrixSessionProvider).isInitialized, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(
        IsolateNameServer.lookupPortByName(kAppClientPortName),
        app.sendPort,
      );
    });
  }

  group('the notes over the chats', () {
    late List<Chat> chats;

    ProviderContainer container() {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
          chatsProvider.overrideWith((ref) => Stream.value(chats)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(chatsProvider, (_, _) {});
      return container;
    }

    setUp(() => chats = const []);

    test('the designs are pointed out once, to who was here before', () async {
      stores.settings.setBool(WeftSettings.onboardingDone, value: true);
      expect(container().read(designNoteProvider), isTrue);
      stores.settings.setBool(WeftSettings.designNoteClosed, value: true);
      expect(container().read(designNoteProvider), isFalse);
    });

    test('not to somebody who chose one, or has just started', () {
      FirstStart(stores.settings)
        ..creating()
        ..finish(firstDay);
      expect(container().read(designNoteProvider), isFalse);
      stores.settings
        ..remove(WeftSettings.designNoteClosed)
        ..remove(WeftSettings.designDefault)
        ..setString(WeftSettings.design, WeftDesign.bold.id);
      expect(container().read(designNoteProvider), isFalse);
    });

    test(
      'contacts are offered once a messenger with numbers has a chat',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        FirstStart(stores.settings)
          ..creating()
          ..finish(firstDay);

        Future<bool> offered(ChatNetwork network) async {
          chats = [_chat(network)];
          final c = container();
          await c.read(chatsProvider.future);
          return c.read(contactsNoteProvider);
        }

        expect(await offered(ChatNetwork.matrix), isFalse);
        expect(await offered(ChatNetwork.discord), isFalse);
        expect(await offered(ChatNetwork.whatsapp), isTrue);
        stores.settings.remove(WeftSettings.contactsOffered);
        expect(await offered(ChatNetwork.whatsapp), isFalse);
      },
    );
  });
}

Chat _chat(ChatNetwork network) => Chat(
  id: '!a:example.org',
  title: 'Mia',
  isGroup: false,
  unreadCount: 0,
  activityAt: DateTime(2026),
  sources: [
    ChatSource(
      roomId: '!a:example.org',
      network: network,
      handleId: 'a',
      unread: 0,
    ),
  ],
);

class _Push implements PushTransport {
  @override
  Future<String?> token() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
