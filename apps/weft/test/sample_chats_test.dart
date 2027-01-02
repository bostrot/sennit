import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/menus.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/sample_chats.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/data/sample_repository.dart';
import 'package:weft/features/auth/auth_gate.dart';
import 'package:weft/features/chat/emoji_picker_sheet.dart';
import 'package:weft/features/chat/target_chat_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/sample_chats.dart';
import 'package:weft/features/todo/sample_todo_page.dart';
import 'package:weft/features/todo/todo_card.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/first_start_parts.dart';
import 'support/sample_chats.dart';

const _look = 'Look around with sample chats';

/// The sample chats on the welcome page: a look at the app with no account,
/// out of which nothing goes and of which nothing stays.
void main() {
  late WeftStores stores;
  late StreamController<WeftSessionState> states;
  late _Network network;
  late Set<String> channels;

  setUp(() {
    stores = WeftStores.inMemory();
    states = StreamController<WeftSessionState>.broadcast();
    network = _Network();
    channels = {};
  });
  tearDown(() async {
    await states.close();
    stores.dispose();
  });

  /// The app from its start: a new run each time it is called.
  Future<void> start(
    WidgetTester tester, {
    WeftSessionState state = WeftSessionState.loggedOut,
    Size size = const Size(390, 844),
    Locale? locale,
    double textScale = 1,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = network;
    IOOverrides.global = network.sockets;
    addTearDown(() {
      HttpOverrides.global = null;
      IOOverrides.global = null;
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.allMessagesHandler = (channel, handler, message) {
      channels.add(channel);
      return handler?.call(message) ?? Future.value();
    };
    addTearDown(() => messenger.allMessagesHandler = null);
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
          sessionStateProvider.overrideWith((ref) async* {
            yield state;
            yield* states.stream;
          }),
          matrixSessionProvider.overrideWithValue(_Session()),
          accountKeysSetupProvider.overrideWithValue(_Setup()),
          firstStartPartsProvider.overrideWithValue(fakeFirstStartParts()),
          sampleChatsProvider.overrideWithValue(sampleChats),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: ref
                .watch(appearanceProvider)
                .themeFor(Brightness.light, surface: surface),
            locale: locale,
            navigatorKey: navigator,
            // As `main.dart` has them around the navigator.
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: WeftMenuBar(
                navigatorKey: navigator,
                child: WeftShortcuts(navigatorKey: navigator, child: child!),
              ),
            ),
            home: const AuthGate(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Finder row(String title) =>
      find.byWidgetPredicate((w) => w is LiveChatTile && w.chat.title == title);

  Future<void> openChat(WidgetTester tester, String title) async {
    if (row(title).evaluate().isEmpty) {
      // The list only builds what is near the window.
      await tester.scrollUntilVisible(
        row(title),
        60,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await tester.ensureVisible(row(title));
    await tester.pumpAndSettle();
    await tester.tap(row(title));
    await tester.pumpAndSettle();
  }

  /// The to-do list, from wherever the list of chats is scrolled to.
  Future<void> openTodos(WidgetTester tester) async {
    final door = find.byIcon(Icons.checklist_rounded);
    if (door.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        door,
        -60,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await tester.ensureVisible(door);
    await tester.pumpAndSettle();
    await tester.tap(door);
    await tester.pumpAndSettle();
  }

  Future<void> write(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
  }

  Finder inChat(String text) => find.descendant(
    of: find.byType(TargetChatView),
    matching: find.text(text, findRichText: true),
  );

  ProviderContainer inside(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(LiveChatTile, skipOffstage: false).first),
    listen: false,
  );

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets('one tap from the welcome page, and nothing is sent', (
    tester,
  ) async {
    await start(tester);
    await tapText(tester, _look);
    expect(find.text('Sample chats'), findsOneWidget);
    expect(find.byType(LiveChatTile), findsWidgets);

    // Both messengers of one person in one conversation.
    await openChat(tester, 'Mia');
    expect(find.text('WhatsApp · Signal'), findsOneWidget);
    expect(inChat('See you at three!'), findsOneWidget);
    await tester.drag(find.byType(TargetChatView), const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(
      find.text('Are you coming to the flea market on Saturday?'),
      findsOneWidget,
    );
    expect(find.textContaining('Sennit shows it as one chat'), findsOneWidget);
    expect(find.text('Sample chats'), findsOneWidget);

    // An answer, also with a link in it, which stays words.
    await write(tester, 'On my way https://example.org');
    expect(inChat('On my way https://example.org'), findsOneWidget);
    await tester.tap(inChat('On my way https://example.org'));
    await tester.pumpAndSettle();
    await back(tester);
    expect(find.textContaining('On my way'), findsOneWidget, reason: 'in row');

    // The to-dos, ticked off, and the chat one came from.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    await tapText(tester, 'To-do list');
    expect(find.byType(TodoCard), findsNWidgets(3));
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Edit to-do'), findsNothing);
    await tapText(tester, 'Book a table for Friday');
    expect(inChat('Dinner on Friday?'), findsOneWidget);
    await back(tester);
    await back(tester);

    // What needs an account says so.
    for (final what in [
      'Connect your messengers',
      'Make calls',
      'Get suggested replies',
    ]) {
      await tapText(tester, what);
      expect(find.widgetWithText(FilledButton, 'Create account'), findsOne);
      await tapText(tester, 'Not now');
    }
    // Longer than anything here waits before it does something.
    await tester.pump(const Duration(minutes: 5));

    expect(network.calls, isEmpty);
    expect(
      channels.where((c) => !c.startsWith('flutter/')),
      isEmpty,
      reason: 'contacts, notifications, calendar, key store: none is asked',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving takes everything along', (tester) async {
    await start(tester);
    final before = _dump(stores);
    await tapText(tester, _look);
    final first = inside(tester);
    final sample = first.read(storesProvider);
    expect(sample, isNot(same(stores)));
    await openChat(tester, 'Jonas');
    await write(tester, 'Only here');
    await tester.enterText(find.byType(TextField), 'half a thought');
    await back(tester);
    await back(tester);

    expect(find.byType(SampleChats), findsNothing);
    expect(find.text(_look), findsOneWidget);
    expect(_dump(stores), before, reason: 'the app’s own store is untouched');
    expect(() => first.read(chatsProvider), throwsStateError);
    expect(() => sample.settings.getString('x'), throwsA(anything));

    // And a second look starts anew.
    await tapText(tester, _look);
    expect(find.textContaining('Only here'), findsNothing);
    await openChat(tester, 'Jonas');
    expect(find.textContaining('Only here'), findsNothing);
    expect(find.text('half a thought'), findsNothing);
  });

  testWidgets('an account made from in there starts clean', (tester) async {
    await start(tester);
    final before = _dump(stores);
    await tapText(tester, _look);
    await openChat(tester, 'Mia');
    await write(tester, 'Only here');
    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();
    expect(find.byType(SampleChats), findsNothing);
    expect(find.byType(TextField), findsWidgets, reason: 'the form');
    expect(_dump(stores), before);

    states.add(WeftSessionState.ready);
    await tester.pumpAndSettle();
    expect(find.byType(SampleChats), findsNothing);
    expect(find.text('Sample chats'), findsNothing);
    final app = ProviderScope.containerOf(
      tester.element(find.byType(AuthGate)),
      listen: false,
    );
    expect(app.read(todoListProvider), isEmpty);
    expect(app.read(storesProvider), same(stores));
  });

  testWidgets('signing in is one tap away, too', (tester) async {
    await start(tester);
    await tapText(tester, _look);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.byType(SampleChats), findsNothing);
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('a start after a crash is the welcome page', (tester) async {
    await start(tester);
    final before = _dump(stores);
    await tapText(tester, _look);
    await openChat(tester, 'Mia');
    await write(tester, 'Only here');
    // What the next run would find on the device while they are open.
    expect(_dump(stores), before);
    await start(tester);
    expect(find.byType(SampleChats), findsNothing);
    expect(find.text(_look), findsOneWidget);
  });

  for (final state in WeftSessionState.values) {
    if (state == WeftSessionState.loggedOut) continue;
    testWidgets('no way in while ${state.name}', (tester) async {
      await start(tester, state: WeftSessionState.loggedOut);
      await tapText(tester, _look);
      // Somebody is signed in while they are open.
      states.add(state);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(SampleChats), findsNothing);
      expect(find.text(_look), findsNothing);
    });
  }

  testWidgets('beside each other on a wide window', (tester) async {
    await start(tester, size: const Size(1200, 800));
    await tapText(tester, _look);
    expect(find.text('See you at three!'), findsWidgets);
    await tester.tap(row('Noah'));
    await tester.pumpAndSettle();
    expect(row('Mia'), findsOneWidget);
    expect(find.text('The new place on the corner is open'), findsOneWidget);
    await tapText(tester, 'To-do list');
    expect(find.byType(SampleTodoPage), findsOneWidget);
  });

  testWidgets('a screen reader finds the line on every page', (tester) async {
    final handle = tester.ensureSemantics();
    await start(tester);
    await tapText(tester, _look);
    void line(String page) {
      final read = _read(tester);
      expect(
        read,
        containsAll([
          'Sample chats',
          'Create account',
          'Sign in',
          'Back to the welcome page',
        ]),
        reason: page,
      );
    }

    line('list');
    await openChat(tester, 'Mia');
    line('chat');
    expect(_read(tester).where((l) => l.contains('Jonas')), isEmpty);
    await back(tester);
    await openTodos(tester);
    line('to-dos');
    handle.dispose();
  });

  testWidgets('the emoji are the samples’ own', (tester) async {
    stores.settings.setJson(kReactionRecentsSetting, {
      'keys': ['🦄'],
    });
    await start(tester);
    final before = '${stores.settings.all()}';
    await tapText(tester, _look);
    await openChat(tester, 'Mia');
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsOneWidget);
    expect(find.text('🦄'), findsNothing);

    await tester.tap(find.byType(PopupMenuButton<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuItem<int>).at(3));
    await tester.pumpAndSettle();
    expect('${stores.settings.all()}', before);
    // Over the page, below the line.
    expect(find.text('Sample chats').hitTestable(), findsOneWidget);
  });

  for (final what in ['Copy text', 'Done']) {
    testWidgets('no menu is left over the real chats: $what', (tester) async {
      await start(tester);
      await tapText(tester, _look);
      await openChat(tester, 'Mia');
      await tester.longPress(inChat('See you at three!'));
      await tester.pumpAndSettle();
      if (what == 'Done') await tapText(tester, 'Select text');
      expect(find.text(what), findsOneWidget);
      states.add(WeftSessionState.ready);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      tester.takeException();
      expect(find.byType(SampleChats), findsNothing);
      expect(find.text(what), findsNothing);
    });
  }

  testWidgets(
    'on a Mac the emoji open at their button',
    (tester) async {
      await start(
        tester,
        size: const Size(1200, 800),
        surface: WeftSurface.mac,
      );
      await tapText(tester, _look);
      final button = find.byTooltip('Emoji and stickers');
      await tester.tap(button);
      await tester.pumpAndSettle();
      final gap =
          tester.getRect(button).top -
          tester.getRect(find.byType(EmojiPicker)).bottom;
      expect(gap, inInclusiveRange(0, 16));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final locale in AppL10n.supportedLocales) {
    for (final size in const [Size(320, 568), Size(375, 667)]) {
      testWidgets('$locale at the largest text on ${size.width.round()} wide', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        final l10n = lookupAppL10n(locale);
        await start(tester, size: size, locale: locale, textScale: 3.1);
        // The page before it is not what is looked at here.
        while (tester.takeException() != null) {}
        await tapText(tester, l10n.sampleChatsOpen);

        void line(String page) {
          expect(tester.takeException(), isNull, reason: page);
          final top = tester
              .getRect(
                find.ancestor(
                  of: find.text(l10n.sampleChatsLabel),
                  matching: find.byType(SafeArea),
                ),
              )
              .bottom;
          expect(top, lessThan(size.height / 5), reason: page);
          expect(find.text(l10n.sampleChatsLabel).hitTestable(), findsOne);
          expect(
            _read(tester),
            containsAll([l10n.loginCreateAccount, l10n.loginSignIn]),
          );
          expect(find.byIcon(Icons.close_rounded).hitTestable(), findsOne);
        }

        line('list');
        await openChat(tester, 'Mia');
        line('chat');
        await back(tester);
        await openTodos(tester);
        expect(find.byType(TodoCard), findsWidgets);
        line('to-dos');

        await tester.tap(find.byTooltip(l10n.loginSignIn));
        await tester.pumpAndSettle();
        expect(find.byType(SampleChats), findsNothing);
        while (tester.takeException() != null) {}
        handle.dispose();
      });
    }
  }

  group('what is the real app’s says that it needs an account', () {
    Future<void> says(WidgetTester tester, String what) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: what);
      expect(find.byType(SampleChats), findsOneWidget, reason: what);
      expect(
        find.widgetWithText(FilledButton, 'Create account'),
        findsOneWidget,
        reason: what,
      );
      await tapText(tester, 'Not now');
      expect(find.widgetWithText(FilledButton, 'Create account'), findsNothing);
    }

    Future<void> press(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      LogicalKeyboardKey held = LogicalKeyboardKey.controlLeft,
    }) async {
      await tester.sendKeyDownEvent(held);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(held);
    }

    testWidgets('by key', (tester) async {
      await start(tester, size: const Size(1200, 800));
      await tapText(tester, _look);
      for (final inComposer in [false, true]) {
        if (inComposer) await tester.showKeyboard(find.byType(TextField));
        for (final key in [
          LogicalKeyboardKey.keyF,
          LogicalKeyboardKey.keyK,
          LogicalKeyboardKey.keyN,
          LogicalKeyboardKey.comma,
        ]) {
          await press(tester, key);
          await says(tester, '${key.keyLabel}, composer: $inComposer');
        }
      }
      await press(tester, LogicalKeyboardKey.slash);
      await tester.pumpAndSettle();
      expect(find.text('Keyboard shortcuts'), findsNothing);
    });

    testWidgets('back by key goes to the list', (tester) async {
      await start(tester);
      await tapText(tester, _look);
      await openChat(tester, 'Mia');
      await press(
        tester,
        LogicalKeyboardKey.arrowLeft,
        held: LogicalKeyboardKey.altLeft,
      );
      await tester.pumpAndSettle();
      expect(find.byType(TargetChatView), findsNothing);
      expect(find.byType(SampleChats), findsOneWidget);
    });

    testWidgets('in the menu bar', (tester) async {
      await start(
        tester,
        size: const Size(1200, 800),
        surface: WeftSurface.mac,
      );
      List<PlatformMenuItem> flat(Iterable<PlatformMenuItem> items) => [
        for (final item in items) ...[
          item,
          ...flat(item.descendants),
          ...flat(item.members),
        ],
      ];
      void choose(String label) =>
          flat(
                tester
                    .widget<PlatformMenuBar>(find.byType(PlatformMenuBar))
                    .menus,
              )
              .firstWhere((i) => i.label == label && i.onSelected != null)
              .onSelected!();
      await tapText(tester, _look);
      final l10n = lookupAppL10n(const Locale('en'));
      for (final label in [
        l10n.menuSettings,
        l10n.menuNewConversation,
        l10n.menuSearch,
        l10n.menuShowArchived,
        l10n.menuHideSidebar,
        l10n.menuMergedChats,
        l10n.menuBridges,
        l10n.menuKeyboardShortcuts,
        l10n.menuNextConversation,
        l10n.menuMarkAllRead,
      ]) {
        choose(label);
        await says(tester, label);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  test('invented in every language, from several messengers', () {
    for (final locale in AppL10n.supportedLocales) {
      final repository = SampleChatRepository(
        lookupAppL10n(locale),
        DateTime(2026, 3, 4, 15, 30),
      );
      expect(repository.availableNetworks.length, greaterThan(3));
      expect(repository.serviceChatIds, isEmpty);
    }
  });
}

/// Every setting on the device, as text.
String _dump(WeftStores stores) => '${stores.settings.all()}';

/// Everything a screen reader gets, labels and tooltips.
Set<String> _read(WidgetTester tester) {
  final read = <String>{};
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    read
      ..add(data.label)
      ..add(data.tooltip);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return read;
}

/// Fails nothing by itself, so the test can say who asked.
class _Network extends HttpOverrides {
  final List<String> calls = [];
  late final IOOverrides sockets = _Sockets(calls);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls.add('HttpClient ${StackTrace.current}');
    throw const SocketException('no network in the sample chats');
  }
}

base class _Sockets extends IOOverrides {
  _Sockets(this.calls);

  final List<String> calls;

  @override
  Future<Socket> socketConnect(
    dynamic host,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
    Duration? timeout,
  }) {
    calls.add('socket $host:$port');
    throw const SocketException('no network in the sample chats');
  }
}

class _Setup implements AccountKeysSetup {
  @override
  Future<void> start() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements WeftMatrixSession {
  @override
  EndedSession? get endedSession => null;

  @override
  Future<HomeserverDiscovery> checkHomeserver(String input) async =>
      HomeserverDiscovery(
        baseUrl: Uri.parse('https://$input'),
        serverName: input,
      );

  @override
  Future<LoginMethods> loginMethods() async =>
      const LoginMethods(password: true);

  @override
  Future<RegistrationOffer> registrationOffer() async => RegistrationOffer.open;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
