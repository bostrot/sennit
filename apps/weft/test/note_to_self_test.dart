import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart' show SharedPayload;
import 'package:weft/app/note_to_self_providers.dart';
import 'package:weft/features/chat/ai_reply_button.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/contact/block_flow.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/new_chat_sheet.dart';
import 'package:weft/features/share/share_target_sheet.dart';
import 'package:weft/services/now/now_forgotten.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';
import 'support/note_to_self_repository.dart';

void main() {
  const phone = Size(412, 1600);
  final row = find.byKey(const ValueKey('new-chat-note-to-self'));

  Future<NoteRepository> show(
    WidgetTester tester,
    Widget screen, {
    NoteRepository? repository,
  }) async {
    final it = repository ?? NoteRepository();
    await pumpWeft(tester, screen, size: phone, repository: it);
    return it;
  }

  group('New chat', () {
    testWidgets('offers it, and one tap opens it', (tester) async {
      final repository = await show(tester, const NewChatScreen());
      expect(row, findsOneWidget);
      // Once, not a second time among the people.
      expect(find.text('Note to self'), findsOneWidget);

      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(repository.opened, ['Note to self']);
      expect(find.byType(ChatView), findsOneWidget);
    });

    testWidgets('finds it by its name and by the own name', (tester) async {
      await show(tester, const NewChatScreen());
      for (final (typed, found) in const [
        ('note', true),
        ('robin', true),
        ('RSAMPLE', true),
        ('zzz', false),
      ]) {
        await tester.enterText(find.byType(TextField), typed);
        await tester.pumpAndSettle();
        expect(row, found ? findsOneWidget : findsNothing, reason: typed);
      }
    });

    testWidgets('says so when it cannot be opened, and can be tried again', (
      tester,
    ) async {
      final repository = NoteRepository()
        ..failure = StateError('no connection');
      await show(tester, const NewChatScreen(), repository: repository);
      await tester.tap(row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('could not be opened'), findsOneWidget);

      repository.failure = null;
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(repository.opened, hasLength(2));
      expect(find.byType(ChatView), findsOneWidget);
    });

    testWidgets('a second tap while it opens does nothing', (tester) async {
      final repository = NoteRepository()..wait = Completer<void>();
      await show(tester, const NewChatScreen(), repository: repository);
      await tester.tap(row);
      await tester.pump();
      await tester.tap(row);
      await tester.pump();
      expect(repository.opened, hasLength(1));
      repository.wait!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('the chat', () {
    testWidgets('has its name, and no call, ticks or AI reply', (tester) async {
      await show(
        tester,
        const ChatView(chatId: noteRoom),
        repository: NoteRepository(messages: [note(r'$1', 'Buy milk')]),
      );
      expect(find.text('Note to self'), findsOneWidget);
      expect(find.text('Only you'), findsOneWidget);
      expect(find.text('Buy milk'), findsOneWidget);
      expect(find.byIcon(Icons.call_rounded), findsNothing);
      expect(find.byIcon(Icons.merge_rounded), findsNothing);
      expect(find.byIcon(Icons.done_all_rounded), findsNothing);
      expect(find.byType(AiReplyButton), findsNothing);
    });

    testWidgets('another chat keeps its call and ticks', (tester) async {
      await show(
        tester,
        const ChatView(chatId: noteRoom),
        repository: NoteRepository(
          self: false,
          messages: [note(r'$1', 'Buy milk')],
        ),
      );
      expect(find.byIcon(Icons.call_rounded), findsOneWidget);
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
    });

    testWidgets('still marks a note that is on its way', (tester) async {
      await show(
        tester,
        const ChatView(chatId: noteRoom),
        repository: NoteRepository(
          messages: [note(r'$1', 'Buy milk', state: DeliveryState.sending)],
        ),
      );
      expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
    });

    testWidgets('its details leave out what is about somebody else', (
      tester,
    ) async {
      await show(tester, const ContactProfileScreen(chatId: noteRoom));
      expect(find.text('Note to self'), findsOneWidget);
      expect(find.text('Only you'), findsOneWidget);
      expect(find.text('Archive'), findsOneWidget);
      expect(find.byIcon(Icons.call_rounded), findsNothing);
      expect(find.byIcon(Icons.merge_rounded), findsNothing);
      expect(
        find.byKey(const ValueKey('contact-group-occasions')),
        findsNothing,
      );
      expect(chatCanBeBlocked(NoteRepository().chat), isFalse);
    });
  });

  testWidgets('is a target for sharing, by its name and picture', (
    tester,
  ) async {
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showShareTargetSheet(
            context,
            const SharedPayload(text: 'https://example.org'),
          ),
          child: const Text('Share'),
        ),
      ),
    );
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.text('Note to self'), findsOneWidget);
    expect(find.byIcon(Icons.sticky_note_2_rounded), findsOneWidget);
  });

  testWidgets('its picture is a note, not initials', (tester) async {
    await show(
      tester,
      const Center(
        child: WeftAvatar(label: 'Note', imageUrl: kNoteToSelfPicture),
      ),
    );
    expect(find.byIcon(Icons.sticky_note_2_rounded), findsOneWidget);
    expect(find.text('N'), findsNothing);
  });

  test('only it is renamed', () {
    final other = NoteRepository(self: false).chat;
    final named = nameNoteToSelf([NoteRepository().chat, other]);
    expect(named.first.title, 'Note to self');
    expect(named.last, same(other));
  });

  test('a question to oneself is no answer still missing', () {
    final now = DateTime(2026, 12, 23, 9);
    List<NowOwed> owed({required bool self}) => nowForgotten([
      NoteRepository(
        self: self,
        messages: [note(r'$1', 'Where did I put the key?')],
      ).chat,
    ], now: now);
    expect(owed(self: false), isNotEmpty);
    expect(owed(self: true), isEmpty);
  });
}
