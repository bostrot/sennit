import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork, SendFailure;
import 'package:weft_matrix/weft_matrix.dart' show ClientClosedException;

import '../../app/intents.dart';
import '../../data/chat_repository.dart';
import '../../data/send_order.dart';
import '../../data/send_queue_source.dart';
import 'kept_replies.dart';
import 'notification_channels.dart';
import 'notification_presentation.dart';
import 'notification_service.dart';

/// Writes a timed mute for one chat.
///
/// The signature of `NotificationPolicyNotifier.muteChat`, taken as a function
/// so this layer needs neither Riverpod nor a settings database to be
/// exercised. Null [until] means indefinitely; the mute action never passes
/// null.
typedef ChatMuteWriter = void Function(String chatId, {DateTime? until});

/// Clears the notifications posted for one chat.
///
/// `WeftNotificationService.dismissChat`, again as a function. It takes a
/// [Chat.id] and not a room id, which is the point: acting on one leg of a
/// merged contact clears the conversation, because the user acted on the
/// conversation.
typedef NotificationDismisser = Future<void> Function(String chatId);

/// Redraws a conversation's notification with the user's reply as its newest
/// line. `WeftNotificationService.showOwnReply`, as a function.
typedef OwnReplyShower =
    Future<void> Function(NotificationPayload payload, String reply);

/// Stops the reply reminders for one chat's current message.
/// `ReplyReminderService.dismiss`, as a function for the same reason.
typedef ReplyReminderStopper =
    Future<void> Function(String chatId, {String? eventId});

/// Switches reply reminders off for one chat, for good.
typedef ReplyReminderChatExcluder = Future<void> Function(String chatId);

/// Sets a reminder about one chat at [at].
///
/// `ReminderList.add` in the app, a direct write with no UI; [roomId] is the
/// room that buzzed, for finding the chat's name where only rooms are known.
typedef ChatReminderSetter =
    Future<void> Function(
      String chatId, {
      required String roomId,
      required DateTime at,
    });

/// Gives an action to the client that takes over from one that closed, with
/// what became of it there; null when none took it.
typedef ActionHandOver =
    Future<NotificationActionResult?> Function(
      NotificationActivation activation,
    );

/// Says that the reply in [activation] was not sent.
typedef ReplyNotSentTeller =
    Future<void> Function(NotificationActivation activation);

/// What became of an action.
///
/// An enum rather than a bool because "nothing to do" and "it failed" lead
/// somewhere different: an empty reply is the user closing the input field and
/// deserves no complaint, while a send that threw has left a notification
/// standing on purpose.
enum NotificationActionResult {
  /// The reply was sent, or is written down and goes out by itself: when the
  /// connection is back, or from the next client if this one closed. The chat
  /// was marked read, and the notification cleared or redrawn with the reply.
  replied,

  /// The read marker moved and the notification cleared.
  markedRead,

  /// A timed mute was written and the notification cleared.
  muted,

  /// Reply reminders for the chat's current message were stopped.
  remindersStopped,

  /// A reminder about the chat was set and the notification cleared.
  reminderSet,

  /// A tap, an action id from a newer build, or an empty reply. Nothing was
  /// attempted and nothing is wrong.
  ignored,

  /// This client closed before it had taken the reply, and the next one has.
  handedOver,

  /// The repository refused. The notification is deliberately left up.
  failed,
}

/// The chat an action should act on.
///
/// [NotificationPayload.chatId] whenever there is one, and a parse of the deep
/// link when there is not. The fallback is not padding: a notification posted
/// by the iOS notification service extension — which renders from the push
/// payload and cannot construct a [NotificationPayload] — carries a bare
/// `weft://chat/<id>` string, and its actions have to work too. Both routes
/// end at the same id, which is what
/// [NotificationPayload.decode]'s bare-link case exists to make possible.
///
/// Empty when the payload names no chat at all, which is the caller's cue to
/// do nothing rather than to guess.
String notificationChatId(NotificationPayload payload) {
  if (payload.chatId.isNotEmpty) return payload.chatId;
  final link = WeftLink.parse(payload.link);
  return link is OpenChatLink ? link.chatId : '';
}

