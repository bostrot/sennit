import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_opener.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/now/now_card.dart';
import 'package:weft/features/now/now_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart' show Chat;

import 'support/golden_harness.dart';
import 'support/now_fixtures.dart';
import 'support/phone_density.dart';

/// The start tab: one question at a time, what can be said about it, and
/// where it leads.
void main() {
  setUpAll(loadGoldenFonts);

  final opened = <String>[];
  setUp(opened.clear);

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    NowChatRepository? repository,
    WeftStores? stores,
    Widget child = const InboxShell(),
    Size size = const Size(390, 844),
    WeftSurface surface = WeftSurface.touch,
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final own = stores ?? WeftStores.inMemory();
    if (stores == null) addTearDown(own.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(WeftDesign.now)),
          // Made in this scope, to see the layout above.
          homeTabProvider.overrideWith(HomeTabNotifier.new),
          chatOpenerProvider.overrideWithValue(
            (_, id, {eventId}) => opened.add(id),
          ),
        ],
        child: child,
      ),
      size: size,
      mode: mode,
      surface: surface,
      design: WeftDesign.now,
      variant: variant,
      stores: own,
      repository: repository ?? NowChatRepository(),
    );
    return ProviderScope.containerOf(
      tester.element(find.byType(child.runtimeType)),
    );
  }

  Finder tab(String label) => find.descendant(
    of: find.byType(WeftNavBar).last,
    matching: find.text(label),
  );

  testWidgets('the app starts with who is waiting', (tester) async {
    await pump(tester);
    expect(find.byType(NowScreen), findsOneWidget);
    expect(find.text('3 people need you'), findsOneWidget);
    expect(find.text('About 1 minute, then you are done'), findsOneWidget);
    expect(find.text('0/3'), findsOneWidget);
    expect(find.text('Nora Lind'), findsOneWidget);
    expect(find.text('waiting 20 min'), findsOneWidget);
    // One at a time.
    expect(find.byType(NowQuestionCard), findsOneWidget);
    for (final label in ['Now', 'Chats', 'Calendar', 'To-dos']) {
      expect(tab(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('chats are a tab, and Back returns to the start', (tester) async {
    await pump(tester);
    await tester.tap(tab('Chats'));
    await tester.pumpAndSettle();
    expect(find.byType(NowScreen), findsNothing);
    // What is in neither bar is in the menu.
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('To-do list'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NowScreen), findsOneWidget);
  });

  testWidgets('put off and put away, one after the other', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final repository = NowChatRepository();
    await pump(tester, stores: stores, repository: repository);

    await tester.tap(find.text('Tonight'));
    await tester.pumpAndSettle();
    expect(find.text('Back at 18:00'), findsOneWidget);
    expect(find.text('Theo Falk'), findsOneWidget);
    expect(find.text('2 people need you'), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);

    await tester.tap(find.text('No answer needed'));
    await tester.pumpAndSettle();
    expect(find.text('Gone until they write again'), findsOneWidget);
    expect(find.text('Ida Holm'), findsOneWidget);

    await tester.tap(find.text('No answer needed'));
    await tester.pumpAndSettle();
    expect(find.text('Enjoy your day'), findsOneWidget);
    expect(find.text('All caught up'), findsOneWidget);
    expect(find.text('1 comes back later'), findsOneWidget);
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('Tonight'), findsNothing);

    // Nothing of it left the device or changed a chat.
    expect(repository.calls, isEmpty);

    // And it is still so after a restart.
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, stores: stores);
    expect(find.text('All caught up'), findsOneWidget);
  });

  testWidgets('Undo brings the card back', (tester) async {
    await pump(tester);
    await tester.tap(find.text('No answer needed'));
    await tester.pumpAndSettle();
    expect(find.text('2 people need you'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('3 people need you'), findsOneWidget);
    expect(find.text('0/3'), findsOneWidget);
  });

  testWidgets('an answer from anywhere moves the round on', (tester) async {
    final repository = NowChatRepository();
    await pump(tester, repository: repository);
    repository.chats = [
      for (final chat in nowScene())
        if (chat.title == 'Nora Lind')
          nowChat(
            'nora',
            'Nora Lind',
            'Mill Lane 12',
            own: true,
            event: r'$own',
          )
        else
          chat,
    ];
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('Theo Falk'), findsOneWidget);
  });

  testWidgets('Open chat opens it, Reply goes to its composer', (tester) async {
    final container = await pump(tester);
    final id = nowScene()[1].id;
    await tester.tap(find.text('Open chat'));
    await tester.pumpAndSettle();
    expect(opened, [id]);
    expect(container.read(composerPrefillProvider).takeAnswer([id]), isFalse);
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    expect(opened, [id, id]);
    expect(container.read(composerPrefillProvider).takeAnswer([id]), isTrue);
  });

  testWidgets('on a tablet the chat comes into view beside the list', (
    tester,
  ) async {
    final container = await pump(tester, size: const Size(1100, 800));
    // Already the chosen one, under the start tab.
    final id = nowScene()[1].id;
    for (var i = 0; i < 2; i++) {
      await tester.tap(tab('Now'));
      await tester.pumpAndSettle();
      expect(find.byType(NowScreen), findsOneWidget);
      await tester.tap(find.text('Open chat'));
      await tester.pumpAndSettle();
      expect(container.read(selectedChatProvider), id);
      expect(find.byType(NowScreen), findsNothing);
    }
    expect(opened, isEmpty);
  });

  testWidgets('a Mac has it in the sidebar', (tester) async {
    await pump(tester, size: const Size(1200, 800), surface: WeftSurface.mac);
    expect(find.byType(NowScreen), findsNothing);
    await tester.tap(find.text('Now'));
    await tester.pumpAndSettle();
    expect(find.byType(NowScreen), findsOneWidget);
    await tester.tap(find.text('Open chat'));
    await tester.pumpAndSettle();
    expect(find.byType(NowScreen), findsNothing);
  });

  testWidgets('names what it shows and how far along it is', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    expect(
      find.bySemanticsLabel(RegExp('Nora Lind.*Signal.*waiting 20 min')),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('0 of 3 done'), findsOneWidget);
    semantics.dispose();
  });

  final long = NowChatRepository([
    nowChat(
      'choir',
      'The choir of the old mill and its many friends',
      'Could you ${'please bring the music stands and ' * 12}the cake?',
      group: true,
      mention: true,
      sender: 'Alexandra Lindqvist-Bergström',
      ago: const Duration(hours: 5),
    ),
  ]);
  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    for (final variant in [weftGoldenBaseline, ...weftAccessibilityVariants]) {
      for (final (what, chats) in [
        ('a question', null),
        ('a long one', long.chats),
        ('nobody', <Chat>[]),
      ]) {
        testWidgets('$what fits, ${mode.name}, ${variant.name}', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          for (final size in const [Size(320, 568), Size(390, 844)]) {
            await tester.pumpWidget(const SizedBox.shrink());
            await pump(
              tester,
              repository: NowChatRepository(chats),
              size: size,
              mode: mode,
              variant: variant,
            );
            expect(tester.takeException(), isNull);
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            // The colours are the same at every size and in every language;
            // measured where the font has the letters and nothing is cut off
            // by the edge of the screen.
            if (variant.locale.languageCode == 'en' && variant.textScale <= 1) {
              await atPhoneDensity(tester);
              await expectLater(tester, meetsGuideline(textContrastGuideline));
            }
          }
          semantics.dispose();
        });
      }
    }
  }
}
