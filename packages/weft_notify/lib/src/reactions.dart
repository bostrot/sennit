import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'content.dart';
import 'rules.dart';
import 'strings.dart';

/// How close together a reaction and a message from the same person count as
/// one thing said.
///
/// "😂" on your joke and "stop it" a few seconds later are one reply. Two
/// notifications for it — a quiet reaction row and a message row — is the
/// shade narrating the keystrokes, so within this window the reaction becomes a
/// line of the message notification instead. Long enough for someone to react
/// and then type a sentence; short enough that a reaction an hour after the
/// last message still stands on its own.
const Duration kReactionMergeWindow = Duration(minutes: 2);

/// One reaction to one of the user's messages, as a notification holds it.
///
/// Built from the reaction notice `mapReactionNotice` produces, whose
/// [WeftMessage.replyToEventId] is the message reacted to and whose kind and
/// body are that message's. Only the text needed to redraw the notification is
/// kept — the preview of the user's message, already rendered — so a group can
/// be re-posted from the ledger alone when one of its reactions is withdrawn.
@immutable
class ReactionNotice {
  const ReactionNotice({
    required this.eventId,
    required this.roomId,
    required this.chatId,
    required this.targetEventId,
    required this.senderId,
    required this.senderName,
    required this.key,
    required this.timestamp,
    required this.network,
    required this.preview,
    this.senderAvatarUrl,
  });

  /// The notice for [message] in [chat], or null when [message] is not a
  /// reaction notice.
  static ReactionNotice? fromMessage(
    WeftMessage message,
    Chat chat, {
    WeftNotifyStrings words = WeftNotifyStrings.english,
    String? senderName,
    String? senderAvatarUrl,
  }) {
    final key = message.reactionKey;
    final target = message.replyToEventId;
    if (key == null || target == null) return null;
    return ReactionNotice(
      eventId: message.eventId,
      roomId: message.roomId,
      chatId: notificationGroupKey(chat),
      targetEventId: target,
      senderId: message.senderId,
      senderName:
          senderName ??
          disambiguatedSenderName(
            message,
            withNetwork: false,
            fallbackName: chat.isGroup ? null : chat.title,
          ),
      key: key,
      timestamp: message.timestamp,
      network: message.network,
      preview: reactionTargetPreview(message, words: words),
      senderAvatarUrl: senderAvatarUrl,
    );
  }

  /// The `m.reaction` event. What a redaction names when it is taken back.
  final String eventId;

  /// The source room it arrived in, for a read marker.
  final String roomId;

  /// The merged chat id; see [notificationGroupKey].
  final String chatId;

  /// The user's message it was put on.
  final String targetEventId;

  final String senderId;
  final String senderName;

  /// The emoji, or a custom emoji's shortcode — already text.
  final String key;

  final DateTime timestamp;
  final ChatNetwork network;

  /// The user's message, as [reactionTargetPreview] renders it.
  final String preview;

  final String? senderAvatarUrl;

  @override
  bool operator ==(Object other) =>
      other is ReactionNotice &&
      other.eventId == eventId &&
      other.chatId == chatId &&
      other.targetEventId == targetEventId &&
      other.senderId == senderId &&
      other.key == key;

  @override
  int get hashCode =>
      Object.hash(eventId, chatId, targetEventId, senderId, key);

  @override
  String toString() =>
      'ReactionNotice($senderName $key on $targetEventId in $chatId)';
}

/// Every reaction on one of the user's messages that has not been seen yet.
///
/// One notification per *message reacted to*, not per reaction: five people
/// liking a photo is "Anna and 4 others reacted", one row, and the sixth
/// updates it in place.
@immutable
class ReactionGroup {
  ReactionGroup(List<ReactionNotice> reactions)
    : assert(reactions.isNotEmpty, 'a group has at least one reaction'),
      reactions = List.unmodifiable(reactions);

  /// Oldest first.
  final List<ReactionNotice> reactions;

  ReactionNotice get latest => reactions.last;

  String get chatId => latest.chatId;
  String get targetEventId => latest.targetEventId;
  DateTime get timestamp => latest.timestamp;

  /// Who reacted, newest first and each person once — someone who put two
  /// emoji on the same message is still one person.
  List<String> get senderNames {
    final seen = <String>{};
    return [
      for (final reaction in reactions.reversed)
        if (seen.add(reaction.senderId)) reaction.senderName,
    ];
  }

  /// The emoji, each once, oldest first, at most [max]: a row that reads
  /// "❤️👍😂" says what happened; one that lists eleven says nothing more.
  String keys({int max = 3}) {
    final seen = <String>{};
    return [
      for (final reaction in reactions)
        if (seen.add(reaction.key)) reaction.key,
    ].take(max).join();
  }
}

/// What taking one reaction back left behind.
@immutable
class ReactionWithdrawal {
  const ReactionWithdrawal({required this.targetEventId, this.remaining});

  final String targetEventId;

  /// The group without the withdrawn reaction, or null when it was the only
  /// one — and the notification should go.
  final ReactionGroup? remaining;
}

/// The reaction notifications currently in the shade, and the messages that
/// were recently notified beside them.
///
/// Pure bookkeeping, so the rules it keeps — group by message, drop a reaction
/// its sender took back, fold a reaction into a message sent at the same time
/// — are testable without a device. The app's notification service owns one
/// and posts or cancels whatever it answers.
class ReactionLedger {
  ReactionLedger({this.mergeWindow = kReactionMergeWindow});

