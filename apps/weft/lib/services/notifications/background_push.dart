import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;
import 'dart:isolate';

import 'dart:ui' show DartPluginRegistrant, IsolateNameServer;

import 'package:clock/clock.dart';
import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse;
import 'package:path_provider/path_provider.dart';
import 'package:unifiedpush/unifiedpush.dart';
import 'package:weft_domain/weft_domain.dart' show Chat;
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/billing_providers.dart'
    show kProOwnershipSetting, kSennitAiSubscriptionSetting;
import '../../app/llm_settings.dart' show llmApiKeyOf;
import '../../app/matrix_database_keys.dart';
import '../../app/on_device_llm_providers.dart' show phoneLlm;
import '../../app/l10n_labels.dart';
import '../../app/labels.dart' show kChatLabelsKey, kLabelSchedulesKey;
import '../../app/localisation.dart';

import '../../app/stores.dart';
import '../../data/chat_nicknames.dart';
import '../../data/matrix_chat_repository.dart';
import '../../data/own_presence.dart' show ownPresenceFor;
import '../ai/voice_transcripts.dart' show StoredVoiceTranscripts;
import '../ai/on_device/on_device_llm.dart' show OnDeviceLlm;
import '../ai/on_device/on_device_models.dart' show onDeviceLlmSupported;
import '../billing/entitlements.dart';
import '../bridges/lost_sign_ins.dart';
import '../bridges/sign_in_notices.dart';
import '../call/call_ring_notification.dart';
import '../call/headless_call_ringer.dart';
import '../call/pushed_call.dart';
import '../models/model_installer.dart';
import '../status/status_feed.dart' show isStatusBroadcastChat;
import 'background_actions.dart';
import 'client_lease.dart';
import 'headless_keep_alive.dart';
import 'kept_replies.dart';
import 'notification_actions.dart';
import '../../features/lock/app_lock.dart' show appLockEnabled;
import 'notification_channels.dart' show WeftNotificationActions;
import 'notification_images.dart';
import 'notification_service.dart';
import 'notification_sounds.dart';
import 'reply_not_sent.dart';
import 'reply_reminders.dart';
import 'reply_suggester.dart';
import 'shared_opening.dart';
import 'waiting_pushes.dart';
import '../schedule/scheduled_actions.dart';
import '../backup/backup_service.dart' show kSennitVersion;
import '../diagnostics/debug_log.dart';

/// The headless half of push.
///
/// When a poke arrives and Weft is not running, the UnifiedPush plugin starts
/// the Dart entrypoint with `--unifiedpush-bg` and delivers the message here
/// — no widgets, no `runApp`, no Riverpod. This module boots just enough of
/// the real stack to answer it properly: the stores, the Matrix client from
/// its own database (first sync included, which is what carries the room key
/// an encrypted event needs), the repository for the merge fold, and the same
/// notification pipeline the foreground uses. The result is the identical
/// MessagingStyle notification the user would have gotten with the app open —
/// fetched by event id and decrypted on this device — rather than a blind
/// "new message".
///
/// This is the shape every self-hosted Matrix client has converged on: the
/// OS forbids each app holding its own connection, so ntfy holds the one
/// connection for the whole phone and wakes Weft for seconds at a time. The
/// process is expendable — the OS reaps it when the work is done, and the
/// next poke starts a fresh one.
Future<void> runBackgroundPush() async {
  await UnifiedPush.initialize(
    // Registration belongs to the foreground app; a background process that
    // rewired the pusher on its own would race the settings screen.
    onNewEndpoint: (_, _) async {},
    onRegistrationFailed: (reason, _) async =>
        debugPrint('weft: background push registration failed: $reason'),
    onUnregistered: (_) async {},
    onMessage: _onMessage,
  );
}

/// An FCM poke that arrived with no UI in front — Sennit's gateway, on a
/// store build.
///
/// The plugin runs this in an isolate of its own whether or not the app's
/// process is alive. When it is (the app is in the background, or the daemon
/// runs) the poke is handed to the isolate holding the client, exactly as a
/// notification action is; only a cold start boots the headless stack, the
/// same one UnifiedPush uses.
@pragma('vm:entry-point')
Future<void> runFirebaseBackgroundPush(RemoteMessage message) async {
  final data = Map<String, Object?>.from(message.data);
  if (data.isEmpty) return;
  if (await forwardPush(data)) return;
  DebugLog.install(DebugLogRole.push, version: kSennitVersion);
  await _busyWith(() => _handlePushHere(data));
}

