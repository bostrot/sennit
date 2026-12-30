import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:weft_domain/weft_domain.dart';

import 'notification_channels.dart';

/// A button pressed on a push, as `PushActions.swift` wrote it down before
/// anything else happened.
@immutable
class PushAction {
  const PushAction({
    required this.id,
    required this.actionId,
    required this.roomId,
    required this.eventId,
    required this.pressedAt,
    this.text = '',
  });

  /// Null for anything that is not one.
  static PushAction? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final actionId = raw['action'];
    final roomId = raw['roomId'];
    final at = raw['at'];
    if (id is! String || id.isEmpty) return null;
    if (actionId is! String || roomId is! String || at is! int) return null;
    return PushAction(
      id: id,
      actionId: actionId,
      roomId: roomId,
      eventId: raw['eventId'] as String? ?? '',
      text: raw['text'] as String? ?? '',
      pressedAt: DateTime.fromMillisecondsSinceEpoch(at),
    );
  }

  /// Made once, when it was pressed. A reply is sent under it, so the server
  /// and this device both recognise a second attempt.
  final String id;

  /// One of [WeftNotificationActions].
  final String actionId;
  final String roomId;
  final String eventId;

  /// What was typed. Never in a log.
  final String text;
  final DateTime pressedAt;

  @override
  String toString() => 'PushAction($actionId, ${text.length} chars)';
}

/// The native end: keeps the presses until they are settled.
abstract interface class PushActionGateway {
  /// Everything not settled, oldest first. [onPressed] hears of more.
  Future<List<PushAction>> pending(void Function() onPressed);

  /// [id] needs nothing more from here. Not [sent]: a reply that the chat now
  /// shows as unsent, of which the user is told by a notification.
  Future<void> settled(String id, {bool sent = true});

  /// Signed out: forgets everything.
  Future<void> clear();
}

/// `com.bostrot.weft/push_actions`; iOS only, nothing elsewhere.
class PushActionChannel implements PushActionGateway {
  const PushActionChannel([
    this._channel = const MethodChannel('com.bostrot.weft/push_actions'),
  ]);

  final MethodChannel _channel;

  @override
  Future<List<PushAction>> pending(void Function() onPressed) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pressed') onPressed();
    });
    final list = await _ask<List<Object?>>('pending');
    return [for (final raw in list ?? const []) ?PushAction.fromMap(raw)];
  }

  @override
  Future<void> settled(String id, {bool sent = true}) =>
      _ask<void>('settled', {'id': id, 'sent': sent});

  @override
  Future<void> clear() => _ask<void>('clear');

  Future<T?> _ask<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('weft: push actions: $method failed (${error.code})');
      return null;
    }
  }
}

/// How long after the press the whole chat is marked read, every network of a
/// merged contact included. Later there may be messages in it the user has
/// not seen, and only the one on the push is.
const Duration kPushActionFresh = Duration(minutes: 2);

/// How long a button that could not be done is tried again. A reply is kept
/// for as long as it takes.
const Duration kPushActionTries = Duration(days: 1);

/// Does what the buttons on a push say.
///
/// Each press is on disk before Dart hears of it and is settled only when it
/// is done, so a run that is cut off is repeated by the next one. That is
/// safe for every button: marking read, muting and reminding say the same
/// thing twice, and [sendOnce] does not send twice.
class PushActionRunner {
  PushActionRunner({
    required PushActionGateway gateway,
    required this.chatForRoom,
    required this.caughtUp,
    required this.sendOnce,
    required this.markReadUpTo,
    required this.markRead,
    required this.mute,
    required this.remind,
    required this.keepUnsent,
  }) : _gateway = gateway;

  final PushActionGateway _gateway;

  final Chat? Function(String roomId) chatForRoom;

  /// Waits a moment for the first sync: after a start the chats and the keys
  /// of the people in them are those of last time. False when it did not come.
  final Future<bool> Function() caughtUp;

  /// `OnceSender.sendOnce` and `OnceSender.markReadUpTo`.
  final Future<bool> Function(String chatId, String text, {required String id})
  sendOnce;
  final Future<void> Function(String roomId, String eventId) markReadUpTo;

  final Future<void> Function(String chatId) markRead;
  final void Function(String chatId, DateTime until) mute;
  final Future<void> Function(Chat chat, DateTime at) remind;

  /// Takes a reply that cannot go to its chat as it is, and keeps it where
  /// the user finds it: the list of messages to send later. [chat] is null
  /// when there is none any more.
  final void Function(PushAction action, Chat? chat) keepUnsent;

