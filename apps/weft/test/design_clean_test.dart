import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/clean_favourites.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/status/status_viewer.dart';
import 'package:weft/services/status/status_feed.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';
import 'support/recording_repository.dart';
import 'support/todo_fixtures.dart';

/// The demo's chats, changed by the test.
class _Chats extends RecordingChatRepository {
  _Chats(this.change, {this.networks}) : super(DemoChatRepository());

  final Chat Function(int index, Chat chat) change;
  final List<ChatNetwork>? networks;

  @override
  List<ChatNetwork> get availableNetworks =>
      networks ?? super.availableNetworks;

  @override
  Stream<List<Chat>> watchChats() => inner.watchChats().map(
    (chats) => [for (final (i, chat) in chats.indexed) change(i, chat)],
  );
}

StatusEntry _status(String who, {String? chatId}) => StatusEntry(
  key: who,
  chatId: chatId,
  senderName: who,
  senderIds: {who},
  messages: [
    WeftMessage(
      eventId: 'status-$who',
      roomId: '!status:example.org',
      network: ChatNetwork.whatsapp,
      senderId: who,
      senderName: who,
      timestamp: DateTime(2026, 8, 18, 12),
      kind: MessageKind.text,
      isOwn: false,
      body: 'Hello',
    ),
  ],
);

/// What the Clean design arranges anew: the favourites row, the filters as
/// tabs, and that none of it costs a feature. The chat's floating bar and
/// composer are in chat_shells_test.dart.
void main() {
  setUpAll(loadGoldenFonts);

  Future<void> inbox(
    WidgetTester tester,
    ChatRepository repository, {
    List<StatusEntry> statuses = const [],
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(
            inboxLayoutOf(WeftDesign.clean),
          ),
          statusFeedProvider.overrideWithValue(AsyncData(statuses)),
        ],
        child: const InboxShell(),
      ),
      size: const Size(390, 844),
      design: WeftDesign.clean,
      repository: repository,
      stores: stores,
      settle: false,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Finder favourite(String name) => find.descendant(
    of: find.byType(CleanFavourites),
    matching: find.text(name),
  );

  testWidgets('favourites are the pinned chats, then who has a status', (
    tester,
  ) async {
    await inbox(
      tester,
      _Chats((i, chat) => chat.copyWith(pinned: i < 2)),
      statuses: [_status('Ida')],
    );
    expect(favourite('Anna'), findsOneWidget);
    expect(favourite('Konrad'), findsOneWidget);
    expect(
      tester.getCenter(favourite('Konrad')).dx,
      lessThan(tester.getCenter(favourite('Ida')).dx),
    );
  });

  testWidgets('someone pinned with a status is there once, with both', (
    tester,
  ) async {
    await inbox(
      tester,
      _Chats((i, chat) => chat.copyWith(pinned: i == 0)),
      statuses: [_status('Anna Maven', chatId: 'merged:anna')],
    );
    expect(favourite('Anna'), findsOneWidget);
    await tester.longPress(favourite('Anna'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Peek'), findsOneWidget);
    expect(find.textContaining('Hide'), findsWidgets);
    await tester.tap(find.text('View status'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(StatusViewer), findsOneWidget);
  });

  testWidgets('without pins and statuses there is no gap', (tester) async {
    await inbox(tester, _Chats((_, chat) => chat.copyWith(pinned: false)));
    final row = tester.getSize(find.byType(CleanFavourites));
    expect(row.height, lessThanOrEqualTo(WeftSpace.md));
  });

  testWidgets('a favourite opens its chat, and holding it peeks', (
    tester,
  ) async {
    await inbox(tester, _Chats((i, chat) => chat.copyWith(pinned: i == 0)));
    final peek = find.byKey(const ValueKey('preview:merged:anna'));
    await tester.longPress(favourite('Anna'));
    await tester.pump(const Duration(seconds: 1));
    expect(peek, findsOneWidget);
    Navigator.of(
      tester.element(find.byType(InboxShell)),
    ).popUntil((route) => route.isFirst);
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(favourite('Anna'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(peek, findsNothing);
    expect(find.byType(ChatView), findsOneWidget);
  });

  testWidgets('one network needs no chips', (tester) async {
    await inbox(
      tester,
      _Chats(
        (_, chat) => chat.copyWith(sources: [chat.sources.first]),
        networks: [ChatNetwork.whatsapp],
      ),
    );
    expect(
      find.descendant(
        of: find.byType(InboxNetworkChips),
        matching: find.text('WhatsApp'),
      ),
      findsNothing,
    );
  });

  testWidgets('a filter tab filters, says it is chosen, and All clears it', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await inbox(tester, _Chats((_, chat) => chat.copyWith(unreadCount: 0)));
    expect(find.byType(ChatTile), findsWidgets);
    await tester.tap(find.text('Unread').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ChatTile), findsNothing);
    expect(find.textContaining('rail'), findsNothing);
    expect(
      tester.getSemantics(find.text('Unread').first),
      isSemantics(isSelected: true),
    );
    await tester.tap(find.text('All').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ChatTile), findsWidgets);
    semantics.dispose();
  });
}