Future<void> _handlePushHere(Map<String, Object?> data) async {
  // Another process has the client, and waiting for it can outlast this one.
  final noted =
      headlessClientElsewhere(_headlessLease) &&
      await _keepForLater(data, quietly: true);
  // That process, or one after it, took it off the list and showed it.
  Future<bool> shownElsewhere() async =>
      noted && !_settledHere.contains(_eventOf(data)) && !await _waits(data);

  final service = await bootWhenKeyAnswers(
    _service,
    silent: () => _indexSilent,
    within: const Duration(seconds: 15),
    // Asked again for as long as a wake-up lasts, with the push written down
    // and announced without a name in the meantime.
    onSilence: () async {
      if (!await shownElsewhere()) await _keepForLater(data);
    },
  );
  if (service == null) {
    if (_indexSilent || await shownElsewhere()) return;
    // Whoever has the client may take it by now.
    final taken = await forwardPush(
      data,
      acceptWithin: const Duration(seconds: 10),
    );
    // Without a failure this device is signed out.
    if (taken || _bootFailure == null) {
      if (noted) await _forget(data);
    } else if (!await shownElsewhere()) {
      await _keepForLater(data);
    }
    return;
  }
  if (await shownElsewhere()) return;
  await _handleBootedPush(service, data);
  // Posting runs through the service's queue and several plugin calls; give
  // it a beat before the platform decides the wake-up is over.
  await Future<void>.delayed(const Duration(seconds: 3));
  // Then the chips: the notification is already up, and this process is
  // reaped once the handler returns. The service gives up on them after its
  // own cap, so this is bounded by it.
  await service.chipsSettled();
}

/// A push on the booted stack: the notification pipeline, then the call
/// ringer for the event it names ([handlePushAndRing]).
///
/// The ringer also follows the client's `onCallEvents`, but the boot's first
/// sync can land before that subscription does, and the push names the event
/// either way. Ringing twice for one call is one ring.
///
/// Last, a bridge saying an account is signed out, which has a notification of
/// its own in place of the message's.
Future<void> _handleBootedPush(
  WeftNotificationService service,
  Map<String, Object?> data,
) async {
  final client = _bootedSession?.client;
  final signIns = _bootedSignIns;
  await handlePushAndRing(
    data,
    handle: (push) async {
      await service.handlePush(push);
      await _settleWaiting(service);
    },
    load: client == null
        ? null
        : (roomId, eventId) async =>
              client.getRoomById(roomId)?.getEventById(eventId),
    ring: (events) => _bootedCallRinger?.onEvents(events),
  );
  if (client == null || signIns == null) return;
  if (await pushedBridgeState(client, data) case final report?) {
    await signIns.report(report);
  }
}

LostSignIns? _bootedSignIns;
StreamSubscription<Object?>? _bootedBridgeStates;
StreamSubscription<Object?>? _bootedSessionStates;

/// Rings for calls while this stack holds the only client; Android only, the
/// one platform where this stack runs with Sennit closed.
HeadlessCallRinger? _bootedCallRinger;
StreamSubscription<Object?>? _bootedCallEvents;

/// The name an isolate with a live client takes pokes under; see
/// [kNotificationActionPortName] for why a second client must never open.
const String kPushPortName = 'weft.push';

/// Takes pokes forwarded by [forwardPush] and hands them to [handle].
///
/// Answers twice: `true` as soon as the poke is taken, and `done` once
/// [handle] has finished with it. The second answer is what lets the sender
/// hold its wake-up open until the work is over; see [forwardPush].
ReceivePort servePushes(
  Future<void> Function(Map<String, Object?> data) handle, {
  String name = kPushPortName,
}) {
  final port = ReceivePort();
  IsolateNameServer.removePortNameMapping(name);
  IsolateNameServer.registerPortWithName(port.sendPort, name);
  port.listen((message) {
    if (message is! List || message.length != 2) return;
    final reply = message[1];
    if (reply is SendPort) reply.send(true);
    final decoded = message[0] is String
        ? jsonDecode(message[0] as String)
        : null;
    if (decoded is! Map) {
      if (reply is SendPort) reply.send(kPushHandled);
      return;
    }
    unawaited(
      handle(decoded.cast<String, Object?>())
          .catchError(
            (Object error) => debugPrint(
              'weft: a forwarded push failed: ${error.runtimeType}',
            ),
          )
          .whenComplete(() {
            if (reply is SendPort) reply.send(kPushHandled);
          }),
    );
  });
  return port;
}

/// What [servePushes] answers once a forwarded poke has been handled.
const String kPushHandled = 'done';

