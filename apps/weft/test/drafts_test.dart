import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/taken_out.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/services/notifications/kept_replies.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/background_process.dart';
import 'support/golden_harness.dart';
import 'support/load_repository.dart';

/// What happens to text typed into a conversation and not sent.
///
/// It stays with the conversation: leaving and coming back finds it in the
/// composer, and the inbox row says there is something unsent there. Sending
/// it is what takes it away.
void main() {
  late WeftStores stores;

  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  const first = '!load_1:example.org';
  const second = '!load_2:example.org';

  Future<StateNotifierLike> open(WidgetTester tester) async {
    await pumpWeft(
      tester,
      const InboxShell(),
      repository: LoadChatRepository(chatCount: 8),
      stores: stores,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    final selected = container.read(selectedChatProvider.notifier);
    return (select: selected.select, container: container);
  }

  Finder composer() => find.descendant(
    of: find.byType(ChatView),
    matching: find.byType(TextField),
  );

  String rowDraft(WidgetTester tester, String chatId) => tester
      .widgetList<ChatTile>(find.byType(ChatTile))
      .firstWhere((t) => t.chat.id == chatId)
      .draft
      .toString();

  testWidgets('a draft survives switching away and back', (tester) async {
    final app = await open(tester);
    app.select(first);
    await tester.pumpAndSettle();
    await tester.enterText(composer().last, 'see you at');
    await tester.pump();

    app.select(second);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(composer().last).controller!.text,
      isEmpty,
      reason: 'the next conversation does not inherit the text',
    );
    expect(rowDraft(tester, first), 'see you at');
    expect(stores.settings.getString('draft.$first'), 'see you at');

    app.select(first);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(composer().last).controller!.text,
      'see you at',
    );
  });

  testWidgets('a reply from a notification that was not sent comes into the '
      'open chat, and typing there does not lose it', (tester) async {
    final app = await open(tester);
    app.select(first);
    await tester.pumpAndSettle();
    await tester.enterText(composer().last, 'half a thought');
    // In the background: another isolate gives it up.
    final kept = KeptReplies(stores.settings);
    final id = KeptReplies.newId();
    kept
      ..keep(
        NotificationActivation(
          payload: replyTo(first, 'on my way').payload,
          sendId: id,
        ),
        'on my way',
      )
      ..giveUp(id);
    await tester.pump(const Duration(seconds: 2));
    expect(stores.settings.getString('draft.$first'), 'half a thought');
    expect(kept.all, hasLength(1));

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(seconds: 2));
    const both = 'half a thought\non my way';
    expect(tester.widget<TextField>(composer().last).controller!.text, both);
    expect(stores.settings.getString('draft.$first'), both);
    expect(kept.all, isEmpty);
  });

  testWidgets('a reply that was not sent shows in the inbox and in its chat', (
    tester,
  ) async {
    final kept = KeptReplies(stores.settings);
    final id = KeptReplies.newId();
    kept
      ..keep(
        NotificationActivation(
          payload: replyTo(first, 'on my way').payload,
          sendId: id,
        ),
        'on my way',
      )
      ..giveUp(id);
    final app = await open(tester);
    await tester.pumpAndSettle();
    expect(rowDraft(tester, first), 'on my way');
    app.select(first);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(composer().last).controller!.text,
      'on my way',
    );
  });

  testWidgets('a draft is saved while typing, before the chat is left', (
    tester,
  ) async {
    final app = await open(tester);
    app.select(first);
    await tester.pumpAndSettle();
    await tester.enterText(composer().last, 'half a thought');
    await tester.pump(const Duration(seconds: 2));
    expect(stores.settings.getString('draft.$first'), 'half a thought');
  });

  testWidgets('clearing the composer removes the draft', (tester) async {
    stores.settings.setString('draft.$first', 'old words');
    final app = await open(tester);
    expect(
      app.container.read(draftsProvider),
      containsPair(first, 'old words'),
    );
    app.select(first);
    await tester.pumpAndSettle();
    await tester.enterText(composer().last, '');
    app.select(second);
    await tester.pumpAndSettle();
    expect(stores.settings.getString('draft.$first'), isNull);
    expect(app.container.read(draftsProvider), isNot(contains(first)));
  });

  testWidgets('a draft goes on with the contact whose merge has ended', (
    tester,
  ) async {
    const mergedId = 'merged:contact_1';
    final repository = _ComesApart();
    await pumpWeft(
      tester,
      const InboxShell(),
      repository: repository,
      stores: stores,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    // Opened by the chat that will be taken out.
    container.read(selectedChatProvider.notifier).select(second);
    await tester.pumpAndSettle();
    await tester.enterText(composer().last, 'see you at');
    await tester.pump(const Duration(seconds: 2));
    expect(stores.settings.getString('draft.$mergedId'), 'see you at');

    container.read(takenOutProvider).addRooms([second]);
    repository.comeApart();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(stores.settings.getString('draft.$first'), 'see you at');
    expect(stores.settings.getString('draft.$second'), isNull);
    // What is typed from here on is for the chat on screen.
    await tester.enterText(composer().last, 'who is this?');
    await tester.pump(const Duration(seconds: 2));
    expect(stores.settings.getString('draft.$first'), 'see you at');
    expect(stores.settings.getString('draft.$second'), 'who is this?');
    expect(stores.settings.getString('draft.$mergedId'), isNull);
  });
}

typedef StateNotifierLike = ({
  void Function(String) select,
  ProviderContainer container,
});

/// Two chats of one contact, until [comeApart].
class _ComesApart extends LoadChatRepository {
  _ComesApart() : super(chatCount: 8);

  final _changes = StreamController<List<Chat>>.broadcast();
  bool _apart = false;

  List<Chat> get _now {
    final all = [
      for (final id in [
        LoadChatRepository.groupChatId,
        for (var i = 1; i < 8; i++) '!load_$i:example.org',
      ])
        super.chatForRoom(id)!,
    ];
    if (_apart) return all;
    final (a, b) = (all[1], all[2]);
    return [
      Chat(
        id: 'merged:contact_1',
        title: a.title,
        sources: [...a.sources, ...b.sources],
        lastMessage: a.lastMessage,
      ),
      all[0],
      ...all.skip(3),
    ];
  }

  @override
  Stream<List<Chat>> watchChats() async* {
    yield _now;
    yield* _changes.stream;
  }

  /// The contact goes on in its first chat, and is still found by its old id.
  @override
  Chat? chatForRoom(String id) =>
      _now.where((c) => c.id == id || c.roomIds.contains(id)).firstOrNull ??
      (id == 'merged:contact_1' ? _now[1] : null);

  @override
  Future<MergedTimeline> timelineFor(String chatId) =>
      super.timelineFor(chatForRoom(chatId)!.roomIds.first);

  void comeApart() {
    _apart = true;
    _changes.add(_now);
  }
}
