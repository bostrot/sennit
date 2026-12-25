import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/reaction_bar.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/contact/group_members.dart';
import 'package:weft/features/contact/shared_media.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/bridged_group.dart';
import 'support/golden_harness.dart';

/// What a merged contact looks like inside a group, and that a tap on them
/// anywhere opens the contact they are.
void main() {
  late BridgedGroup account;
  late MatrixChatRepository repository;

  /// Mara, merged from a Matrix and a WhatsApp account, in the group with
  /// their Matrix account and, with [twice], a second Signal one.
  Future<void> open(WidgetTester tester, {bool twice = false}) async {
    await tester.runAsync(() async {
      account = await BridgedGroup.open();
      account
        ..direct(maraMatrixRoom, maraMatrix, null)
        ..direct(maraWhatsAppRoom, maraWhatsApp, 'Mara S. (WA)')
        ..direct(maraSignalRoom, maraSignal, 'M. (Signal)')
        ..direct(
          '!dm-signal-2:example.org',
          maraSecondSignal,
          'Mara 2 (Signal)',
        );
      final room = account.group({
        if (twice) ...{
          maraSignal: 'M. (Signal)',
          maraSecondSignal: 'Mara 2 (Signal)',
        } else
          maraMatrix: 'marasample',
        jule: 'Jule (Signal)',
      });
      final mara = twice ? maraSignal : maraMatrix;
      await account.say(room, r'$one', mara, 'Who brings the ladder?');
      await account.say(
        room,
        r'$two',
        jule,
        'Ask marasample',
        html: 'Ask ${mentionOf(mara, 'marasample')}',
      );
      await account.react(room, r'$like', mara, r'$two');
      repository = await account.repository();
      for (final id in [maraWhatsApp, maraSignal, maraSecondSignal]) {
        await repository.mergeHandles(maraMatrix, id);
      }
      repository.debugRebuild();
    });
    addTearDown(() => tester.runAsync(repository.dispose));
  }

  /// The database answers outside the test's own clock, and later on a busy
  /// machine: [until] is waited for up to ten seconds.
  Future<void> breathe(WidgetTester tester, {Finder? until}) async {
    for (
      var i = 0;
      i < 12 || (i < 1000 && until != null && until.evaluate().isEmpty);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// A contact page reads its shared media from the database. A test that
  /// ends during that read leaves the database's lock timer behind and fails.
  Future<void> mediaRead(WidgetTester tester) async {
    final page = find.byType(ContactProfileScreen).last;
    final media = sharedContentProvider(screenAt(page).chatId);
    final container = ProviderScope.containerOf(tester.element(page));
    final open = container.listen(media, (_, _) {});
    for (var i = 0; i < 1000 && open.read().isLoading; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(open.read().isLoading, isFalse);
    open.close();
  }

  Future<void> show(WidgetTester tester, Widget screen) async {
    await pumpWeft(
      tester,
      screen,
      size: const Size(412, 1200),
      repository: repository,
      settle: false,
    );
    await breathe(
      tester,
      until: find.textContaining('Mara S.', findRichText: true),
    );
  }

  Finder contactPage() {
    final id = repository.chatForRoom(maraMatrixRoom)!.id;
    return find.byWidgetPredicate(
      (w) => w is ContactProfileScreen && w.chatId == id,
    );
  }

  Future<void> expectContactPage(WidgetTester tester) async {
    expect(
      screenAt(find.byType(ContactProfileScreen).last).chatId,
      repository.chatForRoom(maraMatrixRoom)!.id,
    );
    await mediaRead(tester);
  }

  testWidgets('the member list shows the contact and opens them', (
    tester,
  ) async {
    await open(tester);
    await show(tester, const ContactProfileScreen(chatId: groupRoom));

    expect(find.text('Members (3)'), findsOneWidget);
    expect(find.text('marasample'), findsNothing);
    await tester.tap(find.text('Mara S.'));
    await breathe(tester, until: contactPage());
    await expectContactPage(tester);
  });

  testWidgets('two of their accounts are one row that says so', (tester) async {
    await open(tester, twice: true);
    await show(tester, const ContactProfileScreen(chatId: groupRoom));

    // Four on the network, in three rows.
    expect(find.text('Members (4)'), findsOneWidget);
    expect(find.byType(GroupMemberTile), findsNWidgets(3));
    expect(find.textContaining('2 accounts'), findsOneWidget);
    await mediaRead(tester);
  });

  testWidgets('a sender opens the contact', (tester) async {
    await open(tester);
    await show(tester, const ChatView(chatId: groupRoom));

    expect(find.text('marasample'), findsNothing);
    await tester.tap(find.text('Mara S.').first);
    await breathe(tester, until: contactPage());
    await expectContactPage(tester);
  });

  testWidgets('somebody who is no merged contact opens nothing', (
    tester,
  ) async {
    await open(tester);
    await show(tester, const ChatView(chatId: groupRoom));
    await tester.tap(find.text('Jule').first);
    await breathe(tester);
    expect(find.byType(ContactProfileScreen), findsNothing);
  });

  testWidgets('a mention opens the contact', (tester) async {
    await open(tester);
    await show(tester, const ChatView(chatId: groupRoom));
    await tester.tap(
      find.descendant(
        of: find.byType(RichTextView),
        matching: find.textContaining('Mara S.', findRichText: false),
      ),
    );
    await breathe(tester, until: contactPage());
    await expectContactPage(tester);
  });

  testWidgets('a reaction opens the contact', (tester) async {
    await open(tester);
    await show(tester, const ChatView(chatId: groupRoom));

    await tester.longPress(
      find.descendant(of: find.byType(ReactionBar), matching: find.text('👍')),
    );
    await breathe(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Mara S.'));
    await breathe(tester, until: contactPage());
    await expectContactPage(tester);
  });

  testWidgets('text that leaves the app keeps the name the sender wrote', (
    tester,
  ) async {
    await open(tester);
    late WeftMessage message;
    await tester.runAsync(() async {
      final timeline = await repository.timelineFor(groupRoom);
      var view = timeline.view();
      while (timeline.hasMoreHistory && view.messages.length < 2) {
        view = await timeline.loadMoreUntilVisibleGrowth();
      }
      message = view.messages.firstWhere((m) => m.eventId == r'$two');
    });
    expect(messageDocument(message).plainText, 'Ask Mara S.');
    expect(sentDocument(message).plainText, 'Ask marasample');
  });
}

ContactProfileScreen screenAt(Finder finder) =>
    finder.evaluate().single.widget as ContactProfileScreen;
