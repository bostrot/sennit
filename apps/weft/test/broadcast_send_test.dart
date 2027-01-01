import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/features/broadcast/broadcast_lists_screen.dart';
import 'package:weft/features/share/share_target_sheet.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/share_fixtures.dart';

/// "Message several chats" with saved lists: picking a list, `{name}`, the
/// progress and retry, "Save as list", and the record afterwards.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<Chat> chats() => [
    shareChat(
      id: 'a',
      title: 'Ada Lovelace',
      lastMessageAt: shareAgo(const Duration(minutes: 5)),
    ),
    shareChat(
      id: 'g',
      title: 'Grace Hopper',
      lastMessageAt: shareAgo(const Duration(minutes: 10)),
    ),
    // Ada's other network, merged on this device into one thread.
    Chat(
      id: 'k',
      title: 'Katherine Johnson',
      sources: const [
        ChatSource(roomId: 'k/whatsapp', network: ChatNetwork.whatsapp),
        ChatSource(roomId: 'k/signal', network: ChatNetwork.signal),
      ],
    ),
  ];

  Future<(_Repository, WeftStores)> pump(
    WidgetTester tester, {
    List<BroadcastList> lists = const [],
    BroadcastList? open,
    List<Chat>? chatList,
  }) async {
    final repository = _Repository();
    final stores = WeftStores.inMemory();
    for (final list in lists) {
      stores.settings.setString(
        WeftSettings.broadcastListPrefix + list.id,
        list.encode(),
      );
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsProvider.overrideWith(
            (ref) => Stream.value(chatList ?? chats()),
          ),
          chatRepositoryProvider.overrideWithValue(repository),
          storesProvider.overrideWithValue(stores),
          broadcastPauseProvider.overrideWithValue((_) async {}),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showSendToManySheet(context, list: open),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return (repository, stores);
  }

  final family = BroadcastList(
    id: 'fam',
    name: 'Family',
    emoji: '🏡',
    members: const [
      BroadcastMember(name: 'Ada', rooms: ['a/matrix']),
      // Added on the WhatsApp leg, to be reached on Signal.
      BroadcastMember(
        name: 'Kathy',
        rooms: ['k/whatsapp'],
        network: ChatNetwork.signal,
      ),
    ],
    updatedAt: DateTime.utc(2026, 11, 30),
  );

  Future<void> write(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump();
  }

  testWidgets('a list ticks its people and each gets their own name', (
    tester,
  ) async {
    await withClock(Clock.fixed(shareNow), () async {
      final (repository, stores) = await pump(tester, lists: [family]);

      await tester.tap(find.widgetWithText(ActionChip, 'Family'));
      await tester.pumpAndSettle();
      expect(find.text('2 chats selected'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();

      await write(tester, 'Hi {name}, dinner at eight?');
      expect(find.text('Preview'), findsOneWidget);
      expect(find.text('Hi Ada, dinner at eight?'), findsOneWidget);
      expect(find.text('Hi Katherine, dinner at eight?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Send to 2 chats'));
      await tester.pumpAndSettle();

      expect(repository.sent, [
        'a/matrix: Hi Ada, dinner at eight?',
        'k/signal: Hi Katherine, dinner at eight?',
      ]);
      expect(find.text('Sent to 2 chats'), findsOneWidget);
      expect(find.text('Sent'), findsNWidgets(2));

      final record = readBroadcastRecords(stores.settings).single;
      expect(record.listName, 'Family');
      expect(record.text, 'Hi {name}, dinner at eight?');
      expect(record.deliveries.map((d) => d.room), ['a/matrix', 'k/whatsapp']);
      expect(record.delivered, 2);
    });
  });

  testWidgets('somebody whose chat is yet to be picked gets nothing', (
    tester,
  ) async {
    await withClock(Clock.fixed(shareNow), () async {
      final open = family.copyWith(
        members: const [
          BroadcastMember(name: 'Ada', rooms: ['a/matrix']),
          BroadcastMember(
            name: 'Somebody',
            rooms: ['a/matrix', 'k/whatsapp'],
            undecided: true,
          ),
          // Of whose chats one is not on this device.
          BroadcastMember(
            name: 'Somebody else',
            rooms: ['gone', 'k/whatsapp'],
            undecided: true,
          ),
        ],
      );
      await pump(tester, lists: [open]);
      await tester.tap(find.widgetWithText(ActionChip, 'Family'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('2 people are left out until you pick the right chats'),
        findsOneWidget,
      );
      expect(find.text('1 chat selected'), findsOneWidget);
      await tester.pumpAndSettle();
    });
  });

  testWidgets('opened from a list, its people are already ticked', (
    tester,
  ) async {
    await withClock(Clock.fixed(shareNow), () async {
      await pump(tester, lists: [family], open: family);
      expect(find.text('2 chats selected'), findsOneWidget);
    });
  });

  testWidgets('sent later, it goes to the scheduled messages, for the people '
      'shown', (tester) async {
    await withClock(Clock.fixed(shareNow), () async {
      final (repository, stores) = await pump(
        tester,
        lists: [family],
        open: family,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
      final later = find.byKey(const ValueKey('broadcast-send-later'));
      expect(tester.widget<OutlinedButton>(later).onPressed, isNull);

      await write(tester, 'Hi {name}');
      await tester.ensureVisible(later);
      await tester.pumpAndSettle();
      await tester.tap(later);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(repository.sent, isEmpty);
      expect(readBroadcastRecords(stores.settings), isEmpty);
      final pending = stores.settings.getJson(kScheduleOutboxKey)!['pending'];
      final message = ScheduledMessage.fromJson((pending! as List).single)!;
      expect(message.chatTitle, 'Family');
      expect(message.body, 'Hi {name}');
      expect(message.dueAt.day, 15);
      expect(message.people.map((p) => p.roomId), ['a/matrix', 'k/signal']);
    });
  });

  testWidgets('a failed copy is retried from the progress', (tester) async {
    await withClock(Clock.fixed(shareNow), () async {
      final (repository, stores) = await pump(tester);
      repository.failing.add('g');

      await tester.tap(find.text('Ada Lovelace'));
      await tester.tap(find.text('Grace Hopper'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
      await write(tester, 'Hello');
      await tester.tap(find.widgetWithText(FilledButton, 'Send to 2 chats'));
      await tester.pumpAndSettle();

      expect(find.text('Sent to 1 of 2 chats'), findsOneWidget);
      expect(find.textContaining('Not sent'), findsOneWidget);
      expect(readBroadcastRecords(stores.settings).single.delivered, 1);

      repository.failing.clear();
      await tester.tap(find.byTooltip('Send to Grace Hopper again'));
      await tester.pumpAndSettle();

      expect(repository.sent, ['a/matrix: Hello', 'g/matrix: Hello']);
      expect(find.text('Sent to 2 chats'), findsOneWidget);
      // The record follows the retry rather than adding a second one.
      final record = readBroadcastRecords(stores.settings).single;
      expect(record.listName, isNull);
      expect(record.delivered, 2);
    });
  });

  testWidgets('ticked chats are saved as a list', (tester) async {
    await withClock(Clock.fixed(shareNow), () async {
      final (_, stores) = await pump(tester);

      await tester.tap(find.text('Ada Lovelace'));
      await tester.tap(find.text('Grace Hopper'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save as list'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'Pioneers');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pumpAndSettle();

      final list = readBroadcastLists(stores.settings).single;
      expect(list.name, 'Pioneers');
      expect(list.members.map((m) => m.rooms.single), ['a/matrix', 'g/matrix']);
      // Back on the sheet, still ticked.
      expect(find.text('2 chats selected'), findsOneWidget);
    });
  });

  testWidgets('a long list is warned about', (tester) async {
    await withClock(Clock.fixed(shareNow), () async {
      final many = [
        for (var i = 0; i < 21; i++)
          shareChat(
            id: 'p$i',
            title: 'Person $i',
            lastMessageAt: shareAgo(Duration(minutes: i + 1)),
          ),
      ];
      final everyone = BroadcastList(
        id: 'all',
        name: 'Everyone',
        members: [for (final c in many) BroadcastMember.ofChat(c)],
        updatedAt: DateTime.utc(2026),
      );
      await pump(tester, lists: [everyone], open: everyone, chatList: many);
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.textContaining('21 people: Sennit leaves'), findsOneWidget);
    });
  });

  testWidgets('the lists screen shows lists and where a message went', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings
      ..setString('${WeftSettings.broadcastListPrefix}fam', family.encode())
      ..setString(
        '${WeftSettings.broadcastSentPrefix}r1',
        BroadcastRecord(
          id: 'r1',
          listName: 'Family',
          text: 'Hi {name}',
          sentAt: DateTime(2026, 11, 30, 18),
          deliveries: const [
            BroadcastDelivery(name: 'Ada', room: 'a/matrix', sent: true),
            BroadcastDelivery(name: 'Kathy', room: 'k/whatsapp', sent: false),
          ],
        ).encode(),
      );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatsProvider.overrideWith((ref) => Stream.value(chats())),
          storesProvider.overrideWithValue(stores),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const BroadcastListsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Family'), findsOneWidget);
    expect(find.text('2 people'), findsOneWidget);
    expect(find.text('Sent to Family'), findsOneWidget);

    await tester.tap(find.text('Sent to Family'));
    await tester.pumpAndSettle();
    // Named as the chat is called today, with whether it arrived.
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Katherine Johnson'), findsOneWidget);
    expect(find.text('Not sent'), findsOneWidget);
  });
}

class _Repository implements ChatRepository {
  final List<String> sent = [];
  final Set<String> failing = {};

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async {
    if (failing.contains(chatId)) throw StateError('no route to $chatId');
    sent.add('$chatId/${via?.id ?? 'default'}: $body');
  }

  @override
  Future<void> sendAttachment(
    String chatId,
    AttachmentSource source, {
    ChatNetwork? via,
    bool isVoiceNote = false,
    int? durationMs,
    String? caption,
  }) async {
    if (failing.contains(chatId)) throw StateError('no route to $chatId');
    sent.add('$chatId/${via?.id ?? 'default'}: file ${source.basename}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