/// Hands [data] to the isolate serving [name]; false when nobody took it.
///
/// Once taken, waits up to [holdFor] for the other isolate to finish with it.
/// The caller is FCM's background handler, and the platform keeps the process
/// awake — and, on Android 15 and later, on the network — only while that
/// handler runs. Returning the moment the poke was taken let the app's
/// isolate be frozen, offline, halfway through the catch-up sync that brings
/// a call invite in, and the phone stayed silent until Sennit was opened.
Future<bool> forwardPush(
  Map<String, Object?> data, {
  String name = kPushPortName,
  Duration acceptWithin = const Duration(seconds: 2),
  Duration holdFor = const Duration(seconds: 20),
}) async {
  final target = IsolateNameServer.lookupPortByName(name);
  if (target == null) return false;
  final replies = ReceivePort();
  final taken = Completer<bool>();
  final handled = Completer<void>();
  final subscription = replies.listen((reply) {
    if (reply == true && !taken.isCompleted) taken.complete(true);
    if (reply == kPushHandled && !handled.isCompleted) handled.complete();
  });
  try {
    target.send([jsonEncode(data), replies.sendPort]);
    final accepted = await taken.future.timeout(
      acceptWithin,
      onTimeout: () => false,
    );
    if (!accepted) return false;
    await handled.future.timeout(holdFor, onTimeout: () {});
    return true;
  } finally {
    await subscription.cancel();
    replies.close();
  }
}

/// The daemon: the same headless stack, kept alive on purpose.
///
/// This is the entrypoint the built-in connection runs — `WeftSyncService`
/// hosts a headless engine started with `--weft-daemon` whenever no UI
/// engine is alive. Booting the stack starts the Matrix sync loop, and the
/// pipeline's sync path posts a full notification for every message from
/// then on; there is nothing more to do than stay alive. The `stop` method
/// is the handover: the activity is starting a real client against the same
/// database, so this one closes first.
///
/// No push wakes this one, so a boot that failed is repeated from here, with
/// growing pauses, until one succeeds or the app takes over. While another
/// client is open an attempt ends before it opens anything.
Future<void> runSyncDaemon({
  @visibleForTesting Duration firstPause = const Duration(seconds: 15),
}) async {
  _isDaemon = true;
  final booting = KeepTrying(
    () async => (await _tryBoot()).up,
    first: firstPause,
    // A slow key store, not a phone that is still locked: the service only
    // starts after the first unlock. It answers soon, as a rule.
    most: () =>
        _indexSilent ? const Duration(minutes: 1) : const Duration(minutes: 5),
  );
  const channel = MethodChannel('com.bostrot.weft/daemon');
  channel.setMethodCallHandler((call) async {
    if (call.method != 'stop') return null;
    booting.stop();
    await _releaseBootedStores();
    return true;
  });
  // Messages that come meanwhile are brought by the first sync.
  await booting.run();
  // Alive until the platform destroys the engine.
  await Completer<void>().future;
}

/// Whether this process is the daemon's, which keeps its client for good. All
/// others open one for a message or an action, and are done with it after.
bool _isDaemon = false;

/// The actions and pushes this process is busy with. A reply among them is
/// lost, or sent again by whoever finds it, when the client closes under it.
int _busy = 0;
Completer<void>? _idle;

Future<T> _busyWith<T>(Future<T> Function() work) async {
  _busy++;
  try {
    return await work();
  } finally {
    if (--_busy == 0) {
      _idle?.complete();
      _idle = null;
    }
  }
}

/// Another headless process wants the client: it gets it when nothing is
/// going on here any more. The daemon keeps its own, and takes the action or
/// the push the other has.
Future<bool> _giveWay() async {
  if (_isDaemon) return !await _boot.isOpen;
  while (_busy > 0) {
    await (_idle ??= Completer<void>()).future;
  }
  await _releaseBootedClient();
  return true;
}

/// A notification action that arrived with no UI to deliver it to.
///
/// `flutter_local_notifications` starts this in an engine of its own for every
/// action that does not open the app: on Android the reply and mark-read
/// buttons — the only two Android Auto and Wear can use — and on iOS every
/// action without the foreground option, which is how a reply typed under a
/// banner or a "Mark read" from the lock screen arrives.
///
/// The work is the same [NotificationActionHandler] the UI uses. What differs
/// is whose client it runs on: the UI isolate's or the daemon's when either is
/// alive in this process ([forwardNotificationAction]), and a headless boot of
/// its own only when neither is — never a second client beside a live one.
/// Nothing new leaves the device: the reply and the read receipt go to the
/// user's own homeserver, exactly as the composer would send them.
@pragma('vm:entry-point')
Future<void> runBackgroundNotificationAction(
  NotificationResponse response,
) async {
  final activation = LocalNotificationSink.activationFor(response);
  if (activation == null || activation.isTap) return;
  DebugLog.install(DebugLogRole.push, version: kSennitVersion);

  final l10n = weftPlatformL10n();
  final title = switch (activation.actionId) {
    WeftNotificationActions.reply => l10n.notificationSendingReply,
    WeftNotificationActions.markRead => l10n.notificationMarkingRead,
    _ => null,
  };
  // Reply and Mark read are what the car and a watch send, with nothing of
  // Sennit on screen; they hold the process up until they are done.
  if (title != null) {
    await keepAliveWhile(
      () => _performAction(activation),
      title: title,
      unprotected: () => _performKept(activation),
    );
  } else {
    await _performAction(activation);
  }
}

