import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart' show SendFailure;
import 'package:weft_store/weft_store.dart';

import '../../data/send_order.dart';
import '../../data/send_queue_source.dart';
import '../sync/store_sync_local.dart' show StoreSyncLocal;
import 'notification_actions.dart' show notificationChatId;
import 'notification_channels.dart' show WeftNotificationActions;
import 'notification_presentation.dart';
import 'notification_service.dart' show NotificationActivation;

/// Where the words of a kept reply are.
enum KeptReplyState {
  /// Here, while somebody sends them.
  going,

  /// In the chat, as a message that waits for the connection. No longer here.
  queued,

  /// Here, for the chat's composer: nobody sends them any more.
  unsent,
}

/// A reply typed into a notification that is not known to be out.
@immutable
class KeptReply {
  const KeptReply({
    required this.id,
    required this.sendId,
    required this.payload,
    required this.text,
    required this.state,
  });

  /// Its own, so that the same words twice are two replies.
  final String id;

  /// What [text] is sent under: [id], or for the rest of a long reply an id
  /// that begins with it.
  final String sendId;
  final NotificationPayload payload;
  final String text;
  final KeptReplyState state;

  String get chatId => notificationChatId(payload);

  NotificationActivation get activation => NotificationActivation(
    payload: payload,
    actionId: WeftNotificationActions.reply,
    input: text,
    sendId: sendId,
  );

  KeptReply to(KeptReplyState state, {String? text, String? sendId}) =>
      KeptReply(
        id: id,
        sendId: sendId ?? this.sendId,
        payload: payload,
        text: text ?? this.text,
        state: state,
      );

  String _encode() => jsonEncode({
    'payload': payload.encode(),
    'text': text,
    'sendId': sendId,
    'state': state.name,
  });

  static KeptReply? _decode(String id, String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final payload = NotificationPayload.decode(json['payload'] as String?);
      final state = KeptReplyState.values.asNameMap()[json['state']];
      if (payload == null || state == null) return null;
      return KeptReply(
        id: id,
        sendId: json['sendId'] as String? ?? id,
        payload: payload,
        text: json['text'] as String? ?? '',
        state: state,
      );
    } on Object {
      return null;
    }
  }
}

/// The one owner of a reply's words, from the notification until they are in
/// the send queue or in the chat's composer.
///
/// The words are in exactly one of these at any time: here, in the queue
/// ([taken]) or in the draft ([takeUnsent]). Whoever has the client moves
/// them on, which can be another isolate than the one that kept them; every
/// step is one write that only one of them can make.
class KeptReplies {
  KeptReplies(this._settings);

  final SettingsStore _settings;

  static const _prefix = WeftSettings.keptReplyPrefix;
  static final _random = Random();

  static String newId() =>
      'reply-${DateTime.now().microsecondsSinceEpoch}-'
      '${_random.nextInt(1 << 32).toRadixString(16)}';

  /// The reply [sendId] is all or a part of.
  static String idOf(String sendId) => sendId.split('.').first;

  /// All of them, oldest first.
  List<KeptReply> get all => [
    for (final MapEntry(:key, :value) in _settings.all().entries)
      if (key.startsWith(_prefix))
        ?KeptReply._decode(key.substring(_prefix.length), value),
  ]..sort((a, b) => a.id.compareTo(b.id));

  KeptReply? of(String sendId) {
    final id = idOf(sendId);
    final raw = _settings.getString('$_prefix$id');
    return raw == null ? null : KeptReply._decode(id, raw);
  }

  void keep(NotificationActivation reply, String text) {
    final id = idOf(reply.sendId!);
    _settings.setString(
      '$_prefix$id',
      KeptReply(
        id: id,
        sendId: reply.sendId!,
        payload: reply.payload,
        text: text,
        state: KeptReplyState.going,
      )._encode(),
    );
  }

  /// The message [sendId] is written down, up to [rest].
  void taken(String sendId, {String rest = '', String? restId}) => _change(
    sendId,
    (reply) => rest.isEmpty
        ? reply.to(KeptReplyState.queued, text: '')
        : reply.to(reply.state, text: rest, sendId: restId),
  );

  /// Nobody sends it any more. Nothing changes for words that are elsewhere.
  void giveUp(String sendId) => _change(
    sendId,
    (reply) => reply.state == KeptReplyState.going
        ? reply.to(KeptReplyState.unsent)
        : reply,
  );

