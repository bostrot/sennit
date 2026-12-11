import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft/app/providers.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/emoji_picker_sheet.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/new_chat_sheet.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/shortcuts_sheet.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../support/recording_repository.dart';
import '../support/semantics_probe.dart';
import 'package:weft/app/localisation.dart';

/// Weft from a keyboard alone.
///
/// The audit's CROSS-3 was two findings wearing one number, and both are here:
/// whole surfaces that Tab could not reach, and no shortcuts at all with Enter
/// overloaded so a five-line composer had no reachable second line. The tests
/// are written against the *bindings table* rather than against hard-coded
/// keys, so the map, the sheet and these assertions cannot drift apart — and
/// so the suite says the same thing on a machine where Cmd is the modifier as
/// on one where Ctrl is.
void main() {
  final en = lookupAppL10n(const Locale('en'));
  late DemoChatRepository demo;
  late RecordingChatRepository repository;
  late WeftStores stores;

  setUp(() {
    demo = DemoChatRepository(uploadTick: Duration.zero);
    repository = RecordingChatRepository(demo);
    stores = WeftStores.inMemory();
  });
  tearDown(() {
    demo.dispose();
    stores.dispose();
  });

  /// The app as `main.dart` assembles it: shortcuts above the navigator, so a
  /// binding works on a pushed route as much as on the inbox.
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    Size size = const Size(1400, 900),
    Widget home = const InboxShell(),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    final container = ProviderContainer(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repository),
        storesBootstrapProvider.overrideWith((ref) async => stores),
      ],
    );
    addTearDown(container.dispose);
    // Resolved before the first frame, not during it. `storesProvider` is the
    // synchronous face of this future and throws while it is pending, so a
    // screen that reads settings — search does — would build against an error
    // rather than against the in-memory store this test set up.
    await container.read(storesBootstrapProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          debugShowCheckedModeBanner: false,
          navigatorKey: navigatorKey,
          theme: WeftTheme.build(),
          builder: (context, child) => WeftShortcuts(
            navigatorKey: navigatorKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// Sends [activator] as a real key sequence, modifiers and all.
  Future<void> pressActivator(
    WidgetTester tester,
    SingleActivator activator,
  ) async {
    final modifiers = <LogicalKeyboardKey>[
      if (activator.control) LogicalKeyboardKey.control,
      if (activator.meta) LogicalKeyboardKey.meta,
      if (activator.alt) LogicalKeyboardKey.alt,
      if (activator.shift) LogicalKeyboardKey.shift,
    ];
    for (final key in modifiers) {
      await tester.sendKeyDownEvent(key);
    }
    await tester.sendKeyEvent(activator.trigger);
    for (final key in modifiers.reversed) {
      await tester.sendKeyUpEvent(key);
    }
    await tester.pumpAndSettle();
  }

  /// The binding called [description], or a failure naming it.
  WeftKeyBinding bindingFor(String description) =>
      weftKeyBindings(en).firstWhere(
        (b) => b.description == description,
        orElse: () => fail('No binding called "$description"'),
      );

  /// Presses the first key combination bound to [description].
  ///
  /// Looked up rather than written out, which is the point: a binding that is
  /// renamed, re-keyed or dropped fails here instead of quietly passing
  /// against a key nobody uses any more.
  Future<void> press(WidgetTester tester, String description) =>
      pressActivator(tester, bindingFor(description).activators.first);

  /// The label of whatever focusable currently holds focus, or null when focus
  /// is on something `weft_design` did not build.
  String? focusedLabel() => FocusManager.instance.primaryFocus?.context
      ?.findAncestorWidgetOfExactType<WeftFocusable>()
      ?.label;

  /// Tabs up to [limit] times, collecting every distinct focusable it lands on.
  Future<List<String>> tabThrough(WidgetTester tester, {int limit = 60}) async {
    final seen = <String>[];
    for (var i = 0; i < limit; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final label = focusedLabel();
      if (label != null && (seen.isEmpty || seen.last != label)) {
        seen.add(label);
      }
    }
    return seen;
  }

  /// Tabs [limit] times, collecting the name of every node it lands on.
  ///
  /// Named from the semantics tree rather than from [WeftFocusable], so a
  /// Material button, an `InkWell` and one of Weft's own controls all count the
  /// same way — the question this answers is "can a keyboard reach it", and the
  /// widget it happens to be built from is not part of it.
  Future<Set<String>> tabAcross(WidgetTester tester, {int limit = 150}) async {
    final reached = <String>{};
    for (var i = 0; i < limit; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final name = focusedNameIn(tester);
      if (name != null) reached.add(name);
    }
    return reached;
  }

  /// The open conversation's message list.
  ScrollPosition timeline(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.descendant(
                of: find.byType(ChatView),
                matching: find.byType(ListView),
              ),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Scrolls the open conversation up into its older messages, far enough for
  /// its jump-to-latest button to appear.
  ///
  /// A screen and a half short of the top rather than all the way: within a
  /// screen of it the chat starts loading older history, which is a different
  /// test's business and makes the list grow under this one.
  Future<void> scrollIntoHistory(WidgetTester tester) async {
    final position = timeline(tester);
    position.jumpTo(
      position.maxScrollExtent - position.viewportDimension * 1.5,
    );
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Jump to latest'),
      findsOneWidget,
      reason: 'the conversation must be long enough to scroll away from',
    );
  }

  group('every control is reachable by Tab alone', () {
    /// Asserts that everything on screen when it opens is reached by Tab.
    ///
    /// The set is snapshotted *before* tabbing rather than after: traversal
    /// scrolls, so a list can grow controls that were not on screen when the
    /// user started pressing Tab, and demanding those too would make the
    /// assertion depend on how far a long list happened to scroll.
    Future<void> expectAllReachable(WidgetTester tester) async {
      final controls = controlNamesIn(tester).toSet();
      expect(controls, isNotEmpty, reason: 'nothing to reach — wrong screen?');

      final reached = await tabAcross(tester);
      final missed = controls.difference(reached);
      expect(
        missed,
        isEmpty,
        reason:
            'a screen reader can name these and a keyboard cannot reach them:\n'
            '${missed.join('\n')}',
      );
    }

    testWidgets('on the inbox', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester);
      await expectAllReachable(tester);
      handle.dispose();
    });

    testWidgets('in a conversation', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
      await expectAllReachable(tester);
      handle.dispose();
    });

    testWidgets('on search', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester, home: const SearchScreen(initialQuery: 'the'));
      await expectAllReachable(tester);
      handle.dispose();
    });
  });

  group('traversal', () {
    testWidgets('Tab reaches the rail and every inbox row', (tester) async {
      await pumpApp(tester);
      final reached = await tabThrough(tester);

      // Both of these were `GestureDetector`s, which Tab does not stop on —
      // so the whole inbox and the whole network filter were unreachable while
      // the `InkWell`-based controls beside them worked, which is worse than a
      // uniform absence because it looks like Tab works.
      expect(
        reached.any((label) => label.startsWith('All conversations')),
        isTrue,
        reason: 'Tab never landed on the rail: $reached',
      );
      expect(
        reached.any((label) => label.startsWith('Anna Maven')),
        isTrue,
        reason: 'Tab never landed on an inbox row: $reached',
      );
    });

    testWidgets('the rail comes before the inbox, not after it', (
      tester,
    ) async {
      await pumpApp(tester);
      final reached = await tabThrough(tester);

      final rail = reached.indexWhere(
        (label) => label.startsWith('All conversations'),
      );
      final firstRow = reached.indexWhere(
        (label) => label.startsWith('Anna Maven'),
      );
      expect(rail, isNonNegative);
      expect(firstRow, isNonNegative);
      // Ordered traversal rather than reading order, so this holds under RTL
      // too — reading order would put the rail last the moment the app is put
      // into Arabic.
      expect(rail, lessThan(firstRow));
    });

    testWidgets('Enter opens the focused conversation', (tester) async {
      final container = await pumpApp(tester);
      expect(container.read(selectedChatProvider), isNull);

      for (var i = 0; i < 60; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (focusedLabel()?.startsWith('Anna Maven') ?? false) break;
      }
      expect(focusedLabel(), startsWith('Anna Maven'));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      // Landing on a row that cannot be opened is the same dead end as never
      // landing on it.
      expect(container.read(selectedChatProvider), isNotNull);
    });

    testWidgets('a D-pad walks the inbox with the arrows and opens with '
        'its centre key', (tester) async {
      final container = await pumpApp(tester);
      for (var i = 0; i < 60; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (focusedLabel()?.startsWith('Anna Maven') ?? false) break;
      }
      final first = focusedLabel();
      expect(first, startsWith('Anna Maven'));

      // Down moves to the next conversation and Up comes back — a remote or
      // a keyboard without Tab has nothing else to move with.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final second = focusedLabel();
      expect(second, isNotNull);
      expect(second, isNot(first));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(focusedLabel(), first);

      // The D-pad's centre key is `select`, not Enter.
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(container.read(selectedChatProvider), isNotNull);
    });

    testWidgets('the arrows walk the timeline, Enter opens a message\'s '
        'actions and Escape closes them', (tester) async {
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
      String? bubble;
      for (var i = 0; i < 80; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final label = focusedLabel();
        if (label != null && label.startsWith('Anna Maven, on')) {
          bubble = label;
          break;
        }
      }
      expect(bubble, isNotNull, reason: 'Tab never reached a message');

      final before = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final after = FocusManager.instance.primaryFocus;
      expect(after, isNot(same(before)), reason: 'Down did not move');
      expect(focusedLabel(), isNotNull, reason: 'Down left the timeline');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('the focused row wears a ring in the focus-ring colour', (
      tester,
    ) async {
      await pumpApp(tester);
      final ring = WeftTheme.build().extension<WeftPalette>()!.focusRing;

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      final painted = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .any((box) {
            final decoration = box.decoration;
            return decoration is BoxDecoration &&
                decoration.border?.top.color == ring;
          });
      expect(painted, isTrue);
    });
  });

  /// What each app-wide binding must be seen to do, and how to set it up.
  ///
  /// Keyed by description and checked against the bindings table below, so a
  /// binding added without an expectation fails here rather than shipping
  /// untested — which is the failure this group exists to make impossible.
  /// Every entry runs against *every* activator the binding carries: Weft
  /// binds two keys to four of its five commands, and a per-binding test that
  /// only pressed the first one would have left half the table unexercised.
  // What the unread keys should land on, worked out before the key is pressed:
  // opening a conversation reads it, so afterwards it is no longer unread.
  String? expectedChat;
  String? unreadAt(ProviderContainer container, {required bool last}) {
    final unread = container
        .read(visibleChatsProvider)
        .where((chat) => chat.unreadCount > 0);
    return (last ? unread.lastOrNull : unread.firstOrNull)?.id;
  }

  final effects =
      <
        String,
        ({
          Future<void> Function(WidgetTester, ProviderContainer) arrange,
          void Function(WidgetTester, ProviderContainer) expectFired,
        })
      >{
        'Next conversation': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) => expect(
            container.read(selectedChatProvider),
            container.read(visibleChatsProvider).first.id,
          ),
        ),
        'Previous conversation': (
          arrange: (tester, container) async {},
          // From nowhere, "previous" is the bottom of the list: the user has
          // not been anywhere yet, so there is nothing to be before.
          expectFired: (tester, container) => expect(
            container.read(selectedChatProvider),
            container.read(visibleChatsProvider).last.id,
          ),
        ),
        'Next unread conversation': (
          arrange: (tester, container) async {
            expectedChat = unreadAt(container, last: false);
            expect(expectedChat, isNotNull, reason: 'the demo has unread');
          },
          expectFired: (tester, container) =>
              expect(container.read(selectedChatProvider), expectedChat),
        ),
        'Previous unread conversation': (
          arrange: (tester, container) async {
            expectedChat = unreadAt(container, last: true);
          },
          expectFired: (tester, container) =>
              expect(container.read(selectedChatProvider), expectedChat),
        ),
        // ⌘1 is "All": it clears whatever the rail was showing. The other
        // eight are the group below.
        'Show All or one network': (
          arrange: (tester, container) async {
            container
                .read(networkFilterProvider.notifier)
                .only(container.read(availableNetworksProvider).first);
            await tester.pump();
          },
          expectFired: (tester, container) =>
              expect(container.read(networkFilterProvider), isEmpty),
        ),
        'New chat': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) =>
              expect(find.byType(NewChatScreen), findsOneWidget),
        ),
        'Mark unread': (
          arrange: (tester, container) async {
            container.read(selectedChatProvider.notifier).select('merged:anna');
            await tester.pumpAndSettle();
          },
          expectFired: (tester, container) =>
              expect(repository.lastCallTo('markUnread')?.key, 'merged:anna'),
        ),
        'Mark all as read': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) => expect(
            container
                .read(visibleChatsProvider)
                .where((chat) => chat.unreadCount > 0),
            isEmpty,
          ),
        ),
        'Settings': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) =>
              expect(find.byType(SettingsScreen), findsOneWidget),
        ),
        'Search all conversations': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) =>
              expect(find.byType(SearchScreen), findsOneWidget),
        ),
        'Write a message': (
          arrange: (tester, container) async {
            container.read(selectedChatProvider.notifier).select('merged:anna');
            await tester.pumpAndSettle();
          },
          expectFired: (tester, container) => expect(
            FocusManager.instance.primaryFocus?.debugLabel,
            'Sennit composer',
          ),
        ),
        'Jump to latest': (
          arrange: (tester, container) async {
            container.read(selectedChatProvider.notifier).select('merged:anna');
            await tester.pumpAndSettle();
            await scrollIntoHistory(tester);
          },
          expectFired: (tester, container) =>
              expect(timeline(tester).pixels, 0),
        ),
        'Keyboard shortcuts': (
          arrange: (tester, container) async {},
          expectFired: (tester, container) =>
              expect(find.text('New line'), findsOneWidget),
        ),
        // A conversation opened from search covers the whole window, and on a
        // desktop the arrow in its bar was the only way back out of it.
        'Back': (
          arrange: (tester, container) async {
            unawaited(
              tester
                  .state<NavigatorState>(find.byType(Navigator).first)
                  .push(
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('Pushed')),
                    ),
                  ),
            );
            await tester.pumpAndSettle();
            expect(find.text('Pushed'), findsOneWidget);
          },
          expectFired: (tester, container) =>
              expect(find.text('Pushed'), findsNothing),
        ),
      };

  group('every shortcut fires its action', () {
    test('the expectations below cover every app-wide binding', () {
      final bound = weftKeyBindings(
        en,
      ).where((b) => b.isAppWide).map((b) => b.description).toSet();
      // Both directions. A missing expectation is an untested command; a stale
      // one is an expectation about a key nobody can press any more.
      expect(effects.keys.toSet(), bound);
    });

    for (final entry in effects.entries) {
      // One test per key rather than a loop inside one, so the second
      // combination is proved to do the thing rather than proved to find it
      // already done by the first — and so a failure names the key.
      final binding = bindingFor(entry.key);
      // A range is one command with nine keys that each pick something
      // different; its first key is here and the rest have their own group.
      for (final activator
          in binding.isRange
              ? binding.activators.take(1)
              : binding.activators) {
        testWidgets('${entry.key} — ${describeShortcut(activator)}', (
          tester,
        ) async {
          final container = await pumpApp(tester);
          await entry.value.arrange(tester, container);
          await pressActivator(tester, activator);
          entry.value.expectFired(tester, container);
        });
      }
    }
  });

  group('shortcuts', () {
    testWidgets('nothing app-wide is bound to an unmodified key', (
      tester,
    ) async {
      // The rule that keeps a shortcut from eating a character while the
      // composer has focus. Escape and Enter *are* Weft's, but they are bound
      // inside the chat and fall through when they have nothing to do.
      for (final activator in weftShortcutMap().keys) {
        activator as SingleActivator;
        // Shift+Esc is the one exception, and it keeps the rule's point: it
        // types nothing, so no field can lose a character to it.
        final typesNothing =
            activator.trigger == LogicalKeyboardKey.escape && activator.shift;
        expect(
          activator.control || activator.meta || activator.alt || typesNothing,
          isTrue,
          reason: '${activator.trigger.keyLabel} is bound with no modifier',
        );
      }
    });

    testWidgets('search opens with the field focused', (tester) async {
      await pumpApp(tester);
      expect(find.byType(SearchScreen), findsNothing);

      await press(tester, 'Search all conversations');
      expect(find.byType(SearchScreen), findsOneWidget);

      // Twice is once: the second press used to push a second search screen,
      // and the Escape out of it landed the user back on a search they thought
      // they had left.
      await press(tester, 'Search all conversations');
      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets('the shortcuts sheet is reachable by its own shortcut', (
      tester,
    ) async {
      await pumpApp(tester);
      await press(tester, 'Keyboard shortcuts');

      expect(find.text('Keyboard shortcuts'), findsWidgets);
      // Every binding, including the three the composer owns — the sheet is
      // built from the same table, so it cannot describe a key that does
      // nothing or omit one that does something.
      expect(find.text('New line'), findsOneWidget);
      expect(find.text('Cancel reply or edit'), findsOneWidget);
    });

    testWidgets('next and previous move the open conversation', (tester) async {
      final container = await pumpApp(tester);
      final chats = container.read(visibleChatsProvider);
      expect(chats.length, greaterThan(1));

      await press(tester, 'Next conversation');
      expect(container.read(selectedChatProvider), chats.first.id);

      await press(tester, 'Next conversation');
      expect(container.read(selectedChatProvider), chats[1].id);

      await press(tester, 'Previous conversation');
      expect(container.read(selectedChatProvider), chats.first.id);
    });

    testWidgets('next conversation is inert on a one-pane window', (
      tester,
    ) async {
      // Disabled rather than silent: with no detail pane there is nothing for
      // the selection to move in, so the key carries on to whoever else wants
      // it instead of being eaten by something the user cannot see happening.
      final container = await pumpApp(tester, size: const Size(430, 900));
      await press(tester, 'Next conversation');
      expect(container.read(selectedChatProvider), isNull);
    });

    testWidgets('the composer is reachable from the inbox', (tester) async {
      final container = await pumpApp(tester);
      // Two-pane, so the composer is a *sibling* of the list the user is in —
      // which is exactly why the shortcut goes through a registry rather than
      // an `Actions` handler inside the conversation.
      container.read(selectedChatProvider.notifier).select('merged:anna');
      await tester.pumpAndSettle();

      await press(tester, 'Write a message');
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Sennit composer');
    });
  });

  group('jump to latest', () {
    Future<void> pumpChat(WidgetTester tester) async {
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
      await scrollIntoHistory(tester);
    }

    Future<void> pressJump(WidgetTester tester) =>
        press(tester, 'Jump to latest');

    testWidgets('is a Cmd+↓ on a Mac and a Ctrl+End elsewhere', (tester) async {
      SingleActivator only(bool meta) => weftKeyBindings(
        en,
        useMetaKey: meta,
      ).firstWhere((b) => b.description == 'Jump to latest').activators.single;
      expect(
        only(true),
        const SingleActivator(LogicalKeyboardKey.arrowDown, meta: true),
      );
      expect(
        only(false),
        const SingleActivator(LogicalKeyboardKey.end, control: true),
      );
    });

    testWidgets('leaves a caret in the middle of a draft alone', (
      tester,
    ) async {
      await pumpChat(tester);
      final away = timeline(tester).pixels;
      final field = tester.widget<TextField>(find.byType(TextField));
      await tester.showKeyboard(find.byType(TextField));
      field.controller!.value = const TextEditingValue(
        text: 'half a thought',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();

      // The key is the text field's first: "to the end of the draft".
      await pressJump(tester);
      expect(timeline(tester).pixels, away);
    });

    testWidgets('carries on to the newest message from the end of a draft', (
      tester,
    ) async {
      await pumpChat(tester);
      final field = tester.widget<TextField>(find.byType(TextField));
      await tester.showKeyboard(find.byType(TextField));
      field.controller!.value = const TextEditingValue(
        text: 'half a thought',
        selection: TextSelection.collapsed(offset: 14),
      );
      await tester.pump();

      await pressJump(tester);
      expect(timeline(tester).pixels, 0);
      // Still writing: the jump moves the conversation, not the caret.
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Sennit composer');
      expect(field.controller!.text, 'half a thought');
    });

    testWidgets('at the newest message the key is not taken', (tester) async {
      final container = await pumpApp(
        tester,
        home: const ChatView(chatId: 'merged:anna'),
      );
      // Disabled rather than silent, so the key carries on to whoever else
      // wants it — the same rule next/previous conversation follow.
      expect(container.read(latestMessageHandleProvider).isAvailable, isFalse);
      await scrollIntoHistory(tester);
      expect(container.read(latestMessageHandleProvider).isAvailable, isTrue);
    });

    test('a conversation closing does not take the handle from the next', () {
      final handle = LatestMessageHandle();
      final outgoing = Object();
      final incoming = Object();
      var jumped = '';
      handle
        ..register(outgoing, isAway: () => true, jump: () => jumped = 'old')
        ..register(incoming, isAway: () => true, jump: () => jumped = 'new')
        ..release(outgoing);

      expect(handle.jump(), isTrue);
      expect(jumped, 'new');

      handle.release(incoming);
      expect(handle.isAvailable, isFalse);
      expect(handle.jump(), isFalse);
    });
  });

  group('the composer', () {
    Future<void> pumpChat(WidgetTester tester) async {
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
    }

    Future<void> typeInComposer(WidgetTester tester, String text) async {
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
    }

    testWidgets('Shift+Enter breaks the line and Enter sends it', (
      tester,
    ) async {
      await pumpChat(tester);
      await typeInComposer(tester, 'first');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.pump();

      final controller = tester.widget<TextField>(find.byType(TextField));
      // KEY-04: `maxLines: 5` was unreachable from a desktop keyboard, because
      // `TextInputAction.send` made the embedder call `performAction` for
      // Shift+Enter exactly as it did for Enter.
      expect(controller.controller!.text, 'first\n');

      await tester.enterText(find.byType(TextField), 'first\nsecond');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(controller.controller!.text, isEmpty);
      // Emptied *because it was sent*, not because Enter cleared a field: the
      // two look identical on screen for the frame after the key.
      expect(repository.lastCallTo('send')?.body, 'first\nsecond');
    });

    testWidgets('a newline lands where the caret is, not at the end', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'abcd');
      addTearDown(controller.dispose);
      controller.selection = const TextSelection.collapsed(offset: 2);

      insertComposerNewline(controller);

      expect(controller.text, 'ab\ncd');
      expect(controller.selection.baseOffset, 3);
    });

    testWidgets('Escape leaves reply mode', (tester) async {
      await pumpChat(tester);
      await tester.longPress(
        find.text('Quick update from my side.', findRichText: true).first,
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel reply'), findsOneWidget);
      // Entering reply mode puts the caret in the composer, which is both the
      // obvious behaviour and what makes Escape reachable: it is bound inside
      // the conversation, so it only fires while the focus is in one.
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Sennit composer');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      // The context bar is gone, which is the whole observable difference —
      // KEY-05 was that `_cancelComposerContext` had exactly one way in, the
      // close button.
      expect(find.byTooltip('Cancel reply'), findsNothing);
    });

    testWidgets('Escape with nothing to cancel leaves the route alone', (
      tester,
    ) async {
      await pumpChat(tester);
      // Deliberately not awaited: the future a modal route hands back
      // completes when the sheet is *dismissed*, which is the thing this test
      // is about to do with the key it is testing.
      unawaited(showShortcutsSheet(tester.element(find.byType(ChatView))));
      await tester.pumpAndSettle();
      expect(find.text('New line'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      // A chat that swallowed every Escape would need two presses here, and
      // the first would do nothing anybody could see.
      expect(find.text('New line'), findsNothing);
    });

    testWidgets('an unmodified key is not a shortcut', (tester) async {
      await pumpChat(tester);
      await typeInComposer(tester, 'draft');

      // The letters every binding in the table is built on, pressed bare while
      // the composer holds the caret. A shortcut map with an unmodified entry
      // in it would navigate away mid-sentence — which is the failure mode the
      // "no unmodified binding" rule exists to make impossible.
      for (final key in [
        LogicalKeyboardKey.keyK,
        LogicalKeyboardKey.keyF,
        LogicalKeyboardKey.keyM,
        LogicalKeyboardKey.slash,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }

      expect(find.byType(SearchScreen), findsNothing);
      expect(find.text('New line'), findsNothing);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Sennit composer');
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'draft');
    });
  });
  group('the rail keys', () {
    SingleActivator digit(int n) =>
        bindingFor('Show All or one network').activators[n - 1];

    testWidgets('Ctrl+2 shows the first network alone', (tester) async {
      final container = await pumpApp(tester);
      final first = container.read(availableNetworksProvider).first;

      await pressActivator(tester, digit(2));
      expect(container.read(networkFilterProvider), {first});

      // Again is still that network — the key goes to an entry, it does not
      // toggle it back to All the way a click on the rail does.
      await pressActivator(tester, digit(2));
      expect(container.read(networkFilterProvider), {first});
    });

    testWidgets('a key past the end of the rail does nothing', (tester) async {
      final container = await pumpApp(tester);
      final count = container.read(availableNetworksProvider).length;
      expect(count, lessThan(8), reason: 'needs a rail shorter than nine');

      await pressActivator(tester, digit(9));
      expect(container.read(networkFilterProvider), isEmpty);
    });

    testWidgets('the sheet shows the nine keys as one span', (tester) async {
      await pumpApp(tester);
      await press(tester, 'Keyboard shortcuts');
      expect(find.text('Ctrl + 1–9'), findsOneWidget);
    });
  });

  group('in a browser', () {
    test('no key a browser keeps for its tabs and windows is promised', () {
      final keys = [
        for (final binding in weftKeyBindings(en, inBrowser: true))
          ...binding.activators,
      ];
      bool has(LogicalKeyboardKey key, {bool shift = false}) =>
          keys.any((a) => a.trigger == key && a.control && a.shift == shift);
      expect(has(LogicalKeyboardKey.keyN), isFalse, reason: 'new window');
      expect(has(LogicalKeyboardKey.digit1), isFalse, reason: 'first tab');
      expect(has(LogicalKeyboardKey.pageDown), isFalse, reason: 'next tab');
      expect(
        keys.any((a) => a.trigger == LogicalKeyboardKey.escape && a.shift),
        isFalse,
        reason: "Shift+Esc is Chrome's task manager",
      );
      // And the map is built from the same table, so it binds none of them.
      expect(
        weftShortcutMap(inBrowser: true).keys,
        isNot(
          contains(
            const SingleActivator(LogicalKeyboardKey.keyN, control: true),
          ),
        ),
      );
    });

    test('the cross-platform keys stay', () {
      final described = {
        for (final binding in weftKeyBindings(en, inBrowser: true))
          binding.description,
      };
      expect(described, containsAll(['Next unread conversation', 'Settings']));
    });
  });

  group('editing from the keyboard', () {
    Future<void> pumpChat(WidgetTester tester) async {
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
    }

    TextEditingController composer(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!;

    Future<void> focusComposer(WidgetTester tester) async {
      await tester.tap(find.byType(TextField));
      await tester.pump();
    }

    testWidgets('Up in an empty composer edits your last message', (
      tester,
    ) async {
      await pumpChat(tester);
      await focusComposer(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel edit'), findsOneWidget);
      final original = composer(tester).text;
      expect(original, isNotEmpty, reason: 'the old words, ready to change');

      // Enter saves, which is an edit and not a new message.
      composer(tester).text = '$original!';
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(repository.lastCallTo('editMessage')?.body, '$original!');
      expect(repository.lastCallTo('send'), isNull);
    });

    testWidgets('Escape abandons the edit', (tester) async {
      await pumpChat(tester);
      await focusComposer(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel edit'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel edit'), findsNothing);
      expect(repository.lastCallTo('editMessage'), isNull);
    });

    testWidgets('Up in a draft moves the caret, not into an edit', (
      tester,
    ) async {
      await pumpChat(tester);
      await focusComposer(tester);
      await tester.enterText(find.byType(TextField), 'half a thought');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel edit'), findsNothing);
      expect(composer(tester).text, 'half a thought');
    });

    testWidgets('Return breaks the line when the setting says so', (
      tester,
    ) async {
      stores.settings.setBool(WeftSettings.sendOnEnter, value: false);
      await pumpChat(tester);
      await focusComposer(tester);
      await tester.enterText(find.byType(TextField), 'first');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(composer(tester).text, 'first\n');
      expect(repository.lastCallTo('send'), isNull);

      await pressActivator(
        tester,
        const SingleActivator(LogicalKeyboardKey.enter, control: true),
      );
      expect(repository.lastCallTo('send')?.body, 'first');
    });

    // A tablet with a keyboard case sends the same key events a desktop does,
    // so the setting has to mean the same there: Ctrl+Return on Android, ⌘ on
    // an iPad.
    testWidgets(
      'a tablet keyboard breaks the line and sends with the chord',
      (tester) async {
        stores.settings.setBool(WeftSettings.sendOnEnter, value: false);
        await pumpChat(tester);
        await focusComposer(tester);
        await tester.enterText(find.byType(TextField), 'first');
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(composer(tester).text, 'first\n');
        expect(repository.lastCallTo('send'), isNull);

        final apple = defaultTargetPlatform == TargetPlatform.iOS;
        await pressActivator(
          tester,
          SingleActivator(
            LogicalKeyboardKey.enter,
            meta: apple,
            control: !apple,
          ),
        );
        expect(repository.lastCallTo('send')?.body, 'first');
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets(
      'a tablet keyboard sends on Return and breaks on Shift+Return',
      (tester) async {
        await pumpChat(tester);
        await focusComposer(tester);
        await tester.enterText(find.byType(TextField), 'first');
        await tester.pump();

        await pressActivator(
          tester,
          const SingleActivator(LogicalKeyboardKey.enter, shift: true),
        );
        expect(composer(tester).text, 'first\n');
        expect(repository.lastCallTo('send'), isNull);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(repository.lastCallTo('send')?.body, 'first');
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    // The on-screen keyboard sends no key events, so the hardware setting
    // cannot reach it: what its Return does is the field's input action, and
    // "Send with Return" picks it. Off by default, so a phone can write a
    // second line.
    testWidgets(
      'a soft keyboard breaks the line unless Send with Return is on',
      (tester) async {
        TextField field() => tester.widget<TextField>(find.byType(TextField));

        await pumpChat(tester);
        expect(field().textInputAction, TextInputAction.newline);
        expect(field().maxLines, greaterThan(1));

        stores.settings.setBool(WeftSettings.sendWithReturn, value: true);
        // A fresh app, not a second container swapped under the first one's
        // scope: that leaves the first container's auto-dispose on a timer
        // that nothing ever runs.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await pumpChat(tester);
        await focusComposer(tester);
        expect(field().textInputAction, TextInputAction.send);
        await tester.enterText(find.byType(TextField), 'sent from Return');
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pumpAndSettle();
        expect(repository.lastCallTo('send')?.body, 'sent from Return');
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    // Some Android keyboards deliver their Return as a key event, which the
    // composer's shortcuts see before the field does. With the keyboard on
    // screen it has to follow the soft setting, not the hardware one.
    testWidgets(
      "an Android keyboard's Return key event follows the soft setting",
      (tester) async {
        addTearDown(tester.view.resetViewInsets);
        tester.view.viewInsets = const FakeViewPadding(bottom: 250);
        await pumpChat(tester);
        await focusComposer(tester);
        await tester.enterText(find.byType(TextField), 'first');
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(composer(tester).text, 'first\n');
        expect(repository.lastCallTo('send'), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'a desktop keeps its send action',
      (tester) async {
        await pumpChat(tester);
        expect(
          tester.widget<TextField>(find.byType(TextField)).textInputAction,
          TextInputAction.send,
        );
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      }),
    );

    test('networks that cannot edit say so', () {
      expect(ChatNetwork.sms.supportsEdits, isFalse);
      expect(ChatNetwork.email.supportsEdits, isFalse);
      expect(ChatNetwork.telegram.supportsEdits, isTrue);
      expect(ChatNetwork.matrix.supportsEdits, isTrue);
    });
  });

  group('the message keys', () {
    Future<void> pumpChat(WidgetTester tester) async {
      await pumpApp(tester, home: const ChatView(chatId: 'merged:anna'));
    }

    /// Puts the focus on the first of the reader's own bubbles, as Tab would.
    Future<void> focusOwnBubble(WidgetTester tester) async {
      final bubble = find
          .byWidgetPredicate(
            (w) => w is WeftFocusable && w.label.startsWith('You'),
          )
          .first;
      final inside = find
          .descendant(of: bubble, matching: find.byType(Container))
          .first;
      Focus.of(tester.element(inside)).requestFocus();
      await tester.pump();
    }

    testWidgets('R replies to the focused message', (tester) async {
      await pumpChat(tester);
      await focusOwnBubble(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel reply'), findsOneWidget);
      // And the caret is in the composer, where a reply is written — so the
      // next R is a letter, not a second reply.
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Sennit composer');
    });

    testWidgets('E edits your own focused message', (tester) async {
      await pumpChat(tester);
      await focusOwnBubble(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel edit'), findsOneWidget);
    });

    testWidgets('Delete asks first, then deletes', (tester) async {
      await pumpChat(tester);
      await focusOwnBubble(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(find.text('Delete this message?'), findsOneWidget);
      expect(repository.lastCallTo('redact'), isNull);

      await tester.tap(find.widgetWithText(TextButton, 'Delete').last);
      await tester.pumpAndSettle();
      expect(repository.lastCallTo('redact'), isNotNull);
    });

    testWidgets('the reaction key opens the picker from the composer', (
      tester,
    ) async {
      await pumpChat(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();

      await press(tester, 'React to a message');
      expect(find.byType(EmojiPicker), findsOneWidget);
    });

    testWidgets('Page Up scrolls the conversation from the composer', (
      tester,
    ) async {
      await pumpChat(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(timeline(tester).pixels, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      final up = timeline(tester).pixels;
      expect(up, greaterThan(0));

      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(timeline(tester).pixels, lessThan(up));
    });
  });
}
