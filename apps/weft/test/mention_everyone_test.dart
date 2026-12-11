import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/mention_autocomplete.dart';
import 'package:weft/features/chat/mention_suggestions.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';

import 'support/recording_repository.dart';

/// `@` in a group offers to mention everyone, as Matrix's `@room`.
///
/// The SDK turns an `@room` in the body into `m.mentions.room`, and the
/// bridges forward the text as typed, so what matters here is that the right
/// text lands in the field — and that the entry is not offered where the
/// room would not let the ping through.
void main() {
  TextEditingValue at(String text, [int? caret]) => TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret ?? text.length),
  );

  group('when the suggestion opens', () {
    test('an @ at the start or after a space', () {
      expect(mentionQueryAt(at('@'))?.text, '');
      expect(mentionQueryAt(at('hi @ev'))?.text, 'ev');
      expect(mentionQueryAt(at('hi @ev'))?.start, 3);
    });

    test('not in an email address or inside a code span', () {
      expect(mentionQueryAt(at('mail ada@exa')), isNull);
      expect(mentionQueryAt(at('run `foo @bar')), isNull);
    });

    test('not with the caret back inside a word', () {
      expect(mentionQueryAt(at('@everyone', 3)), isNull);
    });

    test('for room, everyone, all and the label, by prefix', () {
      for (final q in ['', 'r', 'ROOM', 'every', 'al', 'all', 'alle']) {
        expect(
          matchesEveryone(q, label: 'Alle'),
          isTrue,
          reason: '@$q should offer everyone',
        );
      }
      expect(matchesEveryone('anna', label: 'Everyone'), isFalse);
      expect(matchesEveryone('rooms', label: 'Everyone'), isFalse);
    });

    test('the pick replaces the query with @room and a space', () {
      final value = at('hi @ev');
      final next = insertRoomMention(value, mentionQueryAt(value)!);
      expect(next.text, 'hi @room ');
      expect(next.selection.baseOffset, next.text.length);

      final middle = at('hi @ev there', 6);
      final inserted = insertRoomMention(middle, mentionQueryAt(middle)!);
      expect(inserted.text, 'hi @room there');
      expect(inserted.selection.baseOffset, 9);
    });
  });

  group('who may notify the room', () {
    test('the default notifications level is 50', () {
      expect(canNotifyRoom(powerLevels: null, ownLevel: 50), isTrue);
      expect(canNotifyRoom(powerLevels: const {}, ownLevel: 0), isFalse);
    });

    test('the room can lower or raise it', () {
      const open = {
        'notifications': {'room': 0},
      };
      const strict = {
        'notifications': {'room': 100},
      };
      expect(canNotifyRoom(powerLevels: open, ownLevel: 0), isTrue);
      expect(canNotifyRoom(powerLevels: strict, ownLevel: 50), isFalse);
      expect(canNotifyRoom(powerLevels: strict, ownLevel: 100), isTrue);
    });
  });

  group('the suggestion', () {
    late TextEditingController controller;
    late FocusNode focus;

    setUp(() {
      controller = TextEditingController();
      focus = FocusNode();
    });
    tearDown(() {
      controller.dispose();
      focus.dispose();
    });

    Future<void> pump(WidgetTester tester, {bool enabled = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: 600,
                child: MentionAutocomplete(
                  controller: controller,
                  focusNode: focus,
                  enabled: enabled,
                  child: TextField(
                    controller: controller,
                    focusNode: focus,
                    autofocus: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
    }

    testWidgets('opens above the field on @', (tester) async {
      await pump(tester);
      await type(tester, 'standup @');
      expect(find.text('Everyone'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('Everyone')).dy,
        lessThan(tester.getTopLeft(find.byType(TextField)).dy),
      );
    });

    testWidgets('Arabic in an English UI opens from the right', (tester) async {
      // The caret of a right-to-left draft is at the field's right-hand end,
      // so that is where the list belongs — not across the field at the left.
      await pump(tester);
      await type(tester, 'مرحبا @');
      final field = tester.getRect(find.byType(TextField));
      final entry = tester.getRect(find.text('Everyone'));
      expect(entry.center.dx, greaterThan(field.center.dx));
      expect(entry.right, lessThanOrEqualTo(field.right));
    });

    testWidgets('closes for a name that is not everyone', (tester) async {
      await pump(tester);
      await type(tester, '@anna');
      expect(find.text('Everyone'), findsNothing);
    });

    testWidgets('a tap inserts @room', (tester) async {
      await pump(tester);
      await type(tester, 'standup @ev');
      await tester.tap(find.text('Everyone'));
      await tester.pump();
      expect(controller.text, 'standup @room ');
      expect(find.text('Everyone'), findsNothing);
    });

    testWidgets('Escape closes it for that query', (tester) async {
      await pump(tester);
      await type(tester, '@');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('Everyone'), findsNothing);
      await type(tester, '@r');
      expect(find.text('Everyone'), findsNothing);
    });

    testWidgets('not offered without the power to notify', (tester) async {
      await pump(tester, enabled: false);
      await type(tester, '@');
      expect(find.text('Everyone'), findsNothing);
    });
  });

  group('in a chat', () {
    late DemoChatRepository demo;
    late RecordingChatRepository repository;

    setUp(() {
      clearMessageDocumentCache();
      demo = DemoChatRepository(uploadTick: Duration.zero);
      repository = RecordingChatRepository(demo);
    });
    tearDown(() => demo.dispose());

    Future<void> pump(WidgetTester tester, String chatId) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [chatRepositoryProvider.overrideWithValue(repository)],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: const WeftAppearance().themeFor(
              Brightness.light,
              surface: WeftSurface.mac,
            ),
            home: ChatView(chatId: chatId),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a group sends @room with Return, Return', (tester) async {
      await pump(tester, '!design_room:example.org');
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'review at four @');
      await tester.pump();
      expect(find.text('Everyone'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(repository.lastCallTo('send'), isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(repository.lastCallTo('send')?.body, 'review at four @room');
    });

    testWidgets('a conversation with one person offers nothing', (
      tester,
    ) async {
      await pump(tester, 'merged:anna');
      await tester.enterText(find.byType(TextField), '@');
      await tester.pump();
      expect(find.text('Everyone'), findsNothing);
    });
  });
}
