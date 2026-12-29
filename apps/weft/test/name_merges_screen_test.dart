import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/name_merges_note.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/features/merge/name_merges_screen.dart';

import 'support/golden_harness.dart';
import 'support/name_merges.dart';

/// The contacts merged by name alone: the note that asks to look at them once,
/// and the list. Every name, number and address is invented.
void main() {
  setUpAll(loadGoldenFonts);

  late WeftStores stores;
  late NameMergeRepository repository;
  setUp(() {
    stores = WeftStores.inMemory();
    repository = NameMergeRepository(sampleNameMerges());
  });

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) => pumpWeft(
    tester,
    child,
    repository: repository,
    stores: stores,
    size: const Size(390, 844),
    ownUserId: '@me:example.org',
    variant: variant,
  );

  group('the note', () {
    testWidgets('asks once and leads to the list', (tester) async {
      await pump(tester, const InboxShell());
      expect(find.text('3 contacts merged by name alone'), findsOneWidget);
      await tester.tap(find.byKey(NameMergesNote.checkKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesScreen), findsOneWidget);

      await tester.tap(find.byKey(NameMergesScreen.laterKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesScreen), findsNothing);
      expect(find.byType(NameMergesNote), findsNothing);
      expect(repository.nameMerges.merges, hasLength(3));
    });

    testWidgets('stays away once it was closed', (tester) async {
      await pump(tester, const InboxShell());
      await tester.tap(find.byKey(NameMergesNote.closeKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesNote), findsNothing);
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
    });

    testWidgets('waits until all of them are known', (tester) async {
      repository.complete = false;
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
    });

    testWidgets('is not there when there is nothing to show', (tester) async {
      repository = NameMergeRepository(const []);
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
      await pump(tester, const MergeScreen());
      expect(find.byKey(MergeScreen.nameMergesKey), findsNothing);
    });
  });

  testWidgets('the merged chats lead to it again', (tester) async {
    await pump(tester, const MergeScreen());
    await tester.tap(find.byKey(MergeScreen.nameMergesKey));
    await tester.pumpAndSettle();
    expect(find.byType(NameMergesScreen), findsOneWidget);
  });

  testWidgets('each chat has its network and number or address', (
    tester,
  ) async {
    await pump(tester, const NameMergesScreen());
    expect(find.text('Signal'), findsWidgets);
    expect(find.text('\u2066+4915100012345\u2069'), findsOneWidget);
    expect(find.text('\u2066424242\u2069'), findsOneWidget);
    expect(
      find.text('Renamed: was “Somebody Else” when you first answered.'),
      findsOneWidget,
    );
  });

  testWidgets('Keep and Separate each answer for one contact', (tester) async {
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Keep').first);
    await tester.pumpAndSettle();
    expect(repository.kept.single.name, 'Ben Sample');
    expect(repository.nameMerges.merges, hasLength(2));

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(repository.nameMerges.merges, hasLength(3));

    await tester.tap(find.text('Separate').first);
    await tester.pumpAndSettle();
    expect(repository.separated.single.name, 'Ben Sample');
    expect(repository.nameMerges.merges, hasLength(2));
  });

  testWidgets('says so when nothing is left', (tester) async {
    repository = NameMergeRepository(sampleNameMerges().take(1).toList());
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(find.text('Everything is checked.'), findsOneWidget);
    expect(find.byKey(NameMergesScreen.laterKey), findsNothing);
  });

  for (final locale in AppL10n.supportedLocales) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('fits a phone: $locale at $scale', (tester) async {
        final errors = <FlutterErrorDetails>[];
        final cut = <String>[];
        final before = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = before);
        await pump(
          tester,
          const MergeScreen(),
          variant: WeftGoldenVariant(
            name: 'fit',
            locale: locale,
            textScale: scale,
          ),
        );
        // Opened as the app does: the way back takes room from the title.
        MergeScreen.openNameMerges(tester.element(find.byType(MergeScreen)));
        errors.clear();
        await tester.pumpAndSettle();
        expect(find.byType(BackButton), findsOneWidget);
        cut.addAll([
          for (final text in tester.renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.byType(NameMergesScreen),
              matching: find.byType(RichText),
            ),
          ))
            if (text.didExceedMaxLines) text.text.toPlainText(),
        ]);
        FlutterError.onError = before;
        expect(errors.map((e) => '$e'), isEmpty);
        expect(cut, isEmpty);
      });
    }
  }
}
