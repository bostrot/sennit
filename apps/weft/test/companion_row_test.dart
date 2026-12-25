import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_avatar.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/companion_row.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/snooze.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/companion/companion_messages.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/features/settings/companion_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/companion_fixtures.dart';
import 'support/golden_harness.dart';

/// The AI's chat in the chat list: the row of any chat, on top until the user
/// says otherwise, and out of the list when they want it out.
void main() {
  setUpAll(loadGoldenFonts);

  final en = lookupAppL10n(const Locale('en'));

  CompanionMessage said(
    String id,
    String text,
    DateTime at, {
    bool ai = true,
  }) => CompanionMessage(id: id, fromCompanion: ai, text: text, at: at.toUtc());

  // Among the demo chats, which are from the same afternoon.
  final question = said('a', 'How was the walk?', DateTime(2026, 8, 15, 16, 5));

  WeftStores storesWith({List<CompanionMessage>? messages, DateTime? readAt}) {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings
      ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
      ..setString(WeftSettings.llmModel, 'qwen3:8b')
      ..setBool(kCompanionEnabledKey, value: true);
    storeCompanionConversation(stores, messages ?? [question]);
    if (readAt != null) {
      stores.settings.setInt(kCompanionReadKey, readAt.millisecondsSinceEpoch);
    }
    return stores;
  }

  /// The list from nothing, so that a second call is a restart.
  Future<ProviderContainer> pump(
    WidgetTester tester,
    WeftStores stores, {
    WeftDesign design = WeftDesign.current,
    WeftThemeMode mode = WeftThemeMode.light,
    WeftSurface surface = WeftSurface.touch,
    Locale locale = const Locale('en'),
    Size size = const Size(400, 1600),
    Widget child = const InboxShell(),
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
        ],
        child: child,
      ),
      size: size,
      mode: mode,
      design: design,
      surface: surface,
      variant: WeftGoldenVariant(name: 'row', locale: locale),
      stores: stores,
    );
    return ProviderScope.containerOf(tester.element(find.byWidget(child)));
  }

  final row = find.byType(CompanionRow);

  /// The rows of the list from the top, by chat id.
  List<String> order(WidgetTester tester) {
    final tiles = find.byType(ChatTile).evaluate().toList()
      ..sort(
        (a, b) => tester
            .getTopLeft(find.byWidget(a.widget))
            .dy
            .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
      );
    return [for (final e in tiles) (e.widget as ChatTile).chat.id];
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.longPress(row);
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await openMenu(tester);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  group('looks like any other row', () {
    for (final design in WeftDesign.values) {
      for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
        testWidgets('${design.id}, ${mode.name}', (tester) async {
          await pump(tester, storesWith(), design: design, mode: mode);
          final own = find.descendant(of: row, matching: find.byType(ChatTile));
          final other = find.byWidgetPredicate(
            (w) => w is ChatTile && w.chat.id != kCompanionTargetId,
          );
          final a = tester.getRect(own);
          final b = tester.getRect(other.first);
          expect(a.left, b.left);
          expect(a.width, b.width);
          expect(a.height, moreOrLessEquals(b.height));
          final face = tester.getRect(
            find.descendant(of: own, matching: find.byType(CompanionAvatar)),
          );
          final theirs = tester.getRect(
            find
                .descendant(of: other.first, matching: find.byType(WeftAvatar))
                .first,
          );
          expect(
            face.shift(-a.topLeft),
            rectMoreOrLessEquals(theirs.shift(-b.topLeft)),
          );
          // Its own words and time, and the badge with a number.
          expect(
            find.descendant(of: own, matching: find.text('How was the walk?')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: own, matching: find.text('16:05')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: own, matching: find.byType(WeftUnreadBadge)),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('on a Mac too', (tester) async {
      await pump(
        tester,
        storesWith(),
        surface: WeftSurface.mac,
        size: const Size(1200, 900),
      );
      final other = find.byWidgetPredicate(
        (w) => w is ChatTile && w.chat.id != kCompanionTargetId,
      );
      expect(tester.getSize(row), tester.getSize(other.first));
      expect(order(tester).first, kCompanionTargetId);
    });

    testWidgets('what was typed and not sent is on the row', (tester) async {
      final container = await pump(tester, storesWith());
      container.read(companionServiceProvider).saveDraft('It was lovely');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: row,
          matching: find.textContaining('It was lovely', findRichText: true),
        ),
        findsOneWidget,
      );
    });
  });

  group('its place', () {
    testWidgets('is on top until the user says otherwise, then by time', (
      tester,
    ) async {
      final stores = storesWith();
      var container = await pump(tester, stores);
      expect(order(tester).first, kCompanionTargetId);

      await choose(tester, en.companionMenuNotOnTop);
      void sorted() {
        final chats = container.read(visibleChatsProvider);
        final shown = order(tester);
        final at = shown.indexOf(kCompanionTargetId);
        expect(at, greaterThan(chats.where((c) => c.pinned).length - 1));
        // Newer above, older below.
        for (final (i, chat) in chats.indexed) {
          if (chat.pinned || !shown.contains(chat.id)) continue;
          expect(
            chat.lastActivityAt!.isAfter(question.at),
            shown.indexOf(chat.id) < at,
            reason: '$i ${chat.title}',
          );
        }
        // Nobody is lost or doubled.
        expect(shown.toSet().length, shown.length);
        expect(shown.where((id) => id != kCompanionTargetId), [
          for (final chat in chats.take(shown.length - 1)) chat.id,
        ]);
      }

      sorted();
      expect(at(order(tester)), isNot(0));

      container = await pump(tester, stores);
      sorted();

      await choose(tester, en.companionKeepOnTop);
      expect(order(tester).first, kCompanionTargetId);
      await pump(tester, stores);
      expect(order(tester).first, kCompanionTargetId);
    });

    testWidgets('moves up with a new message, below the pins', (tester) async {
      final stores = storesWith();
      final container = await pump(tester, stores);
      await choose(tester, en.companionMenuNotOnTop);
      final before = at(order(tester));
      storeCompanionConversation(stores, [
        question,
        said('b', 'Still there?', DateTime(2026, 8, 15, 16, 41, 59)),
      ]);
      await container.read(companionServiceProvider).restored();
      await tester.pumpAndSettle();
      final pins = container
          .read(visibleChatsProvider)
          .where((c) => c.pinned)
          .length;
      expect(at(order(tester)), lessThan(before));
      expect(at(order(tester)), pins);
    });

    testWidgets('sorts on a Mac as well', (tester) async {
      final stores = storesWith();
      stores.settings.setBool(WeftSettings.inboxAiChatNotOnTop, value: true);
      await pump(
        tester,
        stores,
        surface: WeftSurface.mac,
        size: const Size(1200, 1200),
      );
      expect(row, findsOneWidget);
      expect(at(order(tester)), greaterThan(0));
    });
  });

  group('hiding it', () {
    testWidgets('takes it out at once, and Undo brings it back', (
      tester,
    ) async {
      final stores = storesWith();
      await pump(tester, stores);
      await choose(tester, en.companionMenuHide);
      expect(row, findsNothing);
      expect(
        find.text(en.companionHiddenMessage(en.companionTitle)),
        findsOneWidget,
      );
      await tester.tap(find.text(en.snoozeUndo));
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      expect(order(tester).first, kCompanionTargetId);
      await pump(tester, stores);
      expect(row, findsOneWidget);
    });

    testWidgets('outlasts a restart and a new message, and deletes nothing', (
      tester,
    ) async {
      final stores = storesWith();
      await pump(tester, stores);
      await choose(tester, en.companionMenuHide);
      // The message leaves by itself.
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      final container = await pump(tester, stores);
      expect(row, findsNothing);
      expect(container.read(companionStateProvider).conversation, hasLength(1));

      storeCompanionConversation(stores, [
        question,
        said('b', 'Still there?', DateTime(2026, 8, 15, 16, 40)),
      ]);
      await container.read(companionServiceProvider).restored();
      await tester.pumpAndSettle();
      expect([
        for (final m in container.read(companionStateProvider).conversation)
          m.text,
      ], containsAll(['How was the walk?', 'Still there?']));
      expect(
        container.read(companionStateProvider).unreadCount,
        greaterThan(1),
      );
      expect(row, findsNothing);
      expect(container.read(companionUnreadProvider), 0);
      // The AI itself stays on.
      expect(container.read(companionOnProvider), isTrue);
    });

    testWidgets('search finds it by name and by what it is', (tester) async {
      final stores = storesWith();
      stores.settings.setBool(WeftSettings.inboxAiChatHidden, value: true);
      await pump(tester, stores, child: const SearchScreen());
      final result = find.byKey(const ValueKey('search-companion'));
      for (final (query, found) in [
        (en.companionDefaultName, true),
        ('ai comp', true),
        ('zzz', false),
      ]) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(result, found ? findsOneWidget : findsNothing, reason: query);
      }
    });
  });

  testWidgets('the menu has what works here and nothing that deletes', (
    tester,
  ) async {
    final container = await pump(tester, storesWith());
    await openMenu(tester);
    expect(
      [
        for (final item in tester.widgetList<PopupMenuItem<VoidCallback>>(
          find.byType(PopupMenuItem<VoidCallback>),
        ))
          (item.key! as ValueKey<String>).value,
      ],
      [
        'companion-menu-read',
        'companion-menu-top',
        'companion-menu-hide',
        'companion-menu-settings',
      ],
    );
    await tester.tap(find.text(en.inboxMarkRead));
    await tester.pumpAndSettle();
    expect(container.read(companionStateProvider).unread, isFalse);
    await openMenu(tester);
    expect(find.text(en.inboxMarkRead), findsNothing);
    await tester.tap(find.text(en.companionMenuAiSettings));
    await tester.pumpAndSettle();
    expect(find.byType(CompanionScreen), findsOneWidget);
  });

  testWidgets('a right click opens it', (tester) async {
    await pump(
      tester,
      storesWith(),
      surface: WeftSurface.mac,
      size: const Size(1200, 900),
    );
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text(en.companionMenuHide), findsOneWidget);
  });

  testWidgets('the filters treat it as a chat on no network', (tester) async {
    final container = await pump(tester, storesWith());
    final quick = container.read(inboxQuickFilterProvider.notifier);
    Future<void> check(InboxQuickFilter filter, Matcher matcher) async {
      quick.toggle(filter);
      await tester.pumpAndSettle();
      expect(row, matcher, reason: filter.name);
      quick.toggle(filter);
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
    }

    await check(InboxQuickFilter.unread, findsOneWidget);
    await check(InboxQuickFilter.groups, findsNothing);
    await check(InboxQuickFilter.people, findsNothing);
    await check(InboxQuickFilter.needsReply, findsNothing);
    await check(InboxQuickFilter.drafts, findsNothing);
    final service = container.read(companionServiceProvider)
      ..saveDraft('It was lovely')
      ..markRead();
    await tester.pumpAndSettle();
    await check(InboxQuickFilter.drafts, findsOneWidget);
    await check(InboxQuickFilter.unread, findsNothing);
    expect(service.draft, 'It was lovely');

    final networks = container.read(networkFilterProvider.notifier)
      ..toggle(container.read(availableNetworksProvider).first);
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    networks.clear();
    for (final toggle in [
      container.read(showArchivedProvider.notifier).toggle,
      container.read(showSnoozedProvider.notifier).toggle,
    ]) {
      toggle();
      await tester.pumpAndSettle();
      expect(row, findsNothing);
      toggle();
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
    }

    // Hidden, no filter has it.
    setCompanionHidden(container, hidden: true);
    for (final filter in InboxQuickFilter.values) {
      quick.toggle(filter);
      await tester.pumpAndSettle();
      expect(row, findsNothing, reason: filter.name);
      quick.toggle(filter);
    }
  });

  testWidgets('a filter that leaves only its row shows it', (tester) async {
    final stores = storesWith();
    stores.settings.setBool(WeftSettings.inboxAiChatNotOnTop, value: true);
    final container = await pump(tester, stores);
    container.read(companionServiceProvider).saveDraft('It was lovely');
    container
        .read(inboxQuickFilterProvider.notifier)
        .toggle(InboxQuickFilter.drafts);
    await tester.pumpAndSettle();
    expect(order(tester), [kCompanionTargetId]);
  });

  testWidgets('its unread messages count with the others until hidden', (
    tester,
  ) async {
    final container = await pump(tester, storesWith());
    final others = container
        .read(unreadByNetworkProvider)
        .values
        .fold(0, (a, b) => a + b);
    Finder header(int count) =>
        find.textContaining(en.inboxHeaderUnread(count));
    expect(header(others + 1), findsOneWidget);
    expect(
      tester.widget<NetworkRail>(find.byType(NetworkRail)).unreadElsewhere,
      1,
    );
    setCompanionHidden(container, hidden: true);
    await tester.pumpAndSettle();
    expect(header(others), findsOneWidget);
    setCompanionHidden(container, hidden: false);
    await tester.pumpAndSettle();

    // "Mark all as read" clears what the header counts.
    await tester.tap(find.byTooltip(en.commonMore));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.inboxMenuMarkAllRead));
    await tester.pumpAndSettle();
    expect(container.read(companionUnreadProvider), 0);
  });

  testWidgets('selecting chats leaves it out', (tester) async {
    final stores = storesWith();
    stores.settings.setBool(WeftSettings.inboxAiChatNotOnTop, value: true);
    final container = await pump(tester, stores);
    container.read(chatSelectionProvider.notifier).begin();
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    container.read(chatSelectionProvider.notifier).clear();
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
  });

  testWidgets('the settings have both choices', (tester) async {
    final stores = storesWith();
    final container = await pump(
      tester,
      stores,
      child: const CompanionScreen(),
    );
    final listed = find.byKey(const ValueKey('companion-listed'));
    final onTop = find.byKey(const ValueKey('companion-on-top'));
    bool on(Finder f) => tester.widget<SwitchListTile>(f).value;
    expect((on(listed), on(onTop)), (true, true));

    await tester.tap(onTop);
    await tester.pumpAndSettle();
    expect(container.read(companionKeptOnTopProvider), isFalse);
    await tester.tap(listed);
    await tester.pumpAndSettle();
    expect(container.read(companionHiddenProvider), isTrue);
    // Nothing to keep on top while it is hidden; the choice stays.
    expect(tester.widget<SwitchListTile>(onTop).onChanged, isNull);
    // Still the way in.
    expect(find.byKey(const ValueKey('companion-open')), findsOneWidget);
    await tester.tap(listed);
    await tester.pumpAndSettle();
    expect((on(listed), on(onTop)), (true, false));
  });

  testWidgets('a screen reader hears one sentence and has every verb', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, storesWith());
    final tile = find.descendant(of: row, matching: find.byType(ChatTile));
    final data = tester.getSemantics(tile).getSemanticsData();
    expect(data.label, startsWith(en.companionAvatarSemantics('Robin')));
    expect(data.label, contains('How was the walk?'));
    expect(data.label, contains('16:05'));
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.hasAction(SemanticsAction.longPress), isTrue);
    expect(
      [
        for (final id in data.customSemanticsActionIds!)
          CustomSemanticsAction.getAction(id)!.label,
      ],
      containsAll([
        en.inboxMarkRead,
        en.companionMenuNotOnTop,
        en.companionMenuHide,
        en.companionMenuAiSettings,
      ]),
    );
    tester
        .widget<ChatTile>(tile)
        .customSemanticsActions!
        .entries
        .firstWhere((e) => e.key.label == en.companionMenuHide)
        .value();
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    semantics.dispose();
  });

  testWidgets('the keyboard opens the menu and picks from it', (tester) async {
    await pump(
      tester,
      storesWith(),
      surface: WeftSurface.mac,
      size: const Size(1200, 900),
    );
    final inside = find
        .descendant(of: row, matching: find.byType(GestureDetector))
        .last;
    Future<void> focus() async {
      Focus.of(tester.element(inside)).requestFocus();
      await tester.pump();
    }

    for (final (key, modifier) in [
      (LogicalKeyboardKey.f10, LogicalKeyboardKey.shift),
      (LogicalKeyboardKey.contextMenu, null),
      (LogicalKeyboardKey.enter, LogicalKeyboardKey.control),
    ]) {
      await focus();
      if (modifier != null) await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(key);
      if (modifier != null) await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
      expect(find.text(en.companionMenuHide), findsOneWidget, reason: '$key');
      expect(find.byType(CompanionChatScreen), findsNothing);
      if (key == LogicalKeyboardKey.enter) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(en.companionMenuHide), findsNothing);
    }
    // Read, on top, hide.
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(row, findsNothing);
  });

  testWidgets('Arabic, from right to left', (tester) async {
    final ar = lookupAppL10n(const Locale('ar'));
    await pump(tester, storesWith(), locale: const Locale('ar'));
    final face = tester.getCenter(
      find.descendant(of: row, matching: find.byType(CompanionAvatar)),
    );
    expect(face.dx, greaterThan(tester.getCenter(row).dx));
    await openMenu(tester);
    for (final label in [
      ar.inboxMarkRead,
      ar.companionMenuNotOnTop,
      ar.companionMenuHide,
      ar.companionMenuAiSettings,
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text(ar.companionMenuHide));
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(
      find.text(ar.companionHiddenMessage(ar.companionTitle)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}

/// Where the AI's row is in [order].
int at(List<String> order) => order.indexOf(kCompanionTargetId);