/// Performs [activation] in a process Android may end at any moment, which
/// would lose the reply in it without a word. So it is kept until it is known
/// to be out, and a notice says how it stands when that takes long.
Future<NotificationActionResult?> _performKept(
  NotificationActivation activation,
) async {
  final text = replyTextOf(activation);
  if (text == null) return _performAction(activation);
  final reply = NotificationActivation(
    payload: activation.payload,
    actionId: WeftNotificationActions.reply,
    input: text,
    after: activation.after,
    sendId: activation.sendId ?? KeptReplies.newId(),
  );
  final id = reply.sendId!;
  final going = KeptReplies.beginGoing(id);
  final kept = await _keptReplies();
  kept?.keep(reply, text);

  _ReplyNotice? said;
  Future<void> say(_ReplyNotice notice) async {
    if (said == notice) return;
    said = notice;
    await _sayReply(reply, notice);
  }

  // Null once it is out.
  _ReplyNotice? standing() => switch (kept?.of(id)?.state) {
    KeptReplyState.going => _ReplyNotice.open,
    KeptReplyState.queued => _ReplyNotice.waiting,
    KeptReplyState.unsent => _ReplyNotice.notSent,
    null => kept == null ? _ReplyNotice.open : null,
  };
  final started = Stopwatch()..start();
  final watch = Timer.periodic(const Duration(seconds: 1), (_) {
    if (started.elapsed < kUnprotectedReplyNotice) return;
    if (standing() case final notice?) unawaited(say(notice));
  });

  NotificationActionResult? result;
  // Where nobody takes a reply it is said at once.
  var told = false;
  try {
    result = await _performAction(reply);
    told = result == null;
    return result;
  } finally {
    watch.cancel();
    final sent =
        result == NotificationActionResult.replied ||
        result == NotificationActionResult.handedOver;
    if (kept?.of(id)?.state == KeptReplyState.unsent) told = true;
    if (!sent) kept?.giveUp(id);
    KeptReplies.endGoing(id, going);
    final state = kept?.of(id)?.state;
    if (state == KeptReplyState.queued) {
      await say(_ReplyNotice.waiting);
    } else if (sent && state != KeptReplyState.unsent) {
      kept?.forget(id);
      await cancelReplyNotSent(reply);
    } else if (!told) {
      await say(_ReplyNotice.notSent);
    }
  }
}

/// Before Android freezes a process nothing keeps running, which it does
/// after about ten seconds.
const Duration kUnprotectedReplyNotice = Duration(seconds: 6);

/// Null when the settings cannot be opened now.
Future<KeptReplies?> _keptReplies() async {
  try {
    // A key store that does not answer must not hold the reply up.
    final stores = await _stores().timeout(const Duration(seconds: 3));
    return KeptReplies(stores.settings);
  } on Object catch (error) {
    debugPrint('weft: a reply was not kept: ${error.runtimeType}');
    return null;
  }
}

Future<NotificationActionResult?> _performAction(
  NotificationActivation activation,
) => _busyWith(() => _performActionHere(activation));

/// Null when nobody took the action, so it is certain that nothing went.
Future<NotificationActionResult?> _performActionHere(
  NotificationActivation activation,
) async {
  if (await forwardNotificationAction(activation) case final result?) {
    return result;
  }

  // Stopping a reply reminder needs no session: the ledger and the queue are
  // in the settings store. Booting a Matrix client for it would make every
  // tap from the shade a slow one.
  if (activation.actionId == WeftNotificationActions.stopReplyReminder) {
    final result = await stopReplyReminderHeadless(
      activation,
      store: () async => (await _stores()).settings,
    );
    debugPrint('weft: background notification action: ${result.name}');
    return result;
  }
  if (activation.actionId == WeftNotificationActions.neverRemindChat) {
    final result = await neverRemindChatHeadless(
      activation,
      store: () async => (await _stores()).settings,
    );
    debugPrint('weft: background notification action: ${result.name}');
    return result;
  }

  await bootWhenKeyAnswers(
    _service,
    silent: () => _indexSilent,
    within: const Duration(seconds: 45),
  );
  final actions = _bootedActions;
  if (actions == null) {
    // Another client is open but did not take the action in time, or was
    // still starting. Handed over once more and waited on longer, rather than
    // performed on a second client beside it.
    final result = await forwardNotificationAction(
      activation,
      acceptWithin: const Duration(seconds: 10),
    );
    debugPrint('weft: background notification action: ${result?.name}');
    // Nobody took it, so it is certain that it did not go.
    if (result == null) {
      final kept = await _keptReplies();
      if (kept == null) {
        await _sayReply(activation, _ReplyNotice.notSent);
      } else {
        await tellReplyNotSent(activation, kept);
      }
    }
    return result;
  }
  final result = await actions.handle(activation);
  debugPrint('weft: background notification action: ${result.name}');
  return result;
}

