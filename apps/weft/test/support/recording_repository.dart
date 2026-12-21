import 'dart:typed_data';

import 'package:weft/data/chat_repository.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

/// One relation action, as the UI asked for it.
///
/// What is worth recording is the *arguments*, not that a call happened: the
/// whole point of the reaction and reply routing is which event id the UI hands
/// down, and a spy that only counted calls could not tell a reaction sent to
/// the right message from one sent to whatever was last on screen.
class RecordedCall {
  const RecordedCall(
    this.method, {
    this.eventId,
    this.body,
    this.key,
    this.via,
  });

  final String method;
  final String? eventId;
  final String? body;
  final String? key;

  /// The network the composer asked for, on the calls that take one.
  final ChatNetwork? via;

  @override
  String toString() =>
      'RecordedCall($method, eventId: $eventId, body: $body, key: $key, '
      'via: $via)';
}

/// A [ChatRepository] that forwards everything and remembers the relations.
///
/// Wraps rather than replaces, so the timeline the widget under test renders is
/// still the real demo one — including the aggregation that turns a recorded
/// `react` into a chip. A stub would have to reimplement that to be useful, and
/// would then be asserting its own arithmetic.
class RecordingChatRepository implements ChatRepository {
  @override
  Future<void> retryFailedSend(String roomId, String eventId) async {}

  @override
  Future<void> discardFailedSend(String roomId, String eventId) async {}

  @override
  Future<void> forgetLocally(String roomId, String eventId) async {}

  @override
  Future<void> markUnread(String chatId) async =>
      calls.add(RecordedCall('markUnread', key: chatId));

