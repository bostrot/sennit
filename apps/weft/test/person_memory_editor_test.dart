/// The memory editors — a chat's and a person's — and the personal memory
/// settings.
///
/// The editors' promises: what is typed is kept, a suggested fact reaches a
/// note only through its tick or "Add to profile", and "Learn from chat" asks
/// nothing of the model while the memory switch is off. The settings screen's: the switch is off
/// until turned on, and the two that depend on it cannot be turned on alone.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/person_memory_screen.dart';
import 'package:weft/features/settings/person_memory_settings_screen.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

const _anna = Chat(
  id: '!dm:example.org',
  title: 'Anna',
  sources: [
    ChatSource(roomId: '!dm:example.org', network: ChatNetwork.whatsapp),
  ],
);
const _keys = ['room:!dm:example.org'];
const MemoryPerson _person = (name: 'Anna', keys: ['dm:!dm:example.org']);
const _family = Chat(
  id: '!family:example.org',
  title: 'Family',
  isGroup: true,
  sources: [
    ChatSource(roomId: '!family:example.org', network: ChatNetwork.whatsapp),
  ],
);
const _familyKeys = ['room:!family:example.org'];

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const size = Size(500, 1400);

  Future<WeftStores> pumpEditor(
    WidgetTester tester, {
    MemoryBook book = MemoryBook.empty,
    Chat chat = _anna,
  }) async {
    final stores = WeftStores.inMemory()..personMemory = book.encode();
    await pumpWeft(
      tester,
      MemoryEditor.chat(
        chat: chat,
        people: const [_person],
        loadMessages: (_, {since}) async => const [],
      ),
      size: size,
      stores: stores,
    );
    return stores;
  }

  MemoryBook bookOf(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(MemoryEditor)),
  ).read(personMemoryProvider);

  Finder noteField() => find.byKey(const ValueKey('memory-note'));

  testWidgets('shows the note, says it is not sent, and keeps what is typed', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      book: MemoryBook.empty.withNote(_person.keys, 'Calls me Ricky'),
    );
    expect(find.text(en.personMemoryScreenTitle('Anna')), findsOneWidget);
    expect(find.text('Calls me Ricky'), findsOneWidget);
    expect(find.text(en.personMemoryOffNotice), findsOneWidget);

    await tester.enterText(noteField(), 'Calls me Ricky\n- Du, never Sie');
    // Saved a moment after typing stops, not on every key.
    expect(bookOf(tester).noteFor(_person.keys), 'Calls me Ricky');
    await tester.pump(const Duration(seconds: 1));
    expect(
      bookOf(tester).noteFor(_person.keys),
      'Calls me Ricky\n- Du, never Sie',
    );
  });

  testWidgets('says so where a fact is not used, for want of its chat', (
    tester,
  ) async {
    MemoryBook learned(Set<String>? rooms) => MemoryBook.empty
        .applyLearning(
          const MemoryUpdate(adds: [MemoryAddition('Has a dog')]),
          chatKeys: _person.keys,
          people: const [_person],
          numbered: const [],
          rooms: rooms,
          now: DateTime(2026, 12, 1),
        )
        .book;
    final hint = find.text(en.personMemoryUnplaced(en.personMemoryLearn));
    final line = find.textContaining(en.personMemoryUnknownChat);
    await pumpEditor(tester, book: learned(null));
    expect(find.text('Has a dog'), findsOneWidget);
    expect(hint, findsOneWidget);
    expect(line, findsOneWidget);
    // The user makes it theirs.
    await tester.tap(find.byTooltip(en.personMemoryPin));
    await tester.pump();
    expect(hint, findsNothing);
    expect(line, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pumpEditor(tester, book: learned({_anna.id}));
    expect(find.text('Has a dog'), findsOneWidget);
    expect(hint, findsNothing);
    expect(line, findsNothing);
  });

  testWidgets('a pin from before is used after one tap', (tester) async {
    await pumpEditor(
      tester,
      book: MemoryBook(
        learned: {
          _person.keys.single: [
            LearnedFact('Has a dog', at: DateTime(2026, 12), pinned: true),
          ],
        },
      ),
    );
    final line = find.textContaining(en.personMemoryUnknownChat);
    final button = find.text(en.personMemoryUseAnyway);
    expect(line, findsOneWidget);
    expect(find.text(en.personMemoryLearnedHint), findsOneWidget);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    expect(line, findsNothing);
    expect(button, findsNothing);
    expect(find.byTooltip(en.personMemoryUnpin), findsOneWidget);
    expect(bookOf(tester).learned[_person.keys.single]!.single.byUser, isTrue);
  });

  testWidgets('a fact out of an old backup shows no made-up day', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      book: MemoryBook.fromArchive({_person.keys.single: '- Has a dog'}),
    );
    expect(find.text('Has a dog'), findsOneWidget);
    expect(find.textContaining('1970'), findsNothing);
  });

  /// Another device's memory, as device sync files it here.
  void arrives(WidgetTester tester, WeftStores stores, MemoryBook book) {
    stores.personMemory = book.encode();
    ProviderScope.containerOf(
      tester.element(find.byType(MemoryEditor)),
    ).read(settingsRevisionProvider.notifier).bump();
  }

  testWidgets('a note from another device is shown, and kept on leaving', (
    tester,
  ) async {
    final stores = await pumpEditor(
      tester,
      book: MemoryBook.empty.withNote(_person.keys, 'From here'),
    );
    arrives(
      tester,
      stores,
      MemoryBook.empty.withNote(_person.keys, 'From there'),
    );
    await tester.pumpAndSettle();
    expect(find.text('From there'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(
      MemoryBook.decode(stores.personMemory).noteFor(_person.keys),
      'From there',
    );
  });

  testWidgets('what is being typed outlives a sync, and is saved', (
    tester,
  ) async {
    final stores = await pumpEditor(tester);
    await tester.enterText(noteField(), 'Half a sent');
    arrives(
      tester,
      stores,
      MemoryBook.empty.withNote(_person.keys, 'From there').withNote(const [
        'dm:!other:example.org',
      ], 'Someone else'),
    );
    await tester.pump();
    expect(find.text('Half a sent'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    final saved = MemoryBook.decode(stores.personMemory);
    expect(saved.noteFor(_person.keys), 'Half a sent');
    expect(saved.noteFor(const ['dm:!other:example.org']), 'Someone else');
  });

  testWidgets('a direct chat shows one memory: the chat\'s and the person\'s', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      book: MemoryBook.empty
          .withNote(_keys, '- Lisbon trip in May\n- Calls me Ricky')
          .withNote(_person.keys, '- My sister\n- Calls me Ricky'),
    );
    await tester.pump();
    expect(find.text(en.personMemoryScreenTitle('Anna')), findsOneWidget);
    expect(find.text(en.groupMemoryTitle), findsNothing);
    const joined = '- My sister\n- Calls me Ricky\n\n- Lisbon trip in May';
    expect(tester.widget<TextField>(noteField()).controller!.text, joined);
    // Folded in once open: nothing left under the chat's rooms.
    expect(bookOf(tester).noteFor(_person.keys), joined);
    expect(bookOf(tester).noteFor(_keys), isEmpty);
  });

  testWidgets('an empty note offers the suggested headings', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.text(en.personMemoryUseTemplate));
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.widget<TextField>(noteField()).controller!.text,
      en.directMemoryHint,
    );
    expect(find.text(en.personMemoryUseTemplate), findsNothing);
  });

  testWidgets('a suggestion reaches the note only through its tick', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      book: MemoryBook.empty.withNote(_keys, 'Calls me Ricky').withProposals(
        _keys,
        const ['Daughter Mia, born 12 March', 'Likes jazz'],
      ),
    );
    expect(find.text(en.personMemorySuggestionsTitle), findsOneWidget);
    expect(find.text('Daughter Mia, born 12 March'), findsOneWidget);

    // Typed but not yet saved: accepting must add to this, not to the old
    // note.
    await tester.enterText(noteField(), 'Calls me Ricky\nDu');
    await tester.tap(find.byTooltip(en.personMemoryAccept).first);
    await tester.pump();
    expect(
      bookOf(tester).noteFor(_person.keys),
      'Calls me Ricky\nDu\n- Daughter Mia, born 12 March',
    );
    expect(
      tester.widget<TextField>(noteField()).controller!.text,
      'Calls me Ricky\nDu\n- Daughter Mia, born 12 March',
    );

    await tester.tap(find.byTooltip(en.personMemoryDismiss));
    await tester.pump();
    expect(bookOf(tester).suggestionsFor(_person.keys), isEmpty);
    expect(bookOf(tester).suggestionsFor(_keys), isEmpty);
    expect(bookOf(tester).noteFor(_person.keys), isNot(contains('jazz')));
    expect(find.text(en.personMemorySuggestionsTitle), findsNothing);
  });

  testWidgets('"Add to profile" puts a group\'s fact in a person\'s memory', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      chat: _family,
      book: MemoryBook.empty.withProposals(_familyKeys, const [
        'Calls me Ricky',
      ]),
    );
    expect(find.text(en.groupMemoryTitle), findsWidgets);
    await tester.tap(find.byTooltip(en.personMemoryPromote));
    await tester.pump();
    expect(bookOf(tester).noteFor(_person.keys), '- Calls me Ricky');
    expect(bookOf(tester).noteFor(_familyKeys), isEmpty);
    expect(bookOf(tester).suggestionsFor(_familyKeys), isEmpty);
  });

  testWidgets('a person\'s memory counts toward a few lines', (tester) async {
    await pumpWeft(
      tester,
      MemoryEditor.person(person: _person),
      size: size,
      stores: WeftStores.inMemory(),
    );
    expect(find.text(en.personMemoryScreenTitle('Anna')), findsOneWidget);
    expect(find.text(en.personMemorySharedHint), findsOneWidget);
    expect(find.text(en.personMemoryLearn), findsNothing);
    expect(find.text('0 / $kPersonMemorySoftLimit'), findsOneWidget);

    await tester.enterText(noteField(), 'x' * (kPersonMemorySoftLimit + 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(en.personMemoryCondense), findsOneWidget);
    expect(bookOf(tester).noteFor(_person.keys), hasLength(301));
  });

  testWidgets('the writing style stands apart, and edits like a fact', (
    tester,
  ) async {
    final book = MemoryBook.empty
        .applyLearning(
          const MemoryUpdate(
            adds: [MemoryAddition('Lisbon trip in May')],
            styles: {'me': 'Very short, all lowercase, often 😅'},
          ),
          chatKeys: _keys,
          people: const [_person],
          numbered: const [],
          now: DateTime(2026, 11, 24, 9),
        )
        .book;
    await pumpEditor(tester, book: book);
    expect(find.text(en.personMemoryStyleTitle), findsOneWidget);
    expect(find.text(en.personMemoryMyStyleHint), findsOneWidget);
    final style = find.byKey(const ValueKey('memory-style'));
    expect(
      find.descendant(
        of: style,
        matching: find.text('Very short, all lowercase, often 😅'),
      ),
      findsOneWidget,
    );
    // Shown once, not again among the facts.
    expect(find.text('Very short, all lowercase, often 😅'), findsOneWidget);

    await tester.tap(
      find.descendant(of: style, matching: find.byIcon(Icons.edit_outlined)),
    );
    await tester.pumpAndSettle();
    expect(find.text(en.personMemoryEditStyle), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('memory-fact-edit')),
      'Short, lowercase',
    );
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    final edited = bookOf(tester).styleFor(_keys)!;
    expect(edited.text, 'Short, lowercase');
    expect(edited.pinned, isTrue);
  });

  testWidgets('learning asks nothing while the memory is off', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const ValueKey('memory-learn')));
    await tester.pumpAndSettle();
    expect(find.text(en.personMemoryLearnOff), findsOneWidget);
    expect(bookOf(tester).suggestionsFor(_person.keys), isEmpty);
  });

  group('settings', () {
    testWidgets('everything is off until the master switch is on', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      await pumpWeft(
        tester,
        const PersonMemorySettingsScreen(),
        size: size,
        stores: stores,
      );
      expect(find.text(en.personMemoryExplainer), findsOneWidget);

      SwitchListTile tile(String title) => tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, title),
      );
      expect(tile(en.personMemoryUseInAi).value, isFalse);
      expect(tile(en.personMemoryAutoTitle).onChanged, isNull);
      expect(tile(en.personMemoryAutoTitle).value, isFalse);
      expect(tile(en.personMemoryEncryptedTitle).onChanged, isNull);

      await tester.tap(find.text(en.personMemoryUseInAi));
      await tester.pumpAndSettle();
      expect(stores.settings.getBool(WeftSettings.personMemoryInAi), isTrue);
      // Automatic learning can be switched now, and is left to its default:
      // off, with no model set up to learn with.
      expect(tile(en.personMemoryAutoTitle).onChanged, isNotNull);
      expect(tile(en.personMemoryAutoTitle).value, isFalse);
      expect(
        stores.settings.getString(WeftSettings.personMemoryAutoLearn),
        isNull,
      );
      expect(tile(en.personMemoryEncryptedTitle).value, isFalse);
      expect(
        stores.settings.getBool(WeftSettings.personMemoryEncryptedChats),
        isFalse,
      );
    });

    testWidgets('memory and learning are on once an AI is set up', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.aiSource, 'server')
        ..setString(WeftSettings.llmBaseUrl, 'http://llm.local/v1')
        ..setString(WeftSettings.llmModel, 'qwen');
      await pumpWeft(
        tester,
        const PersonMemorySettingsScreen(),
        size: size,
        stores: stores,
      );

      SwitchListTile tile(String title) => tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, title),
      );
      expect(tile(en.personMemoryUseInAi).value, isTrue);
      expect(tile(en.personMemoryAutoTitle).value, isTrue);
      // Still sent nowhere it was not agreed to.
      expect(tile(en.personMemoryEncryptedTitle).value, isFalse);
    });

    // The explainer once took half a phone screen. One or two lines in every
    // language, at phone width, in the real font; the whole story is behind
    // "Learn more".
    group('text length', () {
      setUpAll(loadGoldenFonts);
      for (final locale in const ['en', 'de', 'es', 'fr', 'pt', 'zh']) {
        testWidgets('the explainer is two lines at most, in $locale', (
          tester,
        ) async {
          await pumpWeft(
            tester,
            const PersonMemorySettingsScreen(),
            size: const Size(390, 844),
            stores: WeftStores.inMemory(),
            variant: WeftGoldenVariant(name: locale, locale: Locale(locale)),
          );
          final l10n = lookupAppL10n(Locale(locale));
          final explainer = find.byKey(
            const ValueKey('person-memory-explainer'),
          );
          final lineHeight = tester
              .renderObject<RenderParagraph>(explainer)
              .getFullHeightForCaret(const TextPosition(offset: 0));
          expect(
            tester.getSize(explainer).height,
            lessThanOrEqualTo(lineHeight * 2 + 1),
          );
          expect(find.text(l10n.personMemoryLearnMore), findsOneWidget);
          for (final subtitle in [
            l10n.personMemoryUseInAiSubtitle,
            l10n.personMemoryAutoSubtitle,
            l10n.personMemoryEncryptedSubtitle,
          ]) {
            expect(subtitle.length, lessThanOrEqualTo(70), reason: subtitle);
          }

          await tester.tap(find.text(l10n.personMemoryLearnMore));
          await tester.pumpAndSettle();
          expect(find.text(l10n.personMemoryDetailsTitle), findsOneWidget);
        });
      }
    });
  });
}
