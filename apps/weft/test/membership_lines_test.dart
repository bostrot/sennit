/// Who joined, left, was added or removed: the quiet lines a group shows
/// between its messages, a burst folded into one, and none in a 1:1 chat.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/membership_lines.dart';
import 'package:weft/features/chat/unread_from.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/seeded_repository.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const anna = '@telegram_1:example.org';

  WeftMessage line(
    String eventId,
    MembershipChange change, {
    int minutesAgo = 10,
    String roomId = '!seeded:example.org',
  }) => WeftMessage(
    eventId: eventId,
    roomId: roomId,
    network: ChatNetwork.telegram,
    senderId: change.actorId ?? change.targetId,
    senderName: change.actorName ?? change.targetName,
    timestamp: DateTime(
      2026,
      8,
      18,
      14,
    ).subtract(Duration(minutes: minutesAgo)),
    kind: MessageKind.text,
    isOwn: false,
    isNetworkNotice: true,
    membershipChange: change,
  );

  MembershipChange added(String name) => MembershipChange(
    kind: MembershipChangeKind.added,
    targetId: '@telegram_$name:example.org',
    targetName: name,
    actorId: anna,
    actorName: 'Anna',
  );

  MembershipChange joined(String name) => MembershipChange(
    kind: MembershipChangeKind.joined,
    targetId: '@telegram_$name:example.org',
    targetName: name,
  );

  group('membershipLine', () {
    test('says who did what to whom', () {
      expect(membershipLine(en, added('Ben')), 'Anna added Ben');
      expect(membershipLine(en, joined('Ben')), 'Ben joined');
      expect(
        membershipLine(
          en,
          const MembershipChange(
            kind: MembershipChangeKind.renamed,
            targetId: '@b:example.org',
            targetName: 'Ben',
            newName: 'Benjamin',
          ),
        ),
        'Ben changed their name to Benjamin',
      );
    });

    test('a burst by one person names them; a mix just counts', () {
      expect(
        membershipBurstLine(en, [for (final n in 'BCDEF'.split('')) added(n)]),
        'Anna added 5 people',
      );
      expect(
        membershipBurstLine(en, [joined('B'), joined('C'), joined('D')]),
        '3 people joined',
      );
      expect(
        membershipBurstLine(en, [joined('B'), added('C'), joined('D')]),
        '3 changes to the group',
      );
    });
  });

  group('membershipLayout', () {
    test('folds three or more in a row into the newest', () {
      final message = seededMessage(eventId: r'$m', body: 'hi');
      // Newest first, as the timeline draws it.
      final layout = membershipLayout([
        message,
        line(r'$c', added('C'), minutesAgo: 1),
        line(r'$b', added('B'), minutesAgo: 2),
        line(r'$a', added('A'), minutesAgo: 3),
      ]);
      expect(layout.runs.keys, [1]);
      expect(layout.runs[1]!.changes.map((c) => c.targetName), ['A', 'B', 'C']);
      expect(layout.runs[1]!.oldestIndex, 3);
      expect(layout.hidden, {2, 3});
    });

    test('two in a row stay as two lines', () {
      expect(
        membershipLayout([
          line(r'$b', added('B'), minutesAgo: 1),
          line(r'$a', added('A'), minutesAgo: 2),
        ]).runs,
        isEmpty,
      );
    });
  });

  test('a membership line is not counted as unread', () {
    final from = seededMessage(eventId: r'$from', body: 'hi', minutesAgo: 30);
    final plan = unreadFromPlan([
      from,
      line(r'$j', joined('Ben'), minutesAgo: 5),
    ], from);
    expect(plan.count, 1);
  });

  group('in the conversation', () {
    late DemoChatRepository demo;

    setUp(() => demo = DemoChatRepository(uploadTick: Duration.zero));
    tearDown(() => demo.dispose());

    Future<void> pump(
      WidgetTester tester,
      List<WeftMessage> messages, {
      required bool isGroup,
    }) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(
              SeededChatRepository(demo, messages: messages, isGroup: isGroup),
            ),
            storesProvider.overrideWithValue(WeftStores.inMemory()),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: const ChatView(chatId: 'seeded:chat'),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final burst = [
      seededMessage(eventId: r'$hello', body: 'Welcome all', minutesAgo: 1),
      line(r'$a', added('Ben'), minutesAgo: 5),
      line(r'$b', added('Cleo'), minutesAgo: 4),
      line(r'$c', added('Dan'), minutesAgo: 3),
    ];

    testWidgets('a group folds a burst into one line that opens', (
      tester,
    ) async {
      await pump(tester, burst, isGroup: true);
      expect(find.text('Anna added 3 people'), findsOneWidget);
      expect(find.text('Anna added Ben'), findsNothing);

      await tester.tap(find.text('Anna added 3 people'));
      await tester.pumpAndSettle();
      expect(find.text('Anna added Ben'), findsOneWidget);
      expect(find.text('Anna added Dan'), findsOneWidget);
    });

    testWidgets('a single change is a plain line', (tester) async {
      await pump(tester, [
        seededMessage(eventId: r'$hello', body: 'Hi', minutesAgo: 1),
        line(r'$j', joined('Ben'), minutesAgo: 5),
      ], isGroup: true);
      expect(find.text('Ben joined'), findsOneWidget);
    });

    testWidgets('a one-to-one chat shows none of them', (tester) async {
      await pump(tester, burst, isGroup: false);
      expect(find.text('Welcome all'), findsOneWidget);
      expect(find.text('Anna added 3 people'), findsNothing);
      expect(find.textContaining('added'), findsNothing);
    });
  });
}
