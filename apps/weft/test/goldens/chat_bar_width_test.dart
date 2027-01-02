import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_bar_layout.dart';
import 'package:weft/features/chat/chat_search.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import '../support/golden_harness.dart';
import '../support/seeded_repository.dart';

/// The name in the chat's bar stays readable on a small phone.
///
/// On a 360dp phone at a large text size the call, merge, search and menu
/// buttons left the name one letter and an ellipsis. The bar now tightens
/// around the face and folds its rarer verbs into the menu; these hold it to
/// keeping at least [chatBarMinTitleChars] characters of the name in view.
void main() {
  setUpAll(loadGoldenFonts);

  const name = 'Elisabeth Zumbrunnen';
  late DemoChatRepository demo;

  setUp(() {
    clearMessageDocumentCache();
    demo = DemoChatRepository(uploadTick: Duration.zero);
  });
  tearDown(() => demo.dispose());

  /// The conversation pushed over a home screen, as the inbox opens it, so
  /// the bar has its back arrow.
  Future<void> pumpChat(
    WidgetTester tester, {
    required double width,
    double textScale = 1.3,
    Locale locale = const Locale('de'),
    WeftThemeMode mode = WeftThemeMode.light,
  }) async {
    final repository = _KnownContact(
      demo,
      title: name,
      messages: [seededMessage(eventId: r'$one', body: 'Bis morgen!')],
    );
    await pumpWeft(
      tester,
      const SizedBox.shrink(key: ValueKey('home')),
      size: Size(width, 760),
      mode: mode,
      variant: WeftGoldenVariant(
        name: 'narrow',
        locale: locale,
        textScale: textScale,
      ),
      repository: repository,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ChatView(chatId: repository.chatId),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
  }

  /// How wide the name's first [chars] characters are, drawn as the bar
  /// draws them.
  double widthOf(WidgetTester tester, int chars) {
    final text = tester.widget<Text>(
      find.byKey(const ValueKey('chat-bar-title')),
    );
    final context = tester.element(
      find.byKey(const ValueKey('chat-bar-title')),
    );
    final painter = TextPainter(
      text: TextSpan(
        text: name.substring(0, chars),
        style: DefaultTextStyle.of(context).style.merge(text.style),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
    )..layout();
    addTearDown(painter.dispose);
    return painter.width;
  }

  double titleWidth(WidgetTester tester) =>
      tester.getSize(find.byKey(const ValueKey('chat-bar-title'))).width;

  for (final (locale, label) in const [
    (Locale('de'), 'German'),
    (Locale('ar'), 'Arabic'),
  ]) {
    testWidgets(
      'at 360dp and 1.3x text, $label: twelve characters of the name fit',
      (tester) async {
        await pumpChat(tester, width: 360, locale: locale);
        expect(
          titleWidth(tester),
          greaterThanOrEqualTo(widthOf(tester, chatBarMinTitleChars)),
        );
        // The rarer verbs moved into the menu; the menu and the way back
        // stayed.
        expect(find.byIcon(Icons.search_rounded), findsNothing);
        expect(find.byIcon(Icons.merge_rounded), findsNothing);
        expect(find.byIcon(Icons.more_vert), findsOneWidget);
        expect(find.byType(BackButton), findsOneWidget);
      },
    );
  }

  testWidgets('at 320dp and 1.3x text the name still gets ten characters', (
    tester,
  ) async {
    await pumpChat(tester, width: 320);
    expect(titleWidth(tester), greaterThanOrEqualTo(widthOf(tester, 10)));
  });

  testWidgets('in right-to-left the name sits after the face', (tester) async {
    await pumpChat(tester, width: 360, locale: const Locale('ar'));
    final title = tester.getRect(find.byKey(const ValueKey('chat-bar-title')));
    final back = tester.getRect(find.byType(BackButton));
    final menu = tester.getRect(find.byIcon(Icons.more_vert));
    // Back arrow on the right, menu on the left, name between them.
    expect(back.left, greaterThan(title.right));
    expect(menu.right, lessThan(title.left));
  });

  testWidgets('a folded search is one tap away in the menu', (tester) async {
    await pumpChat(tester, width: 360);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-menu-merge')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-menu-search')));
    await tester.pumpAndSettle();
    expect(find.byType(ChatSearchBar), findsOneWidget);
  });

  testWidgets('a wide bar keeps every verb a button', (tester) async {
    await pumpChat(
      tester,
      width: 600,
      textScale: 1,
      locale: const Locale('en'),
    );
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
    expect(find.byIcon(Icons.merge_rounded), findsOneWidget);
  });

  group('chatBarLayout', () {
    test('stays roomy while the name has its room', () {
      expect(
        chatBarLayout(
          width: 600,
          hasLeading: true,
          minTitleWidth: 120,
          hasMenuAnyway: false,
        ),
        (folded: const <ChatBarVerb>{}, tight: false),
      );
    });

    test('tightens before it folds anything', () {
      final layout = chatBarLayout(
        width: 390,
        hasLeading: true,
        minTitleWidth: 120,
        hasMenuAnyway: false,
      );
      expect(layout.tight, isTrue);
      expect(layout.folded, isEmpty);
    });

    test('folds merge, then search, until the name fits', () {
      expect(
        chatBarLayout(
          width: 360,
          hasLeading: true,
          minTitleWidth: 137,
          hasMenuAnyway: false,
        ).folded,
        {ChatBarVerb.merge, ChatBarVerb.search},
      );
      expect(
        chatBarLayout(
          width: 400,
          hasLeading: true,
          minTitleWidth: 137,
          hasMenuAnyway: true,
        ).folded,
        {ChatBarVerb.merge},
      );
    });
  });

  testWidgets('golden: 360dp, 1.3x text, German', (tester) async {
    await pumpChat(tester, width: 360);
    await expectLater(
      find.byType(AppBar),
      matchesGoldenFile('chat_bar_narrow_360_de.png'),
    );
  });
}

/// The seeded chat with somebody the app knows: merging is offered for nobody
/// else.
class _KnownContact extends SeededChatRepository {
  _KnownContact(super.inner, {required super.messages, super.title});

  @override
  IdentityGraph get identityGraph => IdentityGraph(
    handles: [
      NetworkHandle(
        id: 'seeded-contact',
        network: chat.sources.first.network,
        remoteId: 'seeded-contact',
        matrixUserId: '@seeded-contact:example.org',
        roomId: chat.roomIds.first,
      ),
    ],
  );
}