/// Keeps the reply in [activation] for its chat and says that it was not sent.
Future<void> tellReplyNotSent(
  NotificationActivation activation,
  KeptReplies kept,
) {
  if (replyTextOf(activation) case final text?) {
    final reply = activation.sendId == null
        ? NotificationActivation(
            payload: activation.payload,
            sendId: KeptReplies.newId(),
          )
        : activation;
    if (kept.of(reply.sendId!) == null) kept.keep(reply, text);
    kept.giveUp(reply.sendId!);
  }
  return _sayReply(activation, _ReplyNotice.notSent);
}

/// How a reply that is not out stands.
enum _ReplyNotice {
  /// Its words are in the chat, to be sent again.
  notSent,

  /// Not in the queue yet. The app finishes it, or has it in the chat.
  open,

  /// In the queue.
  waiting,
}

/// [showReplyNotSent] in the app's language.
Future<void> _sayReply(NotificationActivation activation, _ReplyNotice notice) {
  final l10n = weftPlatformL10n();
  return showReplyNotSent(activation, (
    title: notice == _ReplyNotice.notSent
        ? l10n.replyNotSentNoticeTitle
        : l10n.replyNotYetNoticeTitle,
    body: switch (notice) {
      _ReplyNotice.notSent => l10n.replyNotSentNoticeBody,
      _ReplyNotice.open => l10n.replyOpenNoticeBody,
      _ReplyNotice.waiting => l10n.replyWaitingNoticeBody,
    },
    channel: l10n.notificationChannelOutgoing,
    channelDescription: l10n.notificationChannelOutgoingDescription,
  ));
}

/// Settles what is kept in [replies] on [repository], which has the client,
/// now and whenever its queue changes.
Future<StreamSubscription<Object?>> settleKeptReplies(
  KeptReplies replies,
  MatrixChatRepository repository,
) async {
  final settler = KeptReplySettler(
    replies: replies,
    order: repository,
    queue: repository,
    unsent: (reply) => _sayReply(reply, _ReplyNotice.notSent),
    out: cancelReplyNotSent,
  );
  final changes = repository.sendFailureChanges.listen(
    (_) => unawaited(settler.settle()),
  );
  await settler.begin();
  return changes;
}

/// The session the current background process opened, for the daemon's
/// graceful stop.
WeftMatrixSession? _bootedSession;

/// The chats over it.
MatrixChatRepository? _bootedRepository;

/// The action handler over the booted stack's client; null until it is up.
NotificationActionHandler? _bootedActions;

/// The names the booted stack serves under, given up when it closes.
ClientLease? _headlessLease;
NotificationActionServer? _bootedActionServer;
ReceivePort? _bootedPushPort;

/// Closes the booted stack's client, for the app that is about to open its
/// own (see [kHeadlessClientPortName]) or the daemon's graceful stop. The next
/// poke this process receives boots afresh, or goes to the app.
Future<void> _releaseBootedClient() => _boot.release();

/// Closes whatever [_boot] has open, all of it or as far as it got.
Future<void> _closeBooted() async {
  final session = _bootedSession;
  _bootedSession = null;
  _bootedActions = null;
  await _bootedCallEvents?.cancel();
  _bootedCallEvents = null;
  _bootedCallRinger = null;
  await _bootedBridgeStates?.cancel();
  _bootedBridgeStates = null;
  await _bootedSessionStates?.cancel();
  _bootedSessionStates = null;
  _bootedSignIns = null;
  _bootedActionServer?.close();
  _bootedActionServer = null;
  if (_bootedPushPort case final port?) {
    if (IsolateNameServer.lookupPortByName(kPushPortName) == port.sendPort) {
      IsolateNameServer.removePortNameMapping(kPushPortName);
    }
    port.close();
  }
  _bootedPushPort = null;
  final repository = _bootedRepository;
  _bootedRepository = null;
  // Before the client and the index it writes to: left alone it goes on
  // saving to an index that is closed, or that the app has open by now.
  try {
    await repository?.dispose();
  } on Object catch (error) {
    debugPrint(
      'weft: headless chats did not close cleanly: ${error.runtimeType}',
    );
  }
  try {
    if (session?.isInitialized ?? false) await session!.client.dispose();
  } on Object catch (error) {
    debugPrint(
      'weft: headless client did not close cleanly: ${error.runtimeType}',
    );
  }
  _headlessLease?.close();
  _headlessLease = null;
}

