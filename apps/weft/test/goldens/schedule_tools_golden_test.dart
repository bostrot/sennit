import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/outgoing_requests.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/schedule/scheduled_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../support/companion_tools_fixtures.dart';
import '../support/golden_harness.dart';

/// Goldens for messages scheduled with the tools: the card for one person,
/// the card for a broadcast list, and the list. Everybody is invented.
void main() {
  setUpAll(loadGoldenFonts);

  final now = toolsNow;
  // Nine o'clock wherever this runs.
  final due = DateTime(2026, 12, 19, 9);
  final chats = [
    toolsChat('!mia', 'Mia Lindgren'),
    toolsChat('!oskar', 'Oskar Falk', network: ChatNetwork.signal),
    toolsChat('!lena', 'Lena Brandt', network: ChatNetwork.telegram),
    toolsChat('!jon', 'Jon Ahlberg'),
  ];
  final people = [for (final chat in chats) OutgoingPerson.of(chat)!];

  CompanionMessage said(int minute, String text, {bool ai = false}) =>
      CompanionMessage(
        id: 'm$minute',
        fromCompanion: ai,
        text: text,
        at: now.add(Duration(minutes: minute)),
      );

  WeftStores chatStores(CompanionSendCard card, String text, String ask) {
    final conversation = [
      said(-4, ask),
      CompanionMessage(
        id: 'm-3',
        fromCompanion: true,
        text: text,
        at: now.subtract(const Duration(minutes: 3)),
        kind: CompanionMessageKind.sendCard,
        card: card,
      ),
      said(-2, 'It is ready. Tap Schedule if it is right.', ai: true),
    ];
    return toolsStores(const CompanionToolSettings(read: true, write: true))
      ..settings.setJson(
        kCompanionSettingsKey,
        const CompanionSettings(name: 'Robin').toJson(),
      )
      ..settings.setJson(kCompanionConversationKey, {
        'messages': [for (final m in conversation) m.toJson()],
      })
      ..settings.setJson(kCompanionOpenCardsKey, {
        'ids': ['m-3'],
      })
      ..settings.setInt(
        kCompanionReadKey,
        now.add(const Duration(days: 1)).millisecondsSinceEpoch,
      );
  }

  for (final (mode, suffix) in const [
    (WeftThemeMode.dark, 'dark'),
    (WeftThemeMode.light, 'light'),
  ]) {
    Future<void> shot(
      WidgetTester tester,
      String name,
      Widget screen,
      WeftStores stores,
      Size size,
    ) => withClock(Clock.fixed(now), () async {
      await pumpWeft(
        tester,
        screen,
        size: size,
        mode: mode,
        stores: stores,
        repository: ToolsRepository(chats),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('schedule_tools_${name}_$suffix.png'),
      );
    });

    testWidgets('a card for one person, $suffix', (tester) async {
      await shot(
        tester,
        'person',
        const CompanionChatScreen(),
        chatStores(
          CompanionSendCard.to(
            people.first,
            action: CompanionCardAction.schedule,
            dueAt: due,
          ),
          'Good morning Mia, good luck with your exam today!',
          'Wish Mia good luck for her exam tomorrow at 9.',
        ),
        const Size(480, 800),
      );
    });

    testWidgets('a card for a broadcast list, $suffix', (tester) async {
      await shot(
        tester,
        'list',
        const CompanionChatScreen(),
        chatStores(
          CompanionSendCard.toMany(
            people,
            title: 'Choir',
            leftOut: 1,
            action: CompanionCardAction.schedule,
            dueAt: due,
          ).copyWith(overLimit: true),
          'Hi {name}, rehearsal starts at eight tonight. See you there!',
          'Remind everyone on the Choir list tomorrow at 9 about the '
              'rehearsal.',
        ),
        const Size(480, 1000),
      );
    });

    testWidgets('the scheduled messages, $suffix', (tester) async {
      final stores = toolsStores(const CompanionToolSettings());
      final messages = [
        ScheduledMessage.to(
          people.first,
          id: 'a',
          body: 'Good morning Mia, good luck with your exam today!',
          dueAt: due,
        ),
        ScheduledMessage.toMany(
          people,
          id: 'b',
          listName: 'Choir',
          body: 'Hi {name}, rehearsal starts at eight tonight.',
          dueAt: due.add(const Duration(days: 1)),
        ),
        ScheduledMessage.to(
          people[1],
          id: 'c',
          body: 'Can you bring the ladder?',
          dueAt: now.subtract(const Duration(hours: 1)),
        ).settled(people[1].key, sent: false),
      ];
      stores.settings
        ..setJson(kScheduleOutboxKey, {
          'pending': [for (final m in messages) m.toJson()],
        })
        ..setJson(kOutgoingRequestsKey, {
          'requests': [
            {
              'id': 'r1',
              'text': 'The meeting moves to Monday at ten.',
              'at': now.millisecondsSinceEpoch,
              'card': CompanionSendCard.to(
                people[2],
                action: CompanionCardAction.schedule,
                dueAt: due,
                client: 'Desk assistant',
                clientId: 'k1',
              ).toJson(),
            },
          ],
        });
      await shot(
        tester,
        'scheduled',
        const ScheduledScreen(),
        stores,
        const Size(480, 900),
      );
    });
  }
}
