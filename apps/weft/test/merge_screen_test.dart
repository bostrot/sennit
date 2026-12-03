import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft/app/localisation.dart';

void main() {
  Future<DemoChatRepository> pump(WidgetTester tester, {Locale? locale}) async {
    final repository = DemoChatRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [chatRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const MergeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return repository;
  }

  testWidgets('shows the scorer suggestion with its evidence', (tester) async {
    await pump(tester);

    // The demo fixtures include Michael on WhatsApp and Discord with a
    // near-identical name and matching avatar — the scorer should propose it.
    expect(find.text('Michael Johnson'), findsWidgets);
    expect(find.text('Identical name'), findsOneWidget);
    expect(find.text('Nearly identical avatar'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Merge'), findsOneWidget);

    // Anna is already merged: her card shows the contact name plus one row
    // per handle that shares it.
    expect(find.text('Anna Maven'), findsWidgets);
    expect(
      find.text('Unmerge'),
      findsNWidgets(3),
      reason: 'one per leg of the three-network Anna merge',
    );
  });

  testWidgets('merging moves the pair from suggestions to merged', (
    tester,
  ) async {
    final repository = await pump(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Merge'), findsNothing);
    expect(
      repository.identityGraph.contacts().where((c) => c.isMerged),
      hasLength(2),
      reason: 'Anna (fixture) plus the newly merged Michael',
    );
  });

  testWidgets('rejecting a suggestion removes it and it stays gone', (
    tester,
  ) async {
    final repository = await pump(tester);

    await tester.tap(find.text('Not the same person'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Merge'), findsNothing);
    expect(
      repository.identityGraph.suggestions(),
      isEmpty,
      reason: 'a dismissal is a sticky decision, not a snooze',
    );
  });

  testWidgets('unmerging splits a handle out', (tester) async {
    final repository = await pump(tester);

    final before = repository.identityGraph
        .contacts()
        .where((c) => c.isMerged)
        .length;
    await tester.tap(find.text('Unmerge').first);
    await tester.pumpAndSettle();

    final anna = repository.identityGraph.contacts().where(
      (c) => c.displayName.contains('Anna'),
    );
    expect(
      anna.every((c) => c.handles.length < 3),
      isTrue,
      reason: 'one of Anna\'s three legs should have been split out',
    );
    expect(
      repository.identityGraph.contacts().where((c) => c.isMerged).length,
      before,
      reason: 'Anna keeps two legs, so she is still merged',
    );
  });

  testWidgets('the picker finds a chat by the name the inbox shows', (
    tester,
  ) async {
    // The user calls Konrad "Kollege K." — a nickname, which the network's
    // own name for him knows nothing about.
    final repository = DemoChatRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          chatsProvider.overrideWith(
            (ref) => Stream.value([
              const Chat(
                id: '!konrad_wa_room:example.org',
                title: 'Kollege K.',
                sources: [
                  ChatSource(
                    roomId: '!konrad_wa_room:example.org',
                    network: ChatNetwork.whatsapp,
                  ),
                ],
              ),
            ]),
          ),
        ],
        child: MaterialApp(
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const MergeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Merge two chats'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'kollege');
    await tester.pump();
    expect(find.text('Konrad Majewski on WhatsApp'), findsOneWidget);
    expect(find.text('Michael Johnson on WhatsApp'), findsNothing);
  });

  group('in German', () {
    const german = Locale('de');

    testWidgets('the manual merge pickers ask in German', (tester) async {
      await pump(tester, locale: german);

      await tester.tap(find.text('Zwei Chats zusammenführen'));
      await tester.pumpAndSettle();
      expect(find.text('Welche Unterhaltung zusammenführen?'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Michael');
      await tester.pump();
      expect(find.text('Michael Johnson auf WhatsApp'), findsOneWidget);
      expect(find.textContaining(' on '), findsNothing);

      await tester.tap(find.text('Michael Johnson auf WhatsApp'));
      await tester.pumpAndSettle();
      expect(
        find.text('Michael Johnson auf WhatsApp zusammenführen mit…'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'Michael');
      await tester.pump();

      await tester.tap(find.text('Michael Johnson auf Discord'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Michael Johnson auf WhatsApp und Michael Johnson auf Discord '
          'zusammengeführt. Das ist jetzt eine Unterhaltung.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('rejecting a suggestion says so in German', (tester) async {
      await pump(tester, locale: german);

      await tester.tap(find.text('Nicht dieselbe Person'));
      await tester.pump();

      expect(
        find.textContaining(
          'bleiben getrennt. Dieser Vorschlag kommt nicht wieder.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('kept separate'), findsNothing);
    });

    testWidgets('unmerging says so in German', (tester) async {
      await pump(tester, locale: german);

      await tester.tap(find.text('Trennen').first);
      await tester.pump();

      expect(
        find.textContaining(' ist wieder eine eigene Unterhaltung.'),
        findsOneWidget,
      );
    });

    testWidgets('a screen reader hears who is on which network in German', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, locale: german);

      expect(
        find.bySemanticsLabel(
          RegExp(r'^Michael Johnson auf \w+ und Michael Johnson auf \w+ sind'),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });
  });
}