/// Performs what a notification action says.
///
/// The other half of [WeftNotificationService.onAction], and deliberately a
/// separate object: the service knows what is on screen, this knows what the
/// three buttons mean, and neither needs the other's state. It holds nothing —
/// every call is resolved from the payload the platform handed back — so a
/// reply typed into a notification posted by a process that has since died is
/// the same code path as one typed while the app is open.
///
/// Nothing here decides *whether* to act. If an activation arrives, the user
/// pressed a button.
class NotificationActionHandler {
  NotificationActionHandler({
    required ChatRepository repository,
    required ChatMuteWriter muteChat,
    required NotificationDismisser dismiss,
    OwnReplyShower? showReply,
    ReplyReminderStopper? stopReplyReminder,
    ReplyReminderChatExcluder? neverRemindChat,
    ChatReminderSetter? remindLater,
    ActionHandOver? handOver,
    ReplyNotSentTeller? notSent,
    KeptReplies? kept,
    Duration muteDuration = kMuteForAnHour,
  }) : _repository = repository,
       _neverRemindChat = neverRemindChat,
       _muteChat = muteChat,
       _dismiss = dismiss,
       _showReply = showReply,
       _stopReplyReminder = stopReplyReminder,
       _remindLater = remindLater,
       _handOver = handOver,
       _notSent = notSent,
       _kept = kept,
       _muteDuration = muteDuration;

  final ChatRepository _repository;
  final ChatMuteWriter _muteChat;
  final NotificationDismisser _dismiss;

  /// Set on Android, where a conversation notification is a thread that can
  /// show the answer. Unset, a reply clears the notification instead — iOS
  /// shows one message per banner, and a banner saying what the user just
  /// said would be news to nobody.
  final OwnReplyShower? _showReply;
  final ReplyReminderStopper? _stopReplyReminder;
  final ReplyReminderChatExcluder? _neverRemindChat;
  final ChatReminderSetter? _remindLater;

  /// Set where the client closes when the app opens its own.
  final ActionHandOver? _handOver;

  /// Set where no other client takes over when this one closes.
  final ReplyNotSentTeller? _notSent;

  /// Told how far a reply that is kept there has got.
  final KeptReplies? _kept;
  final Duration _muteDuration;

  /// Handles one activation, or declines to.
  ///
  /// A tap is not an action and is returned to the caller untouched —
  /// [WeftNotificationService] routes those to the link handler, and doing it
  /// in both places would open the chat twice.
  Future<NotificationActionResult> handle(
    NotificationActivation activation,
  ) async {
    if (activation.isTap) return NotificationActionResult.ignored;

    final chatId = notificationChatId(activation.payload);
    if (chatId.isEmpty) {
      debugPrint(
        'weft: notification action ${activation.actionId} names no chat',
      );
      return NotificationActionResult.ignored;
    }

    final actionId = activation.actionId ?? '';
    if (actionId.startsWith(WeftNotificationActions.aiReplyPrefix)) {
      final index = int.tryParse(
        actionId.substring(WeftNotificationActions.aiReplyPrefix.length),
      );
      final suggestions = activation.payload.suggestions;
      if (index == null || index < 0 || index >= suggestions.length) {
        return NotificationActionResult.ignored;
      }
      return _reply(chatId, activation.payload, suggestions[index]);
    }

    switch (activation.actionId) {
      case WeftNotificationActions.reply:
        return _reply(
          chatId,
          activation.payload,
          activation.input,
          after: activation.after,
          sendId: activation.sendId,
        );
      case WeftNotificationActions.markRead:
        return _markRead(chatId, activation.payload);
      case WeftNotificationActions.muteForAnHour:
        return _mute(chatId, activation.payload);
      case WeftNotificationActions.stopReplyReminder:
        return _stopReminders(chatId, activation.payload.eventId);
      case WeftNotificationActions.neverRemindChat:
        return _neverRemind(chatId, activation.payload);
      case WeftNotificationActions.remindInAnHour:
        return _later(chatId, activation, LaterChoice.remindInAnHour);
      case WeftNotificationActions.remindTonight:
        return _later(chatId, activation, LaterChoice.remindTonight);
      case WeftNotificationActions.later:
        final choice = laterChoiceFor(activation.input);
        if (choice == null) return NotificationActionResult.ignored;
        return _later(chatId, activation, choice);
      default:
        // An action id this build does not know. Ignored rather than guessed
        // at: an iOS category registered by a *newer* build survives on
        // notifications this one posted.
        return NotificationActionResult.ignored;
    }
  }

  /// The chat a notification that is still up belongs to now, and the network
  /// to answer on where that is another than it was posted for: a merge, or the
  /// end of one, moved its room. Null when nobody can say; then nothing may
  /// happen to the chat that has the old id.
  ({String chatId, ChatNetwork? via})? _targetOf(
    String chatId,
    NotificationPayload payload,
  ) {
    final room = payload.roomId;
    if (room.isEmpty) return (chatId: chatId, via: null);
    final chat = _repository.chatForRoom(room);
    if (chat == null) {
      final other = _repository.chatForRoom(chatId);
      return other == null || other.roomIds.contains(room)
          ? (chatId: chatId, via: null)
          : null;
    }
    if (chat.id == chatId) return (chatId: chatId, via: null);
    final network = chat.sources
        .firstWhere((source) => source.roomId == room)
        .network;
    return chat.sourceFor(network)?.roomId == room
        ? (chatId: chat.id, via: network)
        : null;
  }