  void forget(String sendId) => _settings.remove('$_prefix${idOf(sendId)}');

  /// Moves what was not sent to any of [chatIds] into its draft, below what is
  /// there. Gives what was added; null for nothing.
  String? takeUnsent(Iterable<String> chatIds) {
    final waiting = all.where((r) => _unsentIn(r, chatIds)).toList();
    if (waiting.isEmpty) return null;
    String keyOf(String chatId) => '${StoreSyncLocal.draftPrefix}$chatId';
    return _settings.together(() {
      final words = [
        for (final reply in waiting)
          if (_settings.replace('$_prefix${reply.id}', reply._encode(), null))
            reply.text,
      ].join('\n');
      if (words.isEmpty) return null;
      final key = keyOf(
        chatIds.firstWhere(
          (id) => _settings.getString(keyOf(id)) != null,
          orElse: () => chatIds.first,
        ),
      );
      final before = _settings.getString(key);
      _settings.setString(key, before == null ? words : '$before\n$words');
      return words;
    });
  }

  static bool _unsentIn(KeptReply reply, Iterable<String> chatIds) =>
      reply.state == KeptReplyState.unsent &&
      (chatIds.contains(reply.chatId) ||
          chatIds.contains(reply.payload.roomId));

  /// Again when another isolate changed it in between.
  void _change(String sendId, KeptReply Function(KeptReply) change) {
    final key = '$_prefix${idOf(sendId)}';
    while (true) {
      final raw = _settings.getString(key);
      if (raw == null) return;
      final reply = KeptReply._decode(idOf(sendId), raw);
      if (reply == null) return;
      final next = change(reply)._encode();
      if (next == raw || _settings.replace(key, raw, next)) return;
    }
  }

  /// Marks [sendId] as being sent by this isolate, for as long as the process
  /// lives or until the port is closed with [endGoing].
  static ReceivePort beginGoing(String sendId) {
    final port = ReceivePort();
    final name = _goingName(sendId);
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port.sendPort, name);
    return port;
  }

  static void endGoing(String sendId, ReceivePort port) {
    IsolateNameServer.removePortNameMapping(_goingName(sendId));
    port.close();
  }

  static bool _isGoing(String sendId) =>
      IsolateNameServer.lookupPortByName(_goingName(sendId)) != null;

  static String _goingName(String sendId) => 'weft.reply.${idOf(sendId)}';
}

/// Settles kept replies on the client that is open: those a process left when
/// it ended, and those that wait in the queue until they are out.
class KeptReplySettler {
  KeptReplySettler({
    required this.replies,
    required this.order,
    required this.queue,
    required this.unsent,
    required this.out,
  });

  final KeptReplies replies;
  final SendOrder order;
  final SendQueueSource queue;

  /// Says that a reply was not sent; it is in its chat, one way or another.
  final Future<void> Function(NotificationActivation reply) unsent;

  /// Takes back what was said about a reply that is out by now.
  final Future<void> Function(NotificationActivation reply) out;

  /// For a client that has just opened.
  Future<void> begin() async {
    for (final reply in replies.all) {
      if (reply.state != KeptReplyState.going) continue;
      // Somebody in this process is at it, and says so.
      if (KeptReplies._isGoing(reply.id)) continue;
      final known = await order.knowsSend(reply.chatId, reply.sendId);
      if (known == null) continue;
      if (known) {
        // The process ended between writing it down and saying so.
        replies.taken(reply.sendId);
      } else {
        replies.giveUp(reply.sendId);
        await unsent(reply.activation);
      }
    }
    await settle();
  }

  /// Whenever [queue] changed.
  Future<void> settle() async {
    for (final reply in replies.all) {
      if (reply.state != KeptReplyState.queued) continue;
      final failures = failuresOf(queue, reply.id);
      if (failures.contains(SendFailure.offline)) continue;
      replies.forget(reply.id);
      // Refused, it stands in the chat as a message to send again.
      await (failures.isEmpty ? out : unsent)(reply.activation);
    }
  }

  static Iterable<SendFailure> failuresOf(SendQueueSource queue, String id) =>
      queue.sendFailures.entries
          .where((entry) => KeptReplies.idOf(entry.key) == id)
          .map((entry) => entry.value);
}
