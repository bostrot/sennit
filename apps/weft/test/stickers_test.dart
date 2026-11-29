// Stickers: the composer's Stickers tab, Settings ▸ Stickers, and the two
// message actions that take a received sticker into the user's packs.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/demo_sticker_packs.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/emoji_catalogue.dart';
import 'package:weft/features/chat/message_actions_sheet.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/stickers/sticker_picker.dart';
import 'package:weft/features/stickers/sticker_providers.dart';
import 'package:weft/features/stickers/stickers_screen.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  late DemoStickerPacks packs;

  setUp(() => packs = DemoStickerPacks());

  Widget app(Widget home, {List<Override> overrides = const []}) =>
      ProviderScope(
        overrides: [
          stickerPacksProvider.overrideWithValue(packs),
          emojiVersionProvider.overrideWithValue(16.0),
          ...overrides,
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: home,
        ),
      );

  Finder inSheet(Finder finder) =>
      find.descendant(of: find.byType(BottomSheet), matching: finder);

  group('composer', () {
    late DemoChatRepository demo;

    setUp(() {
      clearMessageDocumentCache();
      demo = DemoChatRepository(uploadTick: Duration.zero);
    });
    tearDown(() => demo.dispose());

    Future<void> pumpChat(WidgetTester tester) async {
      await tester.pumpWidget(
        app(
          const ChatView(chatId: 'merged:anna'),
          overrides: [chatRepositoryProvider.overrideWithValue(demo)],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await tester.pumpAndSettle();
    }

    testWidgets('a sticker is sent as one, into the chat, and remembered', (
      tester,
    ) async {
      await pumpChat(tester);
      await tester.tap(inSheet(find.text('Stickers')));
      await tester.pumpAndSettle();

      // The user's own pack first, then the pack they added.
      expect(inSheet(find.text('My stickers')), findsOneWidget);
      await tester.tap(inSheet(find.byTooltip('Cats')));
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.bySemanticsLabel('blep')));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(packs.sent, hasLength(1));
      expect(packs.sent.single.$1, startsWith('!anna_'));
      expect(packs.sent.single.$2.shortcode, 'blep');

      // Next time the recents come first.
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.text('Stickers')));
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Recent')), findsOneWidget);
      expect(inSheet(find.bySemanticsLabel('blep')), findsOneWidget);
    });

    testWidgets('an emoji goes into the message, not out', (tester) async {
      await pumpChat(tester);
      await tester.tap(inSheet(find.text('😀')).first);
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byType(WeftLabelledField),
          matching: find.byType(TextField),
        ),
      );
      expect(field.controller!.text, '😀');
      expect(packs.sent, isEmpty);
    });
  });

  group('picker', () {
    Future<void> pumpPicker(
      WidgetTester tester, {
      String? roomId,
      bool autoDownload = true,
    }) async {
      await tester.pumpWidget(
        app(
          Scaffold(
            body: StickerPicker(roomId: roomId, onPick: (_) {}),
          ),
          overrides: [
            mediaAutoDownloadProvider.overrideWithValue(autoDownload),
          ],
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('says how to get stickers when there are none', (tester) async {
      packs = DemoStickerPacks(mine: const [], offered: const {});
      await pumpPicker(tester);
      expect(find.text('No stickers yet'), findsOneWidget);
      expect(find.text('Manage packs'), findsOneWidget);
    });

    testWidgets("offers a room's own packs inside that room only", (
      tester,
    ) async {
      await pumpPicker(tester, roomId: '!birds:demo');
      expect(find.byTooltip('Birds'), findsOneWidget);

      await pumpPicker(tester, roomId: '!elsewhere:demo');
      expect(find.byTooltip('Birds'), findsNothing);
    });

    testWidgets('with auto-download off, loads stickers only when asked', (
      tester,
    ) async {
      await pumpPicker(tester, autoDownload: false);
      expect(find.text('Automatic media download is off'), findsOneWidget);
      await tester.tap(find.text('Load'));
      await tester.pumpAndSettle();
      expect(find.text('Automatic media download is off'), findsNothing);
    });
  });

  group('Settings ▸ Stickers', () {
    Future<void> pumpScreen(WidgetTester tester) async {
      await tester.pumpWidget(app(const StickersScreen()));
      await tester.pumpAndSettle();
    }

    testWidgets('lists the packs and what the chats offer', (tester) async {
      await pumpScreen(tester);
      expect(find.text('My stickers'), findsOneWidget);
      expect(find.text('Cats'), findsOneWidget);
      expect(find.text('4 stickers'), findsOneWidget);
      expect(find.text('Shared in your chats'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Add'));
      await tester.pumpAndSettle();
      expect([for (final p in packs.packs()) p.name], ['', 'Cats', 'Birds']);
      expect(find.text('Shared in your chats'), findsNothing);
    });

    testWidgets('renames and removes a pack', (tester) async {
      await pumpScreen(tester);
      await tester.tap(find.byTooltip('More').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Kittens');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Kittens'), findsOneWidget);

      await tester.tap(find.byTooltip('More').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Kittens?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Kittens'), findsNothing);
      expect([for (final p in packs.packs()) p.id], [kPersonalPackId]);
    });

    testWidgets('adds the packs of a room from its link', (tester) async {
      await pumpScreen(tester);
      await tester.tap(find.byTooltip('Add from link'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'not a link');
      await tester.tap(find.widgetWithText(TextButton, 'Add').last);
      await tester.pumpAndSettle();
      expect(find.text('That is not a room link'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'https://matrix.to/#/!birds:demo?via=demo',
      );
      await tester.tap(find.widgetWithText(TextButton, 'Add').last);
      await tester.pumpAndSettle();
      expect(packs.joined, ['!birds:demo']);
      expect(find.text('1 pack added'), findsOneWidget);
    });

    test('a pack link is a room link or a bare room address', () {
      expect(
        stickerPackLink('#stickers:example.org')?.roomIdOrAlias,
        '#stickers:example.org',
      );
      expect(
        stickerPackLink(' !abc:example.org ')?.roomIdOrAlias,
        '!abc:example.org',
      );
      final link = stickerPackLink(
        'https://matrix.to/#/%23stickers:example.org?via=example.org',
      );
      expect(link?.roomIdOrAlias, '#stickers:example.org');
      expect(link?.via, ['example.org']);
      expect(stickerPackLink('https://example.org/stickers'), isNull);
      expect(stickerPackLink('@anna:example.org'), isNull);
    });
  });

  group('message actions', () {
    final sticker = WeftMessage(
      eventId: r'$s1',
      roomId: '!birds:demo',
      network: ChatNetwork.telegram,
      senderId: '@anna:example.org',
      senderName: 'Anna',
      body: 'parrot',
      timestamp: DateTime.utc(2026, 11, 29, 9),
      isOwn: false,
      kind: MessageKind.sticker,
      attachmentUrl: r'$s1',
    );

    Future<MessageActionChoice?> open(
      WidgetTester tester,
      WeftMessage message, {
      bool offered = false,
    }) async {
      MessageActionChoice? choice;
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => choice = await showMessageActionsSheet(
                  context,
                  message: message,
                  stickers: true,
                  stickerPacksOffered: offered,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('a sticker can be saved, and its pack added when shared', (
      tester,
    ) async {
      await open(tester, sticker, offered: true);
      expect(find.text('Save sticker'), findsOneWidget);
      expect(find.text('Add sticker pack'), findsOneWidget);
    });

    testWidgets('no pack to add when the chat shares none', (tester) async {
      await open(tester, sticker);
      expect(find.text('Save sticker'), findsOneWidget);
      expect(find.text('Add sticker pack'), findsNothing);
    });

    testWidgets('nothing about stickers on other messages', (tester) async {
      await open(
        tester,
        WeftMessage(
          eventId: r'$t1',
          roomId: '!birds:demo',
          network: ChatNetwork.telegram,
          senderId: '@anna:example.org',
          senderName: 'Anna',
          body: 'hello',
          timestamp: DateTime.utc(2026, 11, 29, 9),
          isOwn: false,
          kind: MessageKind.text,
        ),
        offered: true,
      );
      expect(find.text('Save sticker'), findsNothing);
      expect(find.text('Add sticker pack'), findsNothing);
    });

    testWidgets('the room packs sheet adds a pack', (tester) async {
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showRoomStickerPacksSheet(context, '!birds:demo'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Sticker packs in this chat'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('Added'), findsOneWidget);
      expect(packs.packs().map((p) => p.name), contains('Birds'));
    });
  });
}