  static NotificationActionResult _noTarget(String chatId) {
    debugPrint('weft: a notification of $chatId is of no chat any more');
    return NotificationActionResult.failed;
  }

  /// Sends what the user typed into the shade.
  ///
  /// To the chat the notification came from, also where that is no longer part
  /// of the contact it was posted for.
  ///
  /// Otherwise no `via`, which is the whole of the network decision: [ChatRepository.send]
  /// resolves the chat's own send network through `sendSourceFor`, exactly as
  /// the composer does. So a reply from the shade rides the leg the user last
  /// chose in that conversation, rather than the leg this particular message
  /// happened to arrive on — a merged contact whose composer is set to Signal
  /// does not silently start answering over WhatsApp because WhatsApp is what
  /// buzzed.
  Future<NotificationActionResult> _reply(
    String chatId,
    NotificationPayload payload,
    String? input, {
    String? after,
    String? sendId,
  }) async {
    final body = input?.trim() ?? '';
    // The user opened the field and closed it again. Sending an empty message
    // would be the worst possible reading of that.
    if (body.isEmpty) return NotificationActionResult.ignored;

    final repository = _repository;
    final target = _targetOf(chatId, payload);
    if (target == null) {
      await _notSent?.call(
        NotificationActivation(
          payload: payload,
          actionId: WeftNotificationActions.reply,
          input: body,
          after: after,
          sendId: sendId,
        ),
      );
      return _noTarget(chatId);
    }
    try {
      if ((after ?? sendId) != null && repository is SendOrder) {
        await (repository as SendOrder).sendNext(
          target.chatId,
          body,
          id: sendId,
          after: after,
          onTaken: sendId == null
              ? null
              : ({required rest, restId}) =>
                    _kept?.taken(sendId, rest: rest, restId: restId),
          via: target.via,
        );
      } else if (target.via case final via?) {
        await repository.send(target.chatId, body, via: via);
      } else {
        await repository.send(target.chatId, body);
      }
    } on ClientClosedException catch (closed) {
      final rest = NotificationActivation(
        payload: payload,
        actionId: WeftNotificationActions.reply,
        input: closed.unsent,
        after: closed.after,
        sendId: closed.id,
      );
      final handOver = _handOver;
      if (handOver == null) {
        await _notSent?.call(rest);
        return NotificationActionResult.failed;
      }
      return switch (await handOver(rest)) {
        NotificationActionResult.replied ||
        NotificationActionResult.handedOver =>
          NotificationActionResult.handedOver,
        _ => NotificationActionResult.failed,
      };
    } on Object catch (error) {
      // Offline, a room that has gone away, a homeserver saying no. The
      // notification is left standing on purpose: it is the only remaining
      // evidence that the message was neither read nor answered.
      debugPrint(
        'weft: a notification reply to $chatId could not be sent: '
        '$error',
      );
      _settleKept(sendId);
      return NotificationActionResult.failed;
    }
    _settleKept(sendId);

    // The answer goes on the row before the receipt goes out: the receipt
    // makes the chat read, and a read chat's row is taken down unless it is
    // already showing the answer.
    final show = _showReply;
    if (show != null) {
      try {
        await show(
          payload.chatId.isEmpty
              ? NotificationPayload(
                  link: payload.link,
                  chatId: chatId,
                  roomId: payload.roomId,
                  eventId: payload.eventId,
                  network: payload.network,
                )
              : payload,
          body,
        );
      } on Object catch (error) {
        debugPrint('weft: $chatId was replied to but not redrawn: $error');
      }
    }

    // Answering is reading. The receipt is also what clears this notification
    // from the user's other devices, so it is worth doing even though the
    // reply already tells them as much.
    await _markReadQuietly(target.chatId);
    if (show == null) await _dismissQuietly(chatId);
    return NotificationActionResult.replied;
  }

  /// A reply that is out, or that the server refused, is no longer kept. One
  /// that waits for the connection is, so that it can be said.
  void _settleKept(String? sendId) {
    final kept = _kept;
    final repository = _repository;
    if (kept == null || sendId == null) return;
    if (kept.of(sendId)?.state != KeptReplyState.queued) return;
    if (repository is SendQueueSource &&
        KeptReplySettler.failuresOf(
          repository as SendQueueSource,
          KeptReplies.idOf(sendId),
        ).contains(SendFailure.offline)) {
      return;
    }
    kept.forget(sendId);
  }

