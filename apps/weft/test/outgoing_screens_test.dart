import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/mcp_service.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/outgoing_requests.dart';
import 'package:weft/app/outgoing_tools_providers.dart';
import 'package:weft/app/outgoing_waiting_entry.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/schedule/scheduled_screen.dart';
import 'package:weft/features/settings/mcp_screen.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';

import 'support/companion_tools_fixtures.dart';
import 'support/golden_harness.dart';

/// What the user sees of messages that wait: the cards of programs, the list
/// of scheduled messages, and where they say how much is asked.
void main() {
  late ToolsRepository repository;
  late WeftStores stores;
  late ProviderContainer container;

  setUp(() {
    repository = ToolsRepository([
      toolsChat('!anna', 'Anna Berg'),
      toolsChat('!ben', 'Ben Holt', network: ChatNetwork.signal),
    ]);
    stores = toolsStores(const CompanionToolSettings());
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await pumpWeft(
      tester,
      screen,
      size: const Size(520, 1400),
      stores: stores,
      repository: repository,
    );
    container = ProviderScope.containerOf(
      tester.element(find.byWidget(screen)),
      listen: false,
    );
    // The inbox behind it, in the app.
    final chats = container.listen(chatsProvider, (_, _) {});
    addTearDown(chats.close);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder keyed(String prefix) => find.byWidgetPredicate(
    (w) => switch (w.key) {
      ValueKey(value: final String key) => key.startsWith(prefix),
      _ => false,
    },
  );

  /// A program asks for a message to the list, tomorrow at nine.
  Future<void> ask(WidgetTester tester) async {
    container
        .read(broadcastListStoreProvider)
        .save(
          BroadcastList(
            id: 'l1',
            name: 'Choir',
            members: [
              for (final chat in repository.chats) BroadcastMember.ofChat(chat),
            ],
            updatedAt: toolsNow,
          ),
        );
    final service = container.read(mcpServiceProvider);
    final key = service.createKey(label: 'Desk', scopes: {McpScope.send});
    await service.registry.call('schedule_message', const {
      'broadcast_list': 'Choir',
      'body': 'Rehearsal at eight, {name}',
      'day': 'tomorrow',
      'time': '09:00',
    }, key: key.record);
    await tester.pumpAndSettle();
  }

  testWidgets('a card says who, what, when and what the app cannot do', (
    tester,
  ) async {
    await withClock(Clock.fixed(toolsNow), () async {
      await pump(tester, const ScheduledScreen());
      await ask(tester);
      for (final text in [
        'Waiting for your OK',
        'Message to the list “Choir”',
        'Asked for by “Desk” over the MCP server',
        '2 people, each gets their own message:',
        'Rehearsal at eight, {name}',
        'Exactly these people get it, even if you change the list before then.',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.textContaining('Anna Berg'), findsOneWidget);
      expect(find.textContaining('Ben Holt'), findsOneWidget);
      expect(find.textContaining('has to be open'), findsOneWidget);
      expect(find.textContaining('UTC'), findsOneWidget);
      expect(find.textContaining('9:00'), findsOneWidget);

      await tap(tester, keyed('companion-card-send-'));
      expect(find.text('Waiting for your OK'), findsNothing);
      expect(container.read(messageSchedulerProvider), hasLength(1));
      expect(find.text('Choir · 2 people'), findsOneWidget);
    });
  });

  testWidgets('refused by a tap, it is gone and nothing is scheduled', (
    tester,
  ) async {
    await withClock(Clock.fixed(toolsNow), () async {
      await pump(tester, const ScheduledScreen());
      await ask(tester);
      await tap(tester, keyed('companion-card-cancel-'));
      expect(find.text('Waiting for your OK'), findsNothing);
      expect(container.read(messageSchedulerProvider), isEmpty);
      expect(
        container.read(outgoingRequestsProvider).single.card.status,
        CompanionCardStatus.cancelled,
      );
    });
  });

  testWidgets('the inbox points to what waits, and only then', (tester) async {
    await withClock(Clock.fixed(toolsNow), () async {
      await pump(tester, const Scaffold(body: OutgoingWaitingEntry()));
      expect(keyed('outgoing-waiting-entry'), findsNothing);
      await ask(tester);
      expect(find.text('1 request from a connected program'), findsOneWidget);
      final id = container.read(waitingRequestsProvider).single.id;
      container.read(programOutboxProvider).cancel(id);
      await tester.pumpAndSettle();
      expect(keyed('outgoing-waiting-entry'), findsNothing);
    });
  });

  testWidgets('one that did not reach everybody says so, and Send again '
      'sends the rest', (tester) async {
    await withClock(Clock.fixed(toolsNow), () async {
      await pump(tester, const ScheduledScreen());
      container
          .read(messageSchedulerProvider.notifier)
          .schedule(
            ScheduledMessage.toMany(
              [for (final chat in repository.chats) OutgoingPerson.of(chat)!],
              id: 'm1',
              listName: 'Choir',
              body: 'Hello',
              dueAt: toolsNow,
            ),
          );
      repository.refuses = {'!ben'};
      // There is a pause between two people.
      unawaited(container.read(messageSchedulerProvider.notifier).tick());
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      expect(find.text('Not sent. Send it again or delete it.'), findsOne);
      expect(find.text('1 of 2 sent'), findsOneWidget);

      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('People').last);
      expect(find.text('Anna Berg'), findsOneWidget);
      await tap(tester, find.text('Done'));

      repository.refuses = {};
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Send again'));
      expect(repository.sent.map((s) => s.chat), ['!anna', '!ben']);
      expect(container.read(messageSchedulerProvider), isEmpty);
    });
  });

  testWidgets('the MCP page says how much is asked, and changes it', (
    tester,
  ) async {
    await pump(tester, const McpScreen());
    final service = container.read(mcpServiceProvider)
      ..createKey(label: 'Desk', scopes: {McpScope.send});
    // As it was stored before there was a mode for it.
    stores.settings.setJson('mcp.api_keys', {
      'keys': [
        for (final key in service.loadKeys()) key.toJson()..remove('asks'),
      ],
    });
    expect(service.loadKeys().single.asks, isFalse);
    expect(find.textContaining('Ask every time. Holds for'), findsOneWidget);

    await tap(tester, find.byKey(const ValueKey('mcp-ask-mode')));
    await tap(tester, find.byKey(const ValueKey('companion-mode-ask_actions')));
    expect(
      readCompanionToolSettings(stores.settings).mode,
      CompanionToolMode.askActions,
    );
    expect(service.loadKeys().single.asks, isTrue);
  });
}