/// The stores, opened once per background process.
final _stores = SharedOpening<WeftStores>(
  open: () {
    DartPluginRegistrant.ensureInitialized();
    _storesLease = serveHeadlessStores(_releaseBootedStores);
    return WeftStores.open();
  },
  close: (stores) async {
    _storesLease?.close();
    _storesLease = null;
    stores?.dispose();
  },
);

ClientLease? _storesLease;

/// What the last boot failed on; null when it did not.
Object? _bootFailure;

/// Whether the last boot ended at a key store that does not answer.
bool get _indexSilent => _bootFailure is IndexKeyUnavailableException;

final _waitingPushes = WaitingPushes(
  words: () => weftPlatformL10n().notificationHiddenPreview,
);

/// The events of the waiting pushes this process has shown.
final _settledHere = <String?>{};

String? _eventOf(Map<String, Object?> data) =>
    MatrixPushPayload.fromJson(data)?.eventId;

/// Writes [data] down for the next boot that comes up; true when it is.
Future<bool> _keepForLater(
  Map<String, Object?> data, {
  bool quietly = false,
}) async {
  try {
    return await _waitingPushes.add(data, quietly: quietly);
  } on Object catch (error) {
    debugPrint('weft: a push was not kept: ${error.runtimeType}');
    return false;
  }
}

Future<bool> _waits(Map<String, Object?> data) async {
  try {
    return await _waitingPushes.holds(data);
  } on Object {
    // Better shown twice than not at all.
    return true;
  }
}

Future<void> _forget(Map<String, Object?> data) async {
  try {
    await _waitingPushes.remove(data);
  } on Object catch (error) {
    debugPrint('weft: a push was not taken off: ${error.runtimeType}');
  }
}

Future<void> _settleWaiting(WeftNotificationService service) =>
    _waitingPushes.settle((push) {
      _settledHere.add(_eventOf(push));
      return service.handlePush(push);
    });

/// Closes the stores, and the client that reads them, for the app that needs
/// the message index to itself (see [releaseHeadlessStores]). The next poke
/// opens both again.
Future<void> _releaseBootedStores() async {
  await _releaseBootedClient();
  await _stores.release();
}

/// [_boot], with null for one that failed.
Future<WeftNotificationService?> _service() async => (await _tryBoot()).service;

/// [_boot], with whether it is up. A device that is signed out is, without a
/// service: there is nothing to try again.
Future<({bool up, WeftNotificationService? service})> _tryBoot() async {
  try {
    final service = await _boot();
    _bootFailure = null;
    return (up: true, service: service);
  } on _ClientElsewhere catch (error) {
    _bootFailure = error;
  } on Object catch (error) {
    _bootFailure = error;
    // Its kind only: a database error can quote what was being written.
    debugPrint(
      _indexSilent
          ? 'weft: background push boot: the key store does not answer'
          : 'weft: background push boot failed: ${error.runtimeType}',
    );
  }
  return (up: false, service: null);
}

/// Makes the Matrix session of a background start in a test, which has no
/// native encryption library, from what the real one is given.
@visibleForTesting
WeftMatrixSession Function({
  required MatrixDatabaseKeyStore databaseKeys,
  required bool mayStartOver,
})?
debugBackgroundSession;

/// The app's client is open, or another headless one that stays, so there is
/// nothing to boot.
class _ClientElsewhere implements Exception {
  const _ClientElsewhere();
}