  /// Moves the read marker, which is what dismisses the notification
  /// *elsewhere*.
  ///
  /// [ChatRepository.markRead] writes `m.read` in every source room of the
  /// chat. Two things follow from that one write, and both are the point of
  /// this action: the user's laptop stops showing the notification because its
  /// own `alreadyRead` rule now suppresses the message, and the homeserver's
  /// unread count drops — which is what makes the push gateway send the
  /// clearing push `WeftNotificationService.handlePush` turns into a dismissal.
  Future<NotificationActionResult> _markRead(
    String chatId,
    NotificationPayload payload,
  ) async {
    final target = _targetOf(chatId, payload);
    if (target == null) return _noTarget(chatId);
    try {
      await _repository.markRead(target.chatId);
    } on Object catch (error) {
      debugPrint('weft: $chatId could not be marked read: $error');
      return NotificationActionResult.failed;
    }
    await _dismissQuietly(chatId);
    return NotificationActionResult.markedRead;
  }

  /// Writes a mute that lifts itself an hour from now.
  ///
  /// `clock.now()` rather than `DateTime.now()` so a test can pin the boundary
  /// the expiry is checked against; production never installs a clock, so the
  /// two are the same call.
  ///
  /// Only the policy is written, never the homeserver: a timed mute is
  /// Sennit-only because Matrix push rules cannot express an expiry, and pushing
  /// an unconditional server mute down for it would leave the room silent
  /// forever on every other client the user runs. See `push_rules.dart`.
  Future<NotificationActionResult> _mute(
    String chatId,
    NotificationPayload payload,
  ) async {
    final target = _targetOf(chatId, payload);
    if (target == null) return _noTarget(chatId);
    try {
      _muteChat(target.chatId, until: clock.now().add(_muteDuration));
    } on Object catch (error) {
      debugPrint('weft: $chatId could not be muted: $error');
      return NotificationActionResult.failed;
    }
    await _dismissQuietly(chatId);
    return NotificationActionResult.muted;
  }

  /// "Stop reminding" on a reply reminder. The service cancels the reminder
  /// itself, delivered one included, so there is nothing to dismiss here.
  Future<NotificationActionResult> _stopReminders(
    String chatId,
    String eventId,
  ) async {
    final stop = _stopReplyReminder;
    if (stop == null) return NotificationActionResult.ignored;
    try {
      await stop(chatId, eventId: eventId);
    } on Object catch (error) {
      debugPrint('weft: reply reminders for $chatId could not stop: $error');
      return NotificationActionResult.failed;
    }
    return NotificationActionResult.remindersStopped;
  }

  /// "Not for this chat" on a reply reminder: excluded, as in the settings.
  Future<NotificationActionResult> _neverRemind(
    String chatId,
    NotificationPayload payload,
  ) async {
    final exclude = _neverRemindChat;
    if (exclude == null) return NotificationActionResult.ignored;
    final target = _targetOf(chatId, payload);
    if (target == null) return _noTarget(chatId);
    try {
      await exclude(target.chatId);
    } on Object catch (error) {
      debugPrint('weft: reply reminders for $chatId could not stop: $error');
      return NotificationActionResult.failed;
    }
    return NotificationActionResult.remindersStopped;
  }

  /// "Later": a reminder about the chat, or the hour's mute it sits beside.
  Future<NotificationActionResult> _later(
    String chatId,
    NotificationActivation activation,
    LaterChoice choice,
  ) async {
    final now = clock.now();
    final at = switch (choice) {
      LaterChoice.muteForAnHour => null,
      LaterChoice.remindInAnHour => now.add(const Duration(hours: 1)),
      LaterChoice.remindTonight => remindTonightAt(now),
    };
    if (at == null) return _mute(chatId, activation.payload);

    final remind = _remindLater;
    if (remind == null) return NotificationActionResult.ignored;
    final target = _targetOf(chatId, activation.payload);
    if (target == null) return _noTarget(chatId);
    try {
      await remind(target.chatId, roomId: activation.payload.roomId, at: at);
    } on Object catch (error) {
      debugPrint('weft: a reminder for $chatId could not be set: $error');
      return NotificationActionResult.failed;
    }
    // The reminder brings it back; until then it is out of the way.
    await _dismissQuietly(chatId);
    return NotificationActionResult.reminderSet;
  }

  Future<void> _markReadQuietly(String chatId) async {
    try {
      await _repository.markRead(chatId);
    } on Object catch (error) {
      // The reply went. A read marker that did not is not worth telling the
      // user their message failed over.
      debugPrint('weft: $chatId was replied to but not marked read: $error');
    }
  }

  Future<void> _dismissQuietly(String chatId) async {
    try {
      await _dismiss(chatId);
    } on Object catch (error) {
      // The work succeeded; a notification the platform would not take down is
      // untidy, not a failure.
      debugPrint('weft: $chatId notifications could not be cleared: $error');
    }
  }
}
