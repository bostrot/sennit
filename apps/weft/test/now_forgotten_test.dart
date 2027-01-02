import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_opener.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/now/now_forgotten_screen.dart';
import 'package:weft/services/now/now_forgotten.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/now/now_marks.dart';
import 'package:weft/services/occasions/occasions.dart' show CalendarDay;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';
import 'support/now_fixtures.dart';
import 'support/phone_density.dart';

void main() {
  setUpAll(loadGoldenFonts);

  group('who is on it', () {
    List<String> rows(
      List<Chat> chats, {
      Map<String, NowMark> marks = const {},
      Map<String, CalendarDay> birthdays = const {},
      bool Function(Chat)? leftOut,
    }) => [
      for (final row in nowForgotten(
        chats,
        now: nowClock,
        todos: [nowPhotos()],
        birthdays: birthdays,
        marks: marks,
        leftOut: leftOut,
      ))
        row.id,
    ];

    Chat asked(
      String body, {
      Duration ago = const Duration(days: 2),
      bool own = true,
      bool group = false,
      bool muted = false,
      bool archived = false,
    }) => nowChat(
      'x',
      'Kim Sand',
      body,
      ago: ago,
      own: own,
      group: group,
      muted: muted,
      archived: archived,
    );
    const question = 'Can you call me?';

    test('in the order of the page, the longest wait first', () {
      final soon = CalendarDay.of(nowClock.toLocal()).plus(3);
      expect(
        rows(
          nowForgottenScene().reversed.toList(),
          birthdays: {'!mara:example.org': soon},
        ),
        [
          'answer/!sofia:example.org',
          'answer/!james:example.org',
          'todo/photos',
          'quiet/!mara:example.org',
          'quiet/!jonas:example.org',
        ],
      );
    });

    test('a question of the user, and only for a time', () {
      expect(rows([asked(question)]), hasLength(1));
      expect(
        rows([asked(question, ago: const Duration(days: 13))]),
        hasLength(1),
      );
      expect(rows([asked('Good night')]), isEmpty);
      expect(rows([asked(question, own: false)]), isEmpty);
      expect(rows([asked(question, ago: const Duration(hours: 5))]), isEmpty);
      expect(rows([asked(question, ago: const Duration(days: 15))]), isEmpty);
    });

    test('no groups, and none that is muted, archived or left out', () {
      expect(rows([asked(question, group: true)]), isEmpty);
      expect(rows([asked(question, muted: true)]), isEmpty);
      expect(rows([asked(question, archived: true)]), isEmpty);
      expect(rows([asked(question)], leftOut: (_) => true), isEmpty);
    });

    test('old chats only of people who are pinned', () {
      Chat old({required bool pinned}) => nowChat(
        'x',
        'Kim Sand',
        'Bye',
        ago: const Duration(days: 60),
        pinned: pinned,
      );
      expect(rows([old(pinned: false)]), isEmpty);
      expect(rows([old(pinned: true)]), ['quiet/!x:example.org']);
    });

    test('a birthday of somebody heard from lately has its own heading', () {
      expect(
        rows(
          [asked('Good night')],
          birthdays: {'!x:example.org': CalendarDay.of(nowClock.toLocal())},
        ),
        ['birthday/!x:example.org'],
      );
    });

    test('to-dos that are done, far off or of nobody known are not', () {
      final els = nowForgottenScene()[2];
      List<NowOwed> of(int? due, {bool done = false, Chat? chat}) =>
          nowForgotten(
            [chat ?? els],
            now: nowClock,
            todos: [nowPhotos(due: due, done: done)],
          );
      expect(of(2), hasLength(1));
      expect(of(-4), hasLength(1));
      expect(of(null), hasLength(1));
      expect(of(20), isEmpty);
      expect(of(2, done: true), isEmpty);
      expect(of(2, chat: asked('Good night')), isEmpty);
    });

    test('to-dos in the order of the list, whatever their day', () {
      final els = nowForgottenScene()[2];
      final photos = nowPhotos(due: 5);
      final cake = TodoItem(
        id: 'cake',
        title: 'Bring the cake',
        createdAt: photos.createdAt,
        due: photos.due!.subtract(const Duration(days: 4)),
        chatId: photos.chatId,
        sources: photos.sources,
      );
      List<String?> of(List<TodoItem> todos) => [
        for (final row in nowForgotten([els], now: nowClock, todos: todos))
          if (row.kind == NowOwedKind.todo) row.todo!.id,
      ];
      expect(of([photos, cake]), ['photos', 'cake']);
      expect(of([cake, photos]), ['cake', 'photos']);
    });

    test('a question left out comes back with the next one', () {
      final chat = asked(question);
      final mark = NowMark(
        kind: NowMarkKind.noAnswer,
        eventId: chat.lastMessage!.eventId,
        sentAt: chat.lastMessage!.timestamp,
      );
      final marks = {'answer/${chat.id}': mark};
      expect(rows([chat], marks: marks), isEmpty);
      final again = nowChat(
        'x',
        'Kim Sand',
        'Hello? Are you there?',
        event: r'$again',
        ago: const Duration(days: 1),
        own: true,
      );
      expect(rows([again], marks: marks), hasLength(1));
    });
  });

  group('the page', () {
    late WeftStores stores;
    late NowChatRepository repository;
    final opened = <(String, String?)>[];

    setUp(() {
      opened.clear();
      stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      fillNowForgotten(stores.settings);
      repository = NowChatRepository(nowForgottenScene());
    });

    Future<ProviderContainer> pump(
      WidgetTester tester, {
      Widget home = const NowForgottenScreen(),
      WeftThemeMode mode = WeftThemeMode.light,
      Locale locale = const Locale('en'),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(repository),
            clockProvider.overrideWithValue(() => nowClock),
            storesProvider.overrideWithValue(stores),
            storesBootstrapProvider.overrideWith((ref) async => stores),
            chatOpenerProvider.overrideWithValue(
              (_, id, {eventId}) => opened.add((id, eventId)),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftAppearance(
              design: WeftDesign.now,
              mode: mode,
            ).themeFor(Brightness.light),
            locale: locale,
            supportedLocales: weftSupportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: home,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(tester.element(find.byWidget(home)));
    }

    testWidgets('a reminder goes to the composer, unsent', (tester) async {
      final container = await pump(tester);
      await tester.tap(find.text('Remind').first);
      await tester.pumpAndSettle();
      expect(opened, [('!sofia:example.org', null)]);
      expect(
        container.read(composerPrefillProvider).take(['!sofia:example.org']),
        'Hi Sofia, did you see my last message?',
      );
      expect(repository.calls, isEmpty);
    });

    testWidgets('in the language the question was asked in', (tester) async {
      repository.chats = [
        nowChat(
          'lena',
          'Lena Vogt',
          'Kannst du mir bitte noch die Rechnung für das Zelt schicken?',
          ago: const Duration(days: 2),
          own: true,
        ),
      ];
      final container = await pump(tester);
      await tester.tap(find.text('Remind'));
      await tester.pumpAndSettle();
      expect(
        container.read(composerPrefillProvider).take(['!lena:example.org']),
        startsWith('Hallo Lena,'),
      );
    });

    testWidgets('a to-do opens at the message it came from', (tester) async {
      await pump(tester);
      await tester.tap(find.text('Do it'));
      await tester.pumpAndSettle();
      expect(opened, [('!else:example.org', r'$photos')]);
    });

    testWidgets('greeting somebody writes nothing for the user', (
      tester,
    ) async {
      final container = await pump(tester);
      await tester.tap(find.text('Say hi').first);
      await tester.pumpAndSettle();
      expect(opened, [('!mara:example.org', null)]);
      expect(
        container.read(composerPrefillProvider).take(['!mara:example.org']),
        isNull,
      );
    });

    for (final name in ['Sofia Brandt', 'Else Winter', 'Jonas Weber']) {
      testWidgets('$name is swiped away, and back with Undo', (tester) async {
        await pump(tester);
        await tester.drag(find.text(name), const Offset(-380, 0));
        await tester.pumpAndSettle();
        expect(find.text(name), findsNothing);
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text(name), findsOneWidget);
        expect(repository.calls, isEmpty);
      });
    }

    testWidgets('a to-do is done from the menu', (tester) async {
      final container = await pump(tester);
      await tester.longPress(find.text('Else Winter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Else Winter'), findsNothing);
      expect(container.read(todoListProvider).single.done, isTrue);
    });

    testWidgets('with nothing left it says so', (tester) async {
      repository.chats = [];
      await pump(tester);
      expect(find.text('Nothing is left open.'), findsOneWidget);
    });

    testWidgets('the row on the start tab leads to it', (tester) async {
      await pump(tester, home: const Scaffold(body: NowForgottenRow()));
      await tester.tap(find.text('Nobody forgotten'));
      await tester.pumpAndSettle();
      expect(find.byType(NowForgottenScreen), findsOneWidget);
      // Room for two of the four things on it.
      expect(
        find.text('2\u00a0answers missing · 1\u00a0thing to do'),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(
        tester.getSemantics(find.byType(BackButton)),
        isSemantics(tooltip: 'Back', isButton: true, hasTapAction: true),
      );
      expect(
        tester.getSize(find.byType(BackButton)).shortestSide,
        greaterThanOrEqualTo(48),
      );
      semantics.dispose();
      repository.chats = [];
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Nobody forgotten'), findsNothing);
    });

    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      testWidgets('readable and large enough, ${mode.name}', (tester) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, mode: mode);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await atPhoneDensity(tester);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        semantics.dispose();
      });
    }

    for (final locale in weftSupportedLocales) {
      testWidgets('fits in $locale at twice the size', (tester) async {
        await pump(tester, locale: locale, textScale: 2);
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
