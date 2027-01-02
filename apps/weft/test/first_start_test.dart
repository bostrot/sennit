import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/counts_opened.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/usage_question.dart';
import 'package:weft/app/usage_stats_providers.dart';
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
    late List<String> sent;

    Future<void> pump(WidgetTester tester, {bool storeBuild = true}) async {
      done = false;
      sent = [];
      // In front, or nothing would be counted after a yes either.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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
            systemVersionProvider.overrideWith((ref) async => 16),
            usageSenderProvider.overrideWithValue(
              ({required name, required page, required props}) async =>
                  sent.add(name),
            ),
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
            // As the app has it, above everything.
            builder: (_, child) => CountsOpened(child: child!),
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
      expect(find.text('May Sennit count how it is used?'), findsOneWidget);
      expect(done, isFalse);
      await tap(tester, 'Skip');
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
      await tester.pumpAndSettle();
      expect(
        stores.settings.getString(WeftSettings.notifyPushMode),
        PushGatewayMode.sennit.name,
      );
      expect(find.text('May Sennit count how it is used?'), findsOneWidget);
    });

    group('may the use be counted', () {
      /// The last page, in a new install.
      Future<void> last(WidgetTester tester) async {
        FirstStart(stores.settings)
          ..creating()
          ..page = 3;
        await pump(tester);
        await tester.pump(UsageAnswers.rest);
      }

      final question = find.text('May Sennit count how it is used?');
      String? kept() => stores.settings.getString(WeftSettings.usageAllowed);

      testWidgets('says all of it, with nothing chosen', (tester) async {
        await last(tester);
        expect(question, findsOneWidget);
        expect(
          find.text(
            'We count app starts, pages opened, messengers connected and '
            'features used, with app version, system, country and city. No '
            'lasting ID, and never your chats or contacts. We use Plausible, '
            'a privacy-friendly analytics tool.',
          ),
          findsOneWidget,
        );
        final yes = find.widgetWithText(FilledButton, 'Allow');
        final no = find.widgetWithText(FilledButton, 'No thanks');
        expect(tester.getSize(yes), tester.getSize(no));
        expect(tester.getTopLeft(yes).dy, tester.getTopLeft(no).dy);
        expect(tester.widget<FilledButton>(yes).autofocus, isFalse);
        expect(kept(), isNull);
        expect(sent, isEmpty);
      });

      for (final (answer, value) in const [
        ('Allow', 'true'),
        ('No thanks', 'false'),
        ('Skip', 'false'),
      ]) {
        testWidgets('"$answer" goes on, and counts only after a yes', (
          tester,
        ) async {
          await last(tester);
          expect(sent, isEmpty);
          await tap(tester, answer);
          expect(done, isTrue);
          expect(kept(), value);
          expect(sent, answer == 'Allow' ? ['App opened'] : isEmpty);
          // A yes from before is never made up out of it.
          expect(stores.settings.getString(WeftSettings.usageStats), isNull);

          // Another account created here later does not bring it back.
          FirstStart(stores.settings)
            ..creating()
            ..page = 3;
          await pump(tester);
          expect(question, findsNothing);
        });
      }

      testWidgets('a double tap on the page before is no answer', (
        tester,
      ) async {
        // A phone, where the buttons of both pages are in one place.
        tester.view
          ..physicalSize = const Size(390, 844)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        // Both sides of the middle: one answer is under each.
        for (final side in [-40.0, 40.0]) {
          for (final gap in [40, 80, 120, 200, 300, 500]) {
            FirstStart(stores.settings)
              ..creating()
              ..page = 2;
            await pump(tester);
            final at = tester.getCenter(find.text('Not now')) + Offset(side, 0);
            await tester.tapAt(at);
            await tester.pump();
            await tester.pump(Duration(milliseconds: gap));
            await tester.tapAt(at);
            await tester.pumpAndSettle();
            final reason = '$side $gap';
            expect(done, isFalse, reason: reason);
            expect(question, findsOneWidget, reason: reason);
            expect(kept(), isNull, reason: reason);
            expect(sent, isEmpty, reason: reason);
          }
        }
        // The same place, once the page has been there for a moment.
        await tester.pump(UsageAnswers.rest);
        await tap(tester, 'Allow');
        expect(done, isTrue);
        expect(kept(), 'true');
      });

      testWidgets('nor is Enter pressed twice there', (tester) async {
        for (final gap in [0, 40, 100, 200, 300]) {
          FirstStart(stores.settings)
            ..creating()
            ..page = 2;
          await pump(tester);
          Focus.of(tester.element(find.text('Not now'))).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          if (gap > 0) {
            await tester.pump();
            await tester.pump(Duration(milliseconds: gap));
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(done, isFalse, reason: '$gap');
          expect(question, findsOneWidget, reason: '$gap');
          expect(kept(), isNull, reason: '$gap');
          expect(sent, isEmpty, reason: '$gap');
        }
      });

      testWidgets('takes the keyboard and a screen reader after a moment', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await last(tester);
        final yes = tester.getSemantics(find.text('Allow'));
        expect(
          yes,
          isSemantics(isButton: true, hasTapAction: true, label: 'Allow'),
        );
        tester.semantics.tap(find.semantics.byLabel('Allow'));
        await tester.pumpAndSettle();
        expect(kept(), 'true');
        semantics.dispose();

        stores.settings.remove(WeftSettings.usageAllowed);
        await last(tester);
        // Back, skip, the policy, no, yes.
        bool onAllow() =>
            Focus.of(tester.element(find.text('Allow'))).hasPrimaryFocus;
        for (var i = 0; i < 6 && !onAllow(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(onAllow(), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(kept(), 'true');
      });

      testWidgets('closing the app is no answer, and sends nothing', (
        tester,
      ) async {
        await last(tester);
        await tester.pumpWidget(const SizedBox());
        expect(kept(), isNull);
        await pump(tester);
        expect(question, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(question, findsNothing);
        expect(kept(), isNull);
        expect(sent, isEmpty);
      });

      for (final yes in [true, false]) {
        testWidgets('not asked after an earlier ${yes ? 'yes' : 'no'}', (
          tester,
        ) async {
          stores.settings
            ..setBool(WeftSettings.usageStatsAsked, value: true)
            ..setBool(WeftSettings.usageStats, value: yes);
          FirstStart(stores.settings)
            ..creating()
            ..page = 2;
          await pump(tester);
          await tap(tester, 'Not now');
          expect(done, isTrue);
          expect(kept(), isNull);
          expect(stores.settings.getBool(WeftSettings.usageStats), yes);
        });
      }

      testWidgets('nor when that arrives from another device meanwhile', (
        tester,
      ) async {
        FirstStart(stores.settings)
          ..creating()
          ..page = 2;
        await pump(tester);
        stores.settings.setBool(WeftSettings.usageStats, value: true);
        await tap(tester, 'Not now');
        expect(done, isTrue);

        stores.settings.remove(WeftSettings.usageStats);
        await last(tester);
        stores.settings.setBool(WeftSettings.usageStats, value: true);
        await tap(tester, 'Skip');
        expect(done, isTrue);
        expect(kept(), isNull);
        expect(stores.settings.getBool(WeftSettings.usageStats), isTrue);
      });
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
