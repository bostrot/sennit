import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/first_sync.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft/app/localisation.dart';

import 'support/recording_repository.dart';

/// Wraps the demo repository but reports every chat as having no reachable
/// rooms, standing in for a room the account has since left.
class _NoRoomsRepository implements ChatRepository {
  @override
  Future<void> retryFailedSend(String roomId, String eventId) async {}

  @override
  Future<void> discardFailedSend(String roomId, String eventId) async {}

  @override
  Future<void> forgetLocally(String roomId, String eventId) async {}

  @override
  Future<void> markUnread(String chatId) async {}

  @override
  Future<void> markUnreadFrom(
    String chatId,
    String roomId,
    String eventId, {
    String? before,
    int count = 1,
  }) async {}

  @override
  Future<String?> createDirectChat(String matrixUserId) async => null;

  @override
  Future<String?> createGroupChat(
    String name,
    List<String> inviteMatrixIds,
  ) async => null;

  @override
  Future<bool> startBridgeChat(ChatNetwork network, String identifier) async =>
      false;

  @override
  List<String> typingIn(String chatId) => const [];

  @override
  Future<void> setTyping(String chatId, {required bool typing}) async {}

  @override
  ({bool online, DateTime? lastActiveAt})? presenceFor(String chatId) => null;

  @override
  Future<void> editCalendarInvite(
    String roomId,
    String inviteEventId, {
    required String title,
    required DateTime start,
    DateTime? end,
    bool cancelled = false,
    String? bridgedText,
  }) async {}

  @override
  List<({String roomId, String userId, String eventId, DateTime at})>
  peerReadUpTo(String chatId) => const [];

  @override
  List<({String roomId, String eventId, DateTime at})> ownReadUpTo(
    String chatId,
  ) => const [];

  @override
  Future<ChatRequestState?> answerChatRequest(
    String chatId,
    ChatRequestAction action,
  ) => _inner.answerChatRequest(chatId, action);

  @override
  void setDeviceContacts(ContactBook contacts) {}

  @override
  String? avatarUrlFor(String userId, {String? roomId}) => null;

  @override
  Future<List<ChatMember>> membersOf(
    String chatId, {
    bool refresh = false,
  }) async => const [];

  @override
  int get timelineEpoch => 0;

  @override
  Future<void> sendCalendarInvite(
    String chatId, {
    required String title,
    required DateTime start,
    DateTime? end,
    ChatNetwork? via,
  }) async {}

  @override
  Stream<CalendarInvite> watchCalendarInvites() => const Stream.empty();

  @override
  Future<void> respondCalendarInvite(
    String roomId,
    String inviteEventId, {
    required CalendarReply reply,
    DateTime? proposedStart,
    String? bridgedText,
  }) async {}

  @override
  Future<void> createPoll(
    String chatId, {
    required String question,
    required List<String> options,
    ChatNetwork? via,
    bool multipleChoice = false,
    bool undisclosed = false,
  }) async {}

  @override
  Future<PollSupport> pollSupport(String roomId) async =>
      const PollSupport.unavailable();

  @override
  Future<void> votePoll(
    String roomId,
    String startEventId,
    Set<String> answerIds,
  ) async {}

  @override
  Future<void> endPoll(
    String roomId,
    String startEventId, {
    String fallback = '',
  }) async {}

  @override
  Set<String> get serviceChatIds => const {};

  @override
  Future<void> sendLocation(
    String chatId, {
    required double latitude,
    required double longitude,
    ChatNetwork? via,
  }) async {}

  _NoRoomsRepository(this._inner);

  final DemoChatRepository _inner;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async => reachable
      ? _inner.timelineFor(chatId)
      : throw StateError('Chat $chatId has no reachable rooms');

  /// The rooms turning up after all.
  bool reachable = false;

