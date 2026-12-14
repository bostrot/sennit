// The searchable chat picker that settings, saved lists and auto-reply rules
// choose conversations with.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart'
    show chatsProvider, mediaHeadersProvider;
import 'package:weft/features/chat_picker/chat_picker.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  Chat chat(
    String id,
    String title, {
    ChatNetwork network = ChatNetwork.whatsapp,
    String? handleId,
    int daysAgo = 0,
    bool archived = false,
  }) => Chat(
    id: id,
    title: title,
    sources: [ChatSource(roomId: id, network: network, handleId: handleId)],
    activityAt: DateTime(2026, 12, 14).subtract(Duration(days: daysAgo)),
    archived: archived,
  );

  final jose = chat('!jose', 'José Álvarez', daysAgo: 3);
  final spaced = chat('!spaced', '+44 7984 917261', daysAgo: 1);
  final plain = chat(
    '!plain',
    '+447984917261',
    network: ChatNetwork.signal,
    daysAgo: 2,
  );
  final anna = chat(
    '!anna',
    'Anna',
    network: ChatNetwork.telegram,
    handleId: 'telegram:+4915142227832',
    daysAgo: 5,
  );
  final old = chat('!old', 'Archived friend', archived: true);

  group('chatMatchesQuery', () {
    test('ignores case and accents', () {
      expect(chatMatchesQuery(jose, 'jose'), isTrue);
      expect(chatMatchesQuery(jose, 'ALVAREZ'), isTrue);
      expect(chatMatchesQuery(jose, 'josé á'), isTrue);
      expect(chatMatchesQuery(jose, 'maria'), isFalse);
    });

    test('compares numbers by their digits', () {
      for (final query in ['+44 7984', '447984917261', '7984 917 261']) {
        expect(chatMatchesQuery(spaced, query), isTrue, reason: query);
        expect(chatMatchesQuery(plain, query), isTrue, reason: query);
      }
      expect(chatMatchesQuery(spaced, '+49'), isFalse);
    });

    test('finds a named chat by the number behind it', () {
      expect(chatMatchesQuery(anna, '0151 4222'), isFalse);
      expect(chatMatchesQuery(anna, '151 4222 7832'), isTrue);
    });

    test('matches the network, word by word', () {
      expect(chatMatchesQuery(anna, 'telegram'), isTrue);
      expect(chatMatchesQuery(anna, 'telegram anna'), isTrue);
      expect(chatMatchesQuery(anna, 'signal anna'), isFalse);
    });

    test('an empty query matches everything', () {
      expect(chatMatchesQuery(jose, '   '), isTrue);
    });
  });

  group('ChatPicker', () {
    /// Opens the picker over a button and returns what Done handed back,
    /// once it has.
    Future<List<Chat>? Function()> open(
      WidgetTester tester, {
      Set<String> initial = const {},
      List<Chat>? chats,
    }) async {
      List<Chat>? picked;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatsProvider.overrideWith(
              (ref) => Stream.value(chats ?? [jose, spaced, plain, anna, old]),
            ),
            mediaHeadersProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => picked = await pushChatPicker(
                  context,
                  title: 'Pick',
                  initial: initial,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return () => picked;
    }

    List<String> titles(WidgetTester tester) => [
      for (final tile in tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      ))
        (tile.title! as Text).data!,
    ];

    testWidgets('lists recent chats first and leaves archived ones out', (
      tester,
    ) async {
      await open(tester);
      expect(titles(tester), [
        '+44 7984 917261',
        '+447984917261',
        'José Álvarez',
        'Anna',
      ]);
      // The network tells two chats with the same number apart.
      expect(find.text('WhatsApp'), findsWidgets);
      expect(find.text('Signal'), findsOneWidget);
    });

    testWidgets('filters as the user types', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), '7984917');
      await tester.pump();
      expect(titles(tester), ['+44 7984 917261', '+447984917261']);

      await tester.enterText(find.byType(TextField), 'jose');
      await tester.pump();
      expect(titles(tester), ['José Álvarez']);

      await tester.enterText(find.byType(TextField), 'nobody');
      await tester.pump();
      expect(titles(tester), isEmpty);
      expect(find.text(en.settingsChatsNoMatch), findsOneWidget);

      await tester.tap(find.byTooltip(en.shareClearSearch));
      await tester.pump();
      expect(titles(tester), hasLength(4));
    });

    testWidgets('chats already chosen come first, ticked', (tester) async {
      await open(tester, initial: {anna.id});
      expect(titles(tester).first, 'Anna');
      final first = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile).first,
      );
      expect(first.value, isTrue);
    });

    testWidgets('several can be ticked, and Done returns them', (tester) async {
      final picked = await open(tester, initial: {anna.id});

      await tester.enterText(find.byType(TextField), 'jose');
      await tester.pump();
      await tester.tap(find.text('José Álvarez'));
      await tester.pump();
      await tester.tap(find.byTooltip(en.shareClearSearch));
      await tester.pump();
      await tester.tap(find.text('Anna'));
      await tester.pump();
      await tester.tap(find.text('+447984917261'));
      await tester.pump();
      await tester.tap(find.text(en.commonDone));
      await tester.pumpAndSettle();

      expect(picked()?.map((c) => c.id), [plain.id, jose.id]);
    });

    testWidgets('says so when there are no chats at all', (tester) async {
      await open(tester, chats: const []);
      expect(find.text(en.chatPickerEmpty), findsOneWidget);
    });
  });
}