  /// The rooms somebody is at work in, and what is done already: a press can
  /// be read from disk again while it is being settled.
  final Set<String> _busy = {};
  final Set<String> _done = {};
  bool _again = false;
  bool _left = false;
  bool _stopped = false;
  DateTime? _lastRun;

  /// Does everything not done yet: at the start, for each press, and when
  /// the app comes to the front.
  ///
  /// Side by side for different rooms: one that cannot be reached must not use
  /// up the seconds iOS gives the next. In order within a room.
  Future<void> run() async {
    if (_stopped) return;
    _lastRun = clock.now();
    _left = false;
    if ((await _gateway.pending(() => unawaited(run()))).isEmpty) return;
    final current = await caughtUp();
    // Asked again: the wait was long enough for another run to do some.
    final byRoom = <String, List<PushAction>>{};
    for (final action in await _gateway.pending(() => unawaited(run()))) {
      (byRoom[action.roomId] ??= []).add(action);
    }
    await Future.wait([
      for (final MapEntry(key: room, value: actions) in byRoom.entries)
        if (_busy.contains(room))
          Future.sync(() => _again = true)
        else
          _inRoom(room, actions, current: current),
    ]);
    if (_again && _busy.isEmpty) {
      _again = false;
      await run();
    }
  }

  /// [run], for signals that come often: only when something is left to do,
  /// and not over and over.
  Future<void> retry() async {
    final last = _lastRun;
    if (!_left || last == null) return;
    if (clock.now().difference(last) < const Duration(seconds: 15)) return;
    await run();
  }

  Future<void> _inRoom(
    String room,
    List<PushAction> actions, {
    required bool current,
  }) async {
    _busy.add(room);
    try {
      for (final action in actions) {
        if (_stopped) return;
        if (!_done.contains(action.id)) await _do(action, current: current);
      }
    } finally {
      _busy.remove(room);
    }
  }

  Future<void> _settle(PushAction action, {bool sent = true}) {
    _done.add(action.id);
    return _gateway.settled(action.id, sent: sent);
  }

  /// No more from this runner; what is written down stays.
  void stop() => _stopped = true;

  Future<void> _do(PushAction action, {required bool current}) async {
    try {
      final chat = chatForRoom(action.roomId);
      // Not here yet, perhaps: a first message can be the push itself.
      if (chat == null && !current) {
        _left = true;
        return;
      }
      if (action.actionId == WeftNotificationActions.reply) {
        await _reply(action, chat);
      } else {
        await _press(action, chat);
        await _settle(action);
      }
    } on Object catch (error) {
      debugPrint('weft: a push button was not done (${error.runtimeType})');
      final old = clock.now().difference(action.pressedAt) > kPushActionTries;
      if (old && action.actionId != WeftNotificationActions.reply) {
        await _settle(action);
      } else {
        _left = true;
      }
    }
  }

  Future<void> _reply(PushAction action, Chat? chat) async {
    final text = action.text.trim();
    if (text.isEmpty) return _settle(action);
    if (chat == null || chat.sendNetwork == ChatNetwork.sms) {
      keepUnsent(action, chat);
      return _settle(action);
    }
    final sent = await sendOnce(chat.id, text, id: action.id);
    if (sent) {
      // Answering is reading. Before it is settled, for iOS stops the app
      // right after that; the answer went, so this may fail.
      try {
        await _read(action, chat).timeout(const Duration(seconds: 8));
      } on Object catch (error) {
        debugPrint('weft: replied but not marked read (${error.runtimeType})');
      }
    }
    await _settle(action, sent: sent);
  }

  Future<void> _press(PushAction action, Chat? chat) async {
    if (chat == null) return;
    final at = action.pressedAt;
    switch (action.actionId) {
      case WeftNotificationActions.markRead:
        await _read(action, chat);
      case WeftNotificationActions.muteForAnHour:
        final until = at.add(kMuteForAnHour);
        if (until.isAfter(clock.now())) mute(chat.id, until);
      case WeftNotificationActions.remindInAnHour:
        await _remind(chat, at.add(const Duration(hours: 1)));
      case WeftNotificationActions.remindTonight:
        await _remind(chat, remindTonightAt(at));
      default:
        // A button of a newer build.
        break;
    }
  }

  Future<void> _remind(Chat chat, DateTime at) {
    final soon = clock.now().add(const Duration(seconds: 5));
    return remind(chat, at.isAfter(soon) ? at : soon);
  }

  Future<void> _read(PushAction action, Chat chat) async {
    if (action.eventId.isNotEmpty) {
      await markReadUpTo(action.roomId, action.eventId);
    }
    if (clock.now().difference(action.pressedAt) < kPushActionFresh) {
      await markRead(chat.id);
    }
  }
}