  @override
  Future<void> markUnreadFrom(
    String chatId,
    String roomId,
    String eventId, {
    String? before,
    int count = 1,
  }) async => calls.add(
    RecordedCall(
      'markUnreadFrom',
      eventId: eventId,
      body: before,
      key: '$count',
    ),
  );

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
  }) async => calls.add(
    RecordedCall(
      'editCalendarInvite',
      eventId: inviteEventId,
      body: bridgedText,
      key: cancelled ? 'cancelled' : start.toUtc().toIso8601String(),
    ),
  );

  @override
  List<({String roomId, String userId, String eventId, DateTime at})>
  peerReadUpTo(String chatId) => const [];

  @override
  List<({String roomId, String eventId, DateTime at})> ownReadUpTo(
    String chatId,
  ) => inner.ownReadUpTo(chatId);

  @override
  Future<ChatRequestState?> answerChatRequest(
    String chatId,
    ChatRequestAction action,
  ) {
    calls.add(RecordedCall('answerChatRequest', key: action.name));
    return inner.answerChatRequest(chatId, action);
  }

  @override
  void setDeviceContacts(ContactBook contacts) {}

  @override
  String? avatarUrlFor(String userId, {String? roomId}) => null;

  @override
  Future<List<ChatMember>> membersOf(
    String chatId, {
    bool refresh = false,
  }) async => inner.membersOf(chatId, refresh: refresh);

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
  }) async => calls.add(
    RecordedCall(
      'respondCalendarInvite',
      eventId: inviteEventId,
      body: bridgedText,
      key: reply.name,
    ),
  );

  @override
  Future<void> createPoll(
    String chatId, {
    required String question,
    required List<String> options,
    ChatNetwork? via,
    bool multipleChoice = false,
    bool undisclosed = false,
  }) async => calls.add(
    RecordedCall(
      'createPoll',
      body: [question, ...options].join('\n'),
      key:
          '${multipleChoice ? 'multi' : 'single'}'
          '${undisclosed ? ',hidden' : ''}',
    ),
  );

  /// What [pollSupport] answers; a plain Matrix room unless a test says not.
  PollSupport pollSupportAnswer = const PollSupport();

  @override
  Future<PollSupport> pollSupport(String roomId) async => pollSupportAnswer;

  @override
  Future<void> votePoll(
    String roomId,
    String startEventId,
    Set<String> answerIds,
  ) async => calls.add(
    RecordedCall(
      'votePoll',
      eventId: startEventId,
      key: (answerIds.toList()..sort()).join(','),
    ),
  );

  @override
  Future<void> endPoll(
    String roomId,
    String startEventId, {
    String fallback = '',
  }) async =>
      calls.add(RecordedCall('endPoll', eventId: startEventId, body: fallback));

  @override
  Set<String> get serviceChatIds => const {};

  @override
  Future<void> sendLocation(
    String chatId, {
    required double latitude,
    required double longitude,
    ChatNetwork? via,
  }) async {}

  RecordingChatRepository(this.inner);

  final ChatRepository inner;

  final List<RecordedCall> calls = [];

  /// The arguments of the last call to [method], or null if it was never made.
  RecordedCall? lastCallTo(String method) =>
      calls.where((c) => c.method == method).lastOrNull;

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) {
    calls.add(RecordedCall('send', body: body, via: via));
    return inner.send(chatId, body, via: via);
  }

  @override
  Future<void> sendReply(
    String chatId,
    String body, {
    required String replyToEventId,
    ChatNetwork? via,
  }) {
    calls.add(
      RecordedCall('sendReply', eventId: replyToEventId, body: body, via: via),
    );
    return inner.sendReply(
      chatId,
      body,
      replyToEventId: replyToEventId,
      via: via,
    );
  }

  @override
  Future<void> sendThreadReply(
    String chatId,
    String body, {
    required String threadRootId,
    String? replyToEventId,
    String? threadLatestEventId,
  }) {
    // Recorded against the *root*, which is where a thread reply lands. The
    // in-thread reply target, when there is one, is a quote inside it.
    calls.add(
      RecordedCall('sendThreadReply', eventId: threadRootId, body: body),
    );
    return inner.sendThreadReply(
      chatId,
      body,
      threadRootId: threadRootId,
      replyToEventId: replyToEventId,
      threadLatestEventId: threadLatestEventId,
    );
  }

  @override
  Future<void> react(String chatId, String eventId, String key) {
    calls.add(RecordedCall('react', eventId: eventId, key: key));
    return inner.react(chatId, eventId, key);
  }

  @override
  Future<void> unreact(String chatId, String reactionEventId) {
    calls.add(RecordedCall('unreact', eventId: reactionEventId));
    return inner.unreact(chatId, reactionEventId);
  }

  @override
  Future<void> editMessage(String chatId, String eventId, String newBody) {
    calls.add(RecordedCall('editMessage', eventId: eventId, body: newBody));
    return inner.editMessage(chatId, eventId, newBody);
  }

  @override
  Future<void> redact(String chatId, String eventId) {
    calls.add(RecordedCall('redact', eventId: eventId));
    return inner.redact(chatId, eventId);
  }

  @override
  List<ChatNetwork> get availableNetworks => inner.availableNetworks;
  @override
  IdentityGraph get identityGraph => inner.identityGraph;
  @override
  Stream<List<Chat>> watchChats() => inner.watchChats();
  @override
  Chat? chatForRoom(String roomId) => inner.chatForRoom(roomId);
  @override
  Future<MergedTimeline> timelineFor(String chatId) =>
      inner.timelineFor(chatId);
  @override
  Future<void> mergeHandles(String a, String b) => inner.mergeHandles(a, b);
  @override
  Future<void> unmergeHandle(String handleId) => inner.unmergeHandle(handleId);
  @override
  Future<void> rejectSuggestion(String a, String b) =>
      inner.rejectSuggestion(a, b);
  @override
  void indexMessages(
    String chatId,
    List<WeftMessage> messages, {
    String chatTitle = '',
  }) => inner.indexMessages(chatId, messages, chatTitle: chatTitle);
  @override
  Future<void> setSendNetwork(String chatId, ChatNetwork network) =>
      inner.setSendNetwork(chatId, network);
  @override
  Future<void> markRead(String chatId) {
    calls.add(RecordedCall('markRead', key: chatId));
    return inner.markRead(chatId);
  }

  @override
  Future<void> setArchived(String chatId, {required bool archived}) =>
      inner.setArchived(chatId, archived: archived);
  @override
  Future<void> setMuted(String chatId, {required bool muted}) =>
      inner.setMuted(chatId, muted: muted);
  @override
  bool canPin(String chatId) => inner.canPin(chatId);
  @override
  Future<void> setPinned(
    String chatId, {
    required bool pinned,
    double? order,
  }) => inner.setPinned(chatId, pinned: pinned, order: order);
  @override
  Future<void> setPinOrders(Map<String, double> orders) =>
      inner.setPinOrders(orders);
  @override
  Future<void> deleteChat(String chatId) => inner.deleteChat(chatId);
  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) => inner.attachmentBytes(roomId, eventId, thumbnail: thumbnail);
  @override
  Future<AttachmentLocation?> attachmentLocation(
    String roomId,
    String eventId,
  ) => inner.attachmentLocation(roomId, eventId);
  @override
  Future<void> sendAttachment(
    String chatId,
    AttachmentSource source, {
    ChatNetwork? via,
    bool isVoiceNote = false,
    int? durationMs,
    String? caption,
  }) => inner.sendAttachment(
    chatId,
    source,
    via: via,
    isVoiceNote: isVoiceNote,
    caption: caption,
  );
  @override
  Stream<List<UploadTask>> watchUploads(String chatId) =>
      inner.watchUploads(chatId);
  @override
  Future<void> retryUpload(String taskId) => inner.retryUpload(taskId);
  @override
  Future<void> cancelUpload(String taskId) => inner.cancelUpload(taskId);
}