  @override
  List<ChatNetwork> get availableNetworks => _inner.availableNetworks;
  @override
  IdentityGraph get identityGraph => _inner.identityGraph;
  @override
  Stream<List<Chat>> watchChats() => _inner.watchChats();
  @override
  Chat? chatForRoom(String roomId) => _inner.chatForRoom(roomId);
  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) =>
      _inner.send(chatId, body, via: via);
  @override
  Future<void> setSendNetwork(String chatId, ChatNetwork network) =>
      _inner.setSendNetwork(chatId, network);
  @override
  Future<void> markRead(String chatId) => _inner.markRead(chatId);
  @override
  Future<void> mergeHandles(String a, String b) => _inner.mergeHandles(a, b);
  @override
  Future<void> unmergeHandle(String h) => _inner.unmergeHandle(h);
  @override
  Future<void> rejectSuggestion(String a, String b) =>
      _inner.rejectSuggestion(a, b);
  @override
  void indexMessages(
    String chatId,
    List<WeftMessage> messages, {
    String chatTitle = '',
  }) {}
  @override
  Future<void> setArchived(String chatId, {required bool archived}) =>
      _inner.setArchived(chatId, archived: archived);
  @override
  Future<void> setMuted(String chatId, {required bool muted}) =>
      _inner.setMuted(chatId, muted: muted);
  @override
  bool canPin(String chatId) => _inner.canPin(chatId);
  @override
  Future<void> setPinned(
    String chatId, {
    required bool pinned,
    double? order,
  }) => _inner.setPinned(chatId, pinned: pinned, order: order);
  @override
  Future<void> setPinOrders(Map<String, double> orders) =>
      _inner.setPinOrders(orders);
  @override
  Future<void> deleteChat(String chatId) => _inner.deleteChat(chatId);
  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) => _inner.attachmentBytes(roomId, eventId, thumbnail: thumbnail);
  @override
  Future<AttachmentLocation?> attachmentLocation(
    String roomId,
    String eventId,
  ) => _inner.attachmentLocation(roomId, eventId);
  @override
  Future<void> sendAttachment(
    String chatId,
    AttachmentSource source, {
    ChatNetwork? via,
    bool isVoiceNote = false,
    int? durationMs,
    String? caption,
  }) => _inner.sendAttachment(
    chatId,
    source,
    via: via,
    isVoiceNote: isVoiceNote,
    caption: caption,
  );
  @override
  Stream<List<UploadTask>> watchUploads(String chatId) =>
      _inner.watchUploads(chatId);
  @override
  Future<void> retryUpload(String taskId) => _inner.retryUpload(taskId);
  @override
  Future<void> cancelUpload(String taskId) => _inner.cancelUpload(taskId);
  @override
  Future<void> sendReply(
    String chatId,
    String body, {
    required String replyToEventId,
    ChatNetwork? via,
  }) =>
      _inner.sendReply(chatId, body, replyToEventId: replyToEventId, via: via);
  @override
  Future<void> sendThreadReply(
    String chatId,
    String body, {
    required String threadRootId,
    String? replyToEventId,
    String? threadLatestEventId,
  }) => _inner.sendThreadReply(
    chatId,
    body,
    threadRootId: threadRootId,
    replyToEventId: replyToEventId,
    threadLatestEventId: threadLatestEventId,
  );
  @override
  Future<void> react(String chatId, String eventId, String key) =>
      _inner.react(chatId, eventId, key);
  @override
  Future<void> unreact(String chatId, String reactionEventId) =>
      _inner.unreact(chatId, reactionEventId);
  @override
  Future<void> editMessage(String chatId, String eventId, String newBody) =>
      _inner.editMessage(chatId, eventId, newBody);
  @override
  Future<void> redact(String chatId, String eventId) =>
      _inner.redact(chatId, eventId);
}

