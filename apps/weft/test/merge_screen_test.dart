import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/merge_actions.dart';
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
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          mergeStarterProvider.overrideWithValue(openMergeSheet),
        ],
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

  testWidgets('shows a suggestion with its reason, and who is merged', (
    tester,
  ) async {
    await pump(tester);

    expect(find.text('Suggestions'), findsOneWidget);
    expect(find.text('Konrad Majewski'), findsOneWidget);
    expect(find.text('Identical name'), findsOneWidget);
    expect(find.text('Anna Maven'), findsOneWidget);
    expect(find.text('Michael Johnson'), findsOneWidget);
    expect(find.text('Separate'), findsNothing, reason: 'on their own page');
  });

  testWidgets('rejecting a suggestion removes it and it stays gone', (
    tester,
  ) async {
    final repository = await pump(tester);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Konrad Majewski'), findsNothing);
    expect(
      repository.identityGraph.suggestions(),
      isEmpty,
      reason: 'a dismissal is a sticky decision, not a snooze',
    );
  });

  testWidgets('separating one of three leaves the other two merged', (
    tester,
  ) async {
    final repository = await pump(tester);

    await tester.tap(find.text('Anna Maven'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Separate').first);
    await tester.pumpAndSettle();

    expect(find.text('Separate'), findsNWidgets(2));
    expect(
      repository.identityGraph
          .contacts()
          .where((c) => c.displayName.contains('Anna'))
          .map((c) => c.handles.length),
      unorderedEquals([1, 2]),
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
          mergeStarterProvider.overrideWithValue(openMergeSheet),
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

    await tester.tap(find.byTooltip('Merge two chats'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'kollege');
    await tester.pump();
    expect(find.widgetWithText(ListTile, 'Kollege K.'), findsWidgets);
    expect(find.text('No chat matches'), findsNothing);
  });

  group('in German', () {
    const german = Locale('de');

    testWidgets('the whole way is in German', (tester) async {
      await pump(tester, locale: german);

      await tester.tap(find.byTooltip('Zwei Chats zusammenführen'));
      await tester.pumpAndSettle();
      expect(find.text('Welche Unterhaltung zusammenführen?'), findsOneWidget);
      await tester.tap(find.text('Sofia Martinez'));
      await tester.pumpAndSettle();
      expect(find.text('Sofia Martinez zusammenführen mit…'), findsOneWidget);
      await tester.tap(find.text('Isabella Garcia'));
      await tester.pumpAndSettle();
      expect(find.text('Daraus wird ein Chat'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Zusammenführen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ist jetzt ein Chat'), findsOneWidget);
      expect(find.text('Rückgängig'), findsOneWidget);
    });

    testWidgets('rejecting a suggestion says so', (tester) async {
      await pump(tester, locale: german);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump();
      expect(
        find.textContaining(
          'bleiben getrennt. Dieser Vorschlag kommt nicht wieder.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a screen reader hears who is on which network', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, locale: german);
      expect(
        find.bySemanticsLabel(
          RegExp(r'^Konrad Majewski auf \w+ und Konrad Majewski auf \w+ sind'),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });
  });
}