/// The stack, booted once per background process and shared by every message
/// the process lives long enough to receive. One that did not come up is
/// booted again by the next message.
final _boot = SharedOpening<WeftNotificationService?>(
  open: () async {
    // Never a second client beside the app's: see [kAppClientPortName].
    if (await appClientAlive()) throw const _ClientElsewhere();
    // Claimed before the client opens, so an app starting while this one is
    // still opening waits for it to close rather than opening beside it.
    // Nor a second one beside another headless process's.
    _headlessLease = await claimHeadlessClient(
      _releaseBootedClient,
      giveWay: _giveWay,
    );
    if (_headlessLease == null) throw const _ClientElsewhere();
    // That may have taken a while.
    if (await appClientAlive()) throw const _ClientElsewhere();
    final stores = await _stores();
    final session = (debugBackgroundSession ?? WeftMatrixSession.new)(
      databaseKeys: KeychainMatrixDatabaseKeys(stores.secrets),
      mayStartOver: false,
    );
    // A sync to post a notification is not the user opening Sennit.
    session.syncPresence = ownPresenceFor(
      share: stores.settings.getBool(
        WeftSettings.sharePresence,
        fallback: true,
      ),
      inFront: false,
    );
    _bootedSession = session;
    final state = await session.initialize();
    if (state == WeftSessionState.loggedOut ||
        state == WeftSessionState.softLoggedOut) {
      return null;
    }

    // No search store on purpose: a process that exists to post one
    // notification has no business running the embedding queue.
    final repository = _bootedRepository = MatrixChatRepository(
      session,
      store: stores.identity,
      settings: stores.settings,
      nicknames: ChatNicknames.fromSettings(stores.settings.all()),
    );
    // Same rule as the foreground pipeline: a status broadcast never buzzes.
    Chat? chatForRoom(String roomId) {
      final chat = repository.chatForRoom(roomId);
      if (chat == null || isStatusBroadcastChat(chat)) return null;
      return chat;
    }

    final pipeline = MatrixNotificationPipeline(
      words: () => weftNotifyStringsFrom(weftPlatformL10n()),
      session: MatrixNotificationSession.forClient(
        session.client,
        people: repository.personFor,
      ),
      chatForRoom: chatForRoom,
      policy: () => NotificationPolicy.fromJson(
        stores.settings.getJson(WeftSettings.notifyPolicy),
      ).onClock(clock.now().timeZoneOffset),
      // The same two blobs the UI reads, so a Work chat on a Saturday is as
      // muted here as it is with the app open.
      labels: () => LabelSchedules.fromJson(
        labels: stores.settings.getJson(kChatLabelsKey),
        schedules: stores.settings.getJson(kLabelSchedulesKey),
      ),
      keepArchived: () => stores.settings.getBool(WeftSettings.keepArchived),
    );
    final sounds = await NotificationSoundLibrary.open();
    final service = WeftNotificationService(
      sink: LocalNotificationSink(),
      pipeline: pipeline,
      chatForRoom: chatForRoom,
      // Faces, as the app posts them: most notifications on a store build are
      // posted by this boot, and the car shows the picture as the
      // conversation's.
      avatarLoader: await _avatarLoader(session),
      senderAvatarUrl: (roomId, senderId) =>
          repository.avatarUrlFor(senderId, roomId: roomId),
      // A message deleted while this engine runs — the daemon, or the sync
      // a push boots — leaves the notification it posted, or one an engine
      // before it did.
      redactions: matrixRedactions(session.client),
      // The user's own sound, as the app plays it.
      soundFor: (chatId) => sounds?.resolve(
        NotificationPolicy.fromJson(
          stores.settings.getJson(WeftSettings.notifyPolicy),
        ).soundFor(chatId),
      ),
      // The photo on a photo's notification, as the app shows it.
      imageLoader: await notificationImageLoader(repository.attachmentBytes),
      appLocked: () => appLockEnabled(stores.settings),
    );
    // The same chips the UI engine adds, posted the same way — now, then
    // updated — under the same settings and budgets. On a phone without
    // Google services this boot is what posts nearly every notification, and
    // it used to post them all without chips. No calendar and no notes: both
    // live in the UI engine's providers.
    // The chips' model on the phone, answered here when no UI isolate is
    // alive to: loaded by the first message and kept for the idle time after
    // the last, so a burst — or the next poke while this process lives —
    // reuses it instead of reading a gigabyte from flash again.
    if (onDeviceLlmSupported && OnDeviceLlm.instance == null) {
      OnDeviceLlm.instance = phoneLlm(
        installer: ModelInstaller(),
        settings: () => stores.settings,
      );
    }
    service.suggestReplies = notificationReplySuggester(
      settings: () => stores.settings,
      apiKey: () => llmApiKeyOf(stores),
      proUnlocked: () => ProStatus(
        edition: SennitEdition.current,
        storeBillingPlatform:
            defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS,
        ownership: ProOwnership.fromJson(
          stores.settings.getJson(kProOwnershipSetting),
        ),
        aiSubscription: ProOwnership.fromJson(
          stores.settings.getJson(kSennitAiSubscriptionSetting),
        ),
      ).unlocks(ProFeature.aiReplies),
      serviceChatIds: () => repository.serviceChatIds,
      // Voice notes transcribed earlier read as their words here too.
      voices: () => StoredVoiceTranscripts(
        (eventId, roomId) => stores.transcripts.byEvent(eventId, roomId)?.text,
      ),
    );
    // Actions are served from here too: a reply sent from the car while the
    // daemon is running goes out on the daemon's client, not on a second one.
    final actions = NotificationActionHandler(
      repository: repository,
      // The policy notifier lives in the UI isolate; with no UI, the timed
      // mute is written where it will read it back from.
      muteChat: (chatId, {DateTime? until}) => stores.settings.setJson(
        WeftSettings.notifyPolicy,
        NotificationPolicy.fromJson(
          stores.settings.getJson(WeftSettings.notifyPolicy),
        ).muteChat(chatId, until: until).toJson(),
      ),
      dismiss: service.dismissChat,
      showReply: defaultTargetPlatform == TargetPlatform.android
          ? service.showOwnReply
          : null,
      // The reminder list is the UI isolate's too; noted in the store, it is
      // there when the app next opens.
      remindLater: (chatId, {required roomId, required at}) async {
        final reminder = chatReminder(
          chatId: chatId,
          chatTitle: repository.chatForRoom(roomId)?.title ?? '',
          at: at,
        );
        await ReminderScheduler().remind(
          chatId: chatId,
          title: reminder.title,
          body: reminder.body,
          at: at,
        );
        ReminderList.record(stores.settings, reminder);
      },
      handOver: _performAction,
      kept: KeptReplies(stores.settings),
    );
    _bootedActions = actions;
    _bootedActionServer = NotificationActionServer.serve(
      (activation) => _busyWith(() => actions.handle(activation)),
    );
    _bootedPushPort = servePushes(
      (data) => _busyWith(() => _handleBootedPush(service, data)),
    );
    if (defaultTargetPlatform == TargetPlatform.android) {
      _startCallRinger(session, stores.settings, repository);
    }
    SignInWords signInWords() => signInWordsFrom(weftPlatformL10n());
    // Messengers that lost their sign-in, and Sennit's own session.
    final lost = _bootedSignIns = LostSignIns(
      settings: stores.settings,
      notices: LocalSignInNotices(words: signInWords),
      words: signInWords,
      policy: () => NotificationPolicy.fromJson(
        stores.settings.getJson(WeftSettings.notifyPolicy),
      ).onClock(clock.now().timeZoneOffset),
    );
    _bootedBridgeStates = matrixBridgeStates(
      session.client,
    ).listen((report) => unawaited(lost.report(report)));
    _bootedSessionStates = session.states
        .where((state) => state == WeftSessionState.softLoggedOut)
        .listen((_) => unawaited(lost.sessionEnded()));
    unawaited(lost.resume());
    await service.start();
    await _settleWaiting(service);
    // Ends with the chats.
    unawaited(settleKeptReplies(KeptReplies(stores.settings), repository));
    return service;
  },
  close: (_) => _closeBooted(),
);

