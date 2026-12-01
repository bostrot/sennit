import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/contact/group_members.dart';

import 'support/golden_harness.dart';

/// A group's info lists the people in it, and the header says how many.
void main() {
  const groupId = DemoChatRepository.kGroupChatId;

  Future<void> pumpInfo(WidgetTester tester) async {
    await pumpWeft(
      tester,
      const ContactProfileScreen(chatId: groupId),
      size: const Size(412, 1400),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the group info shows the members, the user first', (
    tester,
  ) async {
    await pumpInfo(tester);

    expect(find.text('Members (7)'), findsOneWidget);
    // A group is its people, not a list of networks to reach one person on.
    expect(find.text('On these networks'), findsNothing);
    expect(find.text('Jordan Lee (you)'), findsOneWidget);
    expect(find.text('Priya'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
    // Five inline, and the way to everyone.
    expect(find.byType(GroupMemberTile), findsNWidgets(5));
    expect(find.text('See all 7 members'), findsOneWidget);
  });

  testWidgets('the full list finds a member by any word of their name', (
    tester,
  ) async {
    await pumpInfo(tester);
    await tester.tap(find.text('See all 7 members'));
    await tester.pumpAndSettle();

    expect(find.byType(GroupMembersScreen), findsOneWidget);
    expect(find.byType(GroupMemberTile), findsNWidgets(7));

    await tester.enterText(
      find.byKey(const ValueKey('group-members-search')),
      'vog',
    );
    await tester.pump();
    expect(find.byType(GroupMemberTile), findsOneWidget);
    expect(find.text('Lena Vogel'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('group-members-search')),
      'nobody',
    );
    await tester.pump();
    expect(find.byType(GroupMemberTile), findsNothing);
    expect(find.text('No member matches “nobody”'), findsOneWidget);
  });

  testWidgets('tapping a member offers a direct chat with them', (
    tester,
  ) async {
    await pumpInfo(tester);
    await tester.tap(find.text('Marcus Chen'));
    await tester.pumpAndSettle();

    expect(find.text('Message Marcus Chen'), findsOneWidget);
  });

  testWidgets("the user's own row opens nothing", (tester) async {
    await pumpInfo(tester);
    await tester.tap(find.text('Jordan Lee (you)'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Message Jordan'), findsNothing);
  });

  testWidgets('the chat header says how many are in the group', (tester) async {
    await pumpWeft(
      tester,
      const ChatView(chatId: groupId),
      size: const Size(412, 900),
    );
    await tester.pumpAndSettle();

    expect(find.text('Matrix · 7 members'), findsOneWidget);
  });
}
