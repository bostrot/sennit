import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/emoji_only.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/seeded_repository.dart';

/// A message of a few emoji and nothing else is drawn large, with or without
/// its bubble as the reader chose.
void main() {
  group('emojiOnlyCount', () {
    test('counts what the reader sees as one emoji as one', () {
      expect(emojiOnlyCount('👍'), 1);
      expect(emojiOnlyCount('❤️'), 1);
      expect(emojiOnlyCount('👍🏽'), 1);
      expect(emojiOnlyCount('👨‍👩‍👧'), 1);
      expect(emojiOnlyCount('🇩🇪'), 1);
      expect(emojiOnlyCount('1️⃣'), 1);
    });

    test('allows spaces between them and up to three', () {
      expect(emojiOnlyCount(' 😂 😂 '), 2);
      expect(emojiOnlyCount('🎉🎉🎉'), 3);
      expect(emojiOnlyCount('🎉🎉🎉🎉'), 0);
    });

    test('is zero for anything that is not only emoji', () {
      expect(emojiOnlyCount(''), 0);
      expect(emojiOnlyCount('   '), 0);
      expect(emojiOnlyCount('ok 👍'), 0);
      expect(emojiOnlyCount('1'), 0);
      expect(emojiOnlyCount('#'), 0);
      expect(emojiOnlyCount('!'), 0);
      expect(emojiOnlyCount(':)'), 0);
      expect(emojiOnlyCount('©'), 0);
      expect(emojiOnlyCount('™'), 0);
    });
  });

  test('the bubble switch travels with device sync', () {
    expect(SyncPolicy.syncsSetting(WeftSettings.emojiOnlyBubble), isTrue);
  });

  group('in the conversation', () {
    final party = seededMessage(eventId: r'$e', body: '🎉', minutesAgo: 20);
    final words = seededMessage(eventId: r'$w', body: 'party', minutesAgo: 10);

    late DemoChatRepository demo;
    late WeftStores stores;

    setUp(() {
      clearMessageDocumentCache();
      demo = DemoChatRepository(uploadTick: Duration.zero);
      stores = WeftStores.inMemory();
    });
    tearDown(() => demo.dispose());

    Future<void> pump(WidgetTester tester) async {
      final repository = SeededChatRepository(demo, messages: [party, words]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(repository),
            storesProvider.overrideWithValue(stores),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: ChatView(chatId: repository.chatId),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    double fontSizeOf(WidgetTester tester, String text) {
      final rich = tester.widget<RichText>(
        find.text(text, findRichText: true).first,
      );
      double? size;
      rich.text.visitChildren((span) {
        if (span is TextSpan && (span.text?.contains(text) ?? false)) {
          size = span.style?.fontSize;
          return false;
        }
        return true;
      });
      return size ?? rich.text.style!.fontSize!;
    }

    bool hasBubble(WidgetTester tester, String text) {
      final palette = tester
          .element(find.text(text, findRichText: true).first)
          .palette;
      return tester
          .widgetList<Container>(
            find.ancestor(
              of: find.text(text, findRichText: true).first,
              matching: find.byType(Container),
            ),
          )
          .any(
            (c) =>
                c.decoration is BoxDecoration &&
                (c.decoration! as BoxDecoration).color == palette.peerBubble,
          );
    }

    testWidgets('emoji alone are drawn large, in their bubble by default', (
      tester,
    ) async {
      await pump(tester);

      expect(
        fontSizeOf(tester, '🎉'),
        greaterThan(2 * fontSizeOf(tester, 'party')),
      );
      expect(hasBubble(tester, '🎉'), isTrue);
      expect(hasBubble(tester, 'party'), isTrue);
    });

    testWidgets('switched off, they lose the bubble and words keep theirs', (
      tester,
    ) async {
      await pump(tester);

      stores.settings.setBool(WeftSettings.emojiOnlyBubble, value: false);
      ProviderScope.containerOf(
        tester.element(find.byType(ChatView)),
      ).read(settingsRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();

      expect(hasBubble(tester, '🎉'), isFalse);
      expect(hasBubble(tester, 'party'), isTrue);
      expect(
        fontSizeOf(tester, '🎉'),
        greaterThan(2 * fontSizeOf(tester, 'party')),
      );
    });
  });
}