  final Duration mergeWindow;

  /// By target event id, insertion-ordered.
  final Map<String, List<ReactionNotice>> _byTarget = {};

  /// Recently notified messages: chat id, sender, when. Bounded, because only
  /// the last [mergeWindow] of them can ever matter.
  final List<({String chatId, String senderId, DateTime at})> _messages = [];

  /// The group on [targetEventId], or null when nothing is showing for it.
  ReactionGroup? groupFor(String targetEventId) {
    final reactions = _byTarget[targetEventId];
    return reactions == null || reactions.isEmpty
        ? null
        : ReactionGroup(reactions);
  }

  /// Every group showing in [chatId].
  List<ReactionGroup> groupsIn(String chatId) => [
    for (final reactions in _byTarget.values)
      if (reactions.isNotEmpty && reactions.last.chatId == chatId)
        ReactionGroup(reactions),
  ];

  /// Records [notice] and returns its message's group as it now stands.
  ///
  /// The same event twice — a push and the sync behind it — is recorded once.
  ReactionGroup add(ReactionNotice notice) {
    final reactions = _byTarget.putIfAbsent(notice.targetEventId, () => []);
    if (!reactions.any((r) => r.eventId == notice.eventId)) {
      reactions
        ..add(notice)
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    }
    return ReactionGroup(reactions);
  }

  /// Takes back the reaction [eventId], when one is showing.
  ///
  /// Null when it is not one of the reactions in the shade — a redaction of
  /// anything else, which is nearly every redaction.
  ReactionWithdrawal? withdraw(String eventId) {
    for (final entry in _byTarget.entries) {
      final reactions = entry.value;
      final before = reactions.length;
      reactions.removeWhere((r) => r.eventId == eventId);
      if (reactions.length == before) continue;
      if (reactions.isEmpty) _byTarget.remove(entry.key);
      return ReactionWithdrawal(
        targetEventId: entry.key,
        remaining: reactions.isEmpty ? null : ReactionGroup(reactions),
      );
    }
    return null;
  }

  /// Forgets every reaction in [chatId] — the chat was read — and returns the
  /// groups that were showing.
  List<ReactionGroup> clearChat(String chatId) {
    final cleared = groupsIn(chatId);
    for (final group in cleared) {
      _byTarget.remove(group.targetEventId);
    }
    _messages.removeWhere((m) => m.chatId == chatId);
    return cleared;
  }

  /// Notes that a message from [senderId] in [chatId] was just notified.
  void noteMessage({
    required String chatId,
    required String senderId,
    required DateTime at,
  }) {
    _messages
      ..add((chatId: chatId, senderId: senderId, at: at))
      ..removeWhere((m) => at.difference(m.at).abs() > mergeWindow);
  }

  /// Whether [notice] belongs on the message notification its sender caused
  /// moments before, rather than in a row of its own.
  bool joinsMessage(ReactionNotice notice) => _messages.any(
    (m) =>
        m.chatId == notice.chatId &&
        m.senderId == notice.senderId &&
        notice.timestamp.difference(m.at).abs() <= mergeWindow,
  );

  /// Takes out the reactions [senderId] made in [chatId] within [mergeWindow]
  /// of [at], for the message notification they now belong to.
  ///
  /// The other half of [joinsMessage]: the reaction came first and already has
  /// a row; the message that follows it absorbs it. Returned oldest first.
  List<ReactionNotice> takeFor({
    required String chatId,
    required String senderId,
    required DateTime at,
  }) {
    final taken = <ReactionNotice>[];
    for (final reactions in _byTarget.values) {
      reactions.removeWhere((r) {
        final joins =
            r.chatId == chatId &&
            r.senderId == senderId &&
            at.difference(r.timestamp).abs() <= mergeWindow;
        if (joins) taken.add(r);
        return joins;
      });
    }
    _byTarget.removeWhere((_, reactions) => reactions.isEmpty);
    taken.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return taken;
  }

  void clear() {
    _byTarget.clear();
    _messages.clear();
  }
}

/// The deep link a reaction notification opens: the chat, at the message.
String reactionNotificationLink(String chatId, String targetEventId) =>
    '${notificationLinkFor(chatId)}'
    '?event=${Uri.encodeQueryComponent(targetEventId)}';

/// Renders [group] in [chat] as a notification of its own.
///
/// The title is the chat's, as for a message; the body says who reacted with
/// what to which message. With previews off neither the emoji nor the message
/// is shown — the other person's emoji is what they said, and the user's
/// message is exactly the text the setting keeps off the lock screen — and
/// only who reacted remains.
NotificationContent reactionNotificationContent({
  required ReactionGroup group,
  required Chat chat,
  required NotificationPolicy policy,
  WeftNotifyStrings words = WeftNotifyStrings.english,
}) {
  final latest = group.latest;
  final names = group.senderNames;
  final others = names.length - 1;
  return NotificationContent(
    eventId: latest.eventId,
    roomId: latest.roomId,
    groupKey: notificationGroupKey(chat),
    title: chat.title,
    body: policy.showPreviews
        ? words.reactedTo(names.first, others, group.keys(), latest.preview)
        : words.reactedHidden(names.first, others),
    senderName: latest.senderName,
    senderAvatarUrl:
        latest.senderAvatarUrl ?? (chat.isGroup ? null : chat.avatarUrl),
    timestamp: latest.timestamp,
    network: latest.network,
    deepLink: reactionNotificationLink(chat.id, group.targetEventId),
  );
}