/// The cold-start shape: an inbox that has not been folded together yet, and
/// then is.
///
/// This is what a notification tap lands in. The deep link routes to the chat
/// screen the moment the app is up, which is before the chat list exists — so
/// the conversation the link names is briefly absent, and [timelineFor]
/// answers exactly as the real repositories do for an id it has never heard
/// of.
class _SyncingRepository extends RecordingChatRepository
    implements FirstSyncState {
  _SyncingRepository(DemoChatRepository super.inner);

  final _chats = StreamController<List<Chat>>.broadcast();
  var _synced = false;

  @override
  bool receivingFirstSync = false;

  @override
  Stream<List<Chat>> watchChats() async* {
    yield _synced ? await inner.watchChats().first : const [];
    yield* _chats.stream;
  }

  @override
  Chat? chatForRoom(String roomId) =>
      _synced ? inner.chatForRoom(roomId) : null;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    if (!_synced) throw ArgumentError.value(chatId, 'chatId', 'Unknown chat');
    return inner.timelineFor(chatId);
  }

  /// The first sync landing.
  Future<void> sync() async {
    _synced = true;
    _chats.add(await inner.watchChats().first);
  }

  Future<void> dispose() => _chats.close();
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    ChatRepository repository,
    String id, {
    Locale? locale,
  }) {
    return tester.pumpWidget(
      ProviderScope(
        overrides: [chatRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          locale: locale,
          theme: WeftTheme.build(),
          home: ChatView(chatId: id),
        ),
      ),
    );
  }

  // Regression: a deep link to an unknown chat used to throw
  // `Invalid argument (chatId): Unknown chat` as an unhandled async exception.
  // Found by firing `weft://chat/!abc:example.org` at a real device.
  testWidgets('an unknown chat id renders a message, not an exception', (
    tester,
  ) async {
    await pump(tester, DemoChatRepository(), '!does-not-exist:example.org');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text('That conversation is not in your inbox.'),
      findsOneWidget,
    );
  });

  /// Everything written on the page.
  String page(WidgetTester tester) => [
    for (final text in tester.widgetList<Text>(find.byType(Text)))
      text.data ?? text.textSpan?.toPlainText() ?? '',
  ].join('\n');

  // Regression: on a phone that had just signed in, a merged chat showed
  // "Chat merged:contact_… has no reachable rooms", English and with an
  // internal id, and stayed that way.
  testWidgets('a chat none of whose rooms opens is loading at first, then '
      'says what to do', (tester) async {
    await pump(
      tester,
      _NoRoomsRepository(DemoChatRepository()),
      'merged:anna',
      locale: const Locale('de'),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Chat wird geladen …'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 10));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(
      find.text('Dieser Chat lässt sich gerade nicht öffnen.'),
      findsOneWidget,
    );
    expect(page(tester), isNot(contains('merged:')));
    expect(page(tester), isNot(contains('reachable')));
    expect(page(tester), isNot(contains('Link ist veraltet')));
  });

  testWidgets('a chat whose rooms arrive while it is loading opens by itself', (
    tester,
  ) async {
    final repository = _NoRoomsRepository(DemoChatRepository());
    await pump(tester, repository, 'merged:anna');
    await tester.pump();
    await tester.pump();
    expect(find.text('Loading this chat…'), findsOneWidget);

    repository.reachable = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(find.text('Loading this chat…'), findsNothing);
    expect(find.text('Anna Maven'), findsWidgets);
  });

  testWidgets('a chat called unavailable opens by itself once it can', (
    tester,
  ) async {
    final repository = _NoRoomsRepository(DemoChatRepository());
    await pump(tester, repository, 'merged:anna');
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.text('This chat can’t be opened right now.'), findsOneWidget);

    repository.reachable = true;
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();

    expect(find.text('This chat can’t be opened right now.'), findsNothing);
    expect(find.text('Anna Maven'), findsWidgets);
  });

  testWidgets('a known chat still opens normally', (tester) async {
    await pump(tester, DemoChatRepository(), 'merged:anna');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Anna Maven'), findsWidgets);
  });

  // Regression: tapping a notification that cold-started Sennit landed on
  // "not in your inbox" for a conversation that was perfectly present — the
  // deep link routes here before the chat list has been folded together, and
  // the screen took the first look as the verdict.
  testWidgets('a chat the inbox has not folded together yet is waited for', (
    tester,
  ) async {
    final repository = _SyncingRepository(DemoChatRepository());
    addTearDown(repository.dispose);

    await pump(tester, repository, 'merged:anna');
    // Not `pumpAndSettle`: the waiting screen is a spinner, which never
    // settles — which is the point of it.
    await tester.pump();
    await tester.pump();

    expect(
      find.text('That conversation is not in your inbox.'),
      findsNothing,
      reason: 'a chat still syncing is not a chat that is gone',
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    // Under a bar, which is what carries the way back once this screen is a
    // pushed route: the wait can last seconds, and a bare spinner is a dead
    // end for anyone who tapped the wrong notification.
    expect(find.byType(AppBar), findsOneWidget);

    await repository.sync();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Anna Maven'), findsWidgets);
  });

  // The link a notification actually carries is the chat's id *at the time it
  // was posted* — which for a chat merged since then names a room rather than
  // the conversation the inbox now holds.
  testWidgets('a room id that arrives inside a merged chat opens it', (
    tester,
  ) async {
    final repository = _SyncingRepository(DemoChatRepository());
    addTearDown(repository.dispose);

    await pump(tester, repository, '!anna_wa_room:example.org');
    await tester.pump();
    await tester.pump();

    expect(find.text('That conversation is not in your inbox.'), findsNothing);

    await repository.sync();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Anna Maven'), findsWidgets);
  });

  testWidgets('a chat that never arrives is called missing in the end', (
    tester,
  ) async {
    final repository = _SyncingRepository(DemoChatRepository());
    addTearDown(repository.dispose);

    await pump(tester, repository, 'merged:anna');
    await tester.pump();
    expect(find.text('That conversation is not in your inbox.'), findsNothing);

    // Past the grace period with nothing having turned up: the wait is
    // bounded, so a genuinely stale link still gets an answer.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text('That conversation is not in your inbox.'),
      findsOneWidget,
    );
  });

  testWidgets('a chat called missing opens by itself when it turns up', (
    tester,
  ) async {
    final repository = _SyncingRepository(DemoChatRepository());
    addTearDown(repository.dispose);
    await pump(tester, repository, 'merged:anna');
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(
      find.text('That conversation is not in your inbox.'),
      findsOneWidget,
    );

    await repository.sync();
    await tester.pumpAndSettle();

    expect(find.text('Anna Maven'), findsWidgets);
  });

  testWidgets('nothing is called missing during the first sync', (
    tester,
  ) async {
    final repository = _SyncingRepository(DemoChatRepository())
      ..receivingFirstSync = true;
    addTearDown(repository.dispose);
    await pump(tester, repository, 'merged:anna');
    for (var minute = 0; minute < 3; minute++) {
      await tester.pump(const Duration(minutes: 1));
    }
    expect(find.text('Loading this chat…'), findsOneWidget);

    repository.receivingFirstSync = false;
    await repository.sync();
    await tester.pumpAndSettle();

    expect(find.text('Anna Maven'), findsWidgets);
  });
}