/// Starts [_bootedCallRinger] on the booted client.
void _startCallRinger(
  WeftMatrixSession session,
  SettingsStore settings,
  MatrixChatRepository repository,
) {
  final client = session.client;
  final MatrixCallSignalling signalling;
  try {
    signalling = MatrixCallSignalling.forClient(client);
  } on CallSignallingException {
    return;
  }
  final ringer = _bootedCallRinger = HeadlessCallRinger(
    read: signalling.read,
    localUserId: signalling.localUserId,
    settings: settings,
    surface: CallRingNotification(
      callerName: (invite) {
        final chat = repository.chatForRoom(invite.roomId);
        if (chat != null && chat.title.trim().isNotEmpty) return chat.title;
        return client
                .getRoomById(invite.roomId)
                ?.unsafeGetUserFromMemoryOrFallback(invite.callerId)
                .calcDisplayname() ??
            invite.callerId;
      },
      chatId: (invite) =>
          repository.chatForRoom(invite.roomId)?.id ?? invite.roomId,
    ),
  );
  _bootedCallEvents = client.onCallEvents.stream.listen(
    (events) => unawaited(ringer.onEvents(events)),
  );
}

/// The app's avatar cache, read with this session's token; null without a
/// cache directory, which costs faces and nothing else.
Future<NotificationAvatarLoader?> _avatarLoader(
  WeftMatrixSession session,
) async {
  try {
    final avatars = MatrixNotificationAvatars(
      cacheDirectory: Directory(
        '${(await getApplicationCacheDirectory()).path}/notification-avatars',
      ),
      headers: (url) => mediaAuthHeadersFor(session.client, url),
    );
    return avatars.load;
  } on Object catch (error) {
    debugPrint('weft: no notification avatars in the background: $error');
    return null;
  }
}

Future<void> _onMessage(PushMessage message, String _) async {
  Map<String, Object?>? data;
  try {
    final decoded = jsonDecode(utf8.decode(message.content));
    if (decoded is Map) data = decoded.cast<String, Object?>();
  } on Object {
    // Not JSON. Nothing below can act on it.
  }
  if (data case final data?) await _busyWith(() => _handlePushHere(data));
}
