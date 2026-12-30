import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:weft_call/weft_call.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_share/weft_share.dart';

import '../../data/chat_repository.dart';

/// The Dart end of SiriKit messaging on iOS: "Read my messages", "Reply",
/// "Send a message to …" and "Mark as read", on the phone and in CarPlay;
/// "Call Anna on Sennit" and a Sennit call from Recents; and the rows of
/// Sennit's CarPlay lists (`CarPlay.swift`).
///
/// Siri resolves the intent in native code (`SiriIntents.swift`) and asks
/// over `com.bostrot.weft/siri` for the three things only the Matrix side
/// knows: which conversations a spoken name could mean, what is unread, and
/// — once the user has confirmed — to send or to mark read. Sending goes
/// through [ChatRepository.send] and reading through [ChatRepository.markRead],
/// the same calls the composer and the notification actions make, so a reply
/// dictated in the car is encrypted and routed exactly like a typed one, and
/// nothing reaches any server but the user's own homeserver.
///
/// What Siri reads aloud obeys the notification preview setting: with
/// previews off it says who wrote and "New message", never the text —
/// the same thing the lock screen would show.
class SiriMessaging {
  SiriMessaging({
    required ChatRepository repository,
    required List<Chat>? Function() chats,
    required NotificationPolicy Function() policy,
    required WeftNotifyStrings Function() words,
    CallTarget? Function(String chatId)? callTarget,
    Future<bool> Function(CallTarget target, {required bool video})? placeCall,
    MethodChannel channel = const MethodChannel(kSiriChannelName),
  }) : _repository = repository,
       _loadedChats = chats,
       _policy = policy,
       _words = words,
       _callTarget = callTarget,
       _placeCall = placeCall,
       _channel = channel;

  final ChatRepository _repository;

  /// The inbox, or null while it is still loading after a start.
  final List<Chat>? Function() _loadedChats;
  List<Chat> _chats() => _loadedChats() ?? const [];
  final NotificationPolicy Function() _policy;
  final WeftNotifyStrings Function() _words;

  /// Where a call to the conversation would go, or null when it cannot
  /// carry one (`callAvailabilityFor`). Null when calling is not set up.
  final CallTarget? Function(String chatId)? _callTarget;

  /// Places the call, true once it is ringing (`CallService.placeCall`).
  final Future<bool> Function(CallTarget target, {required bool video})?
  _placeCall;
  final MethodChannel _channel;

  /// Takes calls from the native side, then tells it Dart is listening: an
  /// intent that launched the app in the background is held natively until
  /// this arrives.
  Future<void> start() async {
    _channel.setMethodCallHandler(handle);
    try {
      await _channel.invokeMethod<void>('ready');
    } on MissingPluginException {
      // Not iOS, or a build without the channel. Nothing to serve.
    } on PlatformException catch (error) {
      debugPrint('weft: Siri channel did not start: $error');
    }
  }

  @visibleForTesting
  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? (call.arguments as Map).cast<String, Object?>()
        : const <String, Object?>{};
    switch (call.method) {
      case 'recipients':
        final chats = args['callable'] == true
            ? [
                for (final chat in _chats())
                  if (_callTarget?.call(chat.id) != null) chat,
              ]
            : _chats();
        return siriRecipientMatches(chats, args['query'] as String? ?? '');
      case 'unread':
        final chatIds = (args['chatIds'] as List? ?? const [])
            .whereType<String>()
            .toSet();
        return chatIds.isEmpty
            ? siriUnreadMessages(_chats(), _policy(), _words())
            : siriConversationMessages(_chats(), chatIds, _policy(), _words());
      case 'carPlayChats':
        // Null while the inbox loads: "no conversations" would be wrong.
        final chats = _loadedChats();
        if (chats == null) return null;
        return carPlayChatRows(
          chats,
          _policy(),
          _words(),
          callable: (chat) => _callTarget?.call(chat.id) != null,
        );
      case 'startCall':
        final target = siriCallTarget(
          _chats(),
          chatId: args['chatId'] as String?,
          handle: args['handle'] as String?,
          targetOf: (chatId) => _callTarget?.call(chatId),
        );
        final place = _placeCall;
        if (target == null || place == null) return false;
        return place(target, video: args['video'] == true);
      case 'send':
        final chatId = args['chatId'] as String? ?? '';
        final text = (args['text'] as String? ?? '').trim();
        if (chatId.isEmpty || text.isEmpty) return false;
        await _repository.send(chatId, text);
        // Answering is reading, as it is from a notification.
        unawaited(_markReadQuietly(chatId));
        return true;
      case 'markRead':
        final chatIds = (args['chatIds'] as List? ?? const [])
            .whereType<String>();
        for (final chatId in chatIds) {
          await _repository.markRead(chatId);
        }
        return true;
      default:
        throw MissingPluginException('weft: no Siri method ${call.method}');
    }
  }

  Future<void> _markReadQuietly(String chatId) async {
    try {
      await _repository.markRead(chatId);
    } on Object catch (error) {
      debugPrint('weft: $chatId was replied to by Siri but not read: $error');
    }
  }
}

const String kSiriChannelName = 'com.bostrot.weft/siri';

/// Siri's permission for Sennit: `authorized`, `denied`, `restricted` or
/// `notDetermined`. Null where there is no Siri channel.
///
/// Until the user allows it, iOS routes no messaging intent to the app, in the
/// car or anywhere else.
Future<String?> siriAuthorization({
  MethodChannel channel = const MethodChannel(kSiriChannelName),
}) => _askSiri(channel, 'authorizationStatus');

/// Asks for Siri, once: the system's question only appears while the answer is
/// still `notDetermined`. Asked for in the notification settings, by the user's
/// own tap, never at the start.
Future<String?> requestSiriAuthorization({
  MethodChannel channel = const MethodChannel(kSiriChannelName),
}) async {
  if (await siriAuthorization(channel: channel) != 'notDetermined') return null;
  return _askSiri(channel, 'requestAuthorization');
}

Future<String?> _askSiri(MethodChannel channel, String method) async {
  try {
    return await channel.invokeMethod<String>(method);
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    debugPrint('weft: Siri $method failed: $error');
    return null;
  }
}

/// How many conversations Siri offers for one spoken name before it asks
/// the user to say more.
const int kSiriMaxRecipientMatches = kMaxRecipientMatches;

/// How many unread conversations "Read my messages" reads. Siri reads every
/// one it is given, and a long list is a long drive.
const int kSiriMaxUnreadChats = 10;

/// The conversations a spoken [query] could mean, best first, as Siri wants
/// them.
///
/// The matching is `rankMessageRecipients` in `weft_share`, which the Android
/// App Action resolves through too, so a name means the same conversation to
/// Siri, to Gemini and in either car. It leaves out archived chats and chat
/// requests nobody has accepted: replying to a request from the car would
/// accept it without the user ever seeing who it is from.
List<Map<String, Object?>> siriRecipientMatches(
  List<Chat> chats,
  String query,
) => [
  for (final chat in rankMessageRecipients(
    chats,
    query,
    max: kSiriMaxRecipientMatches,
  ))
    {'chatId': chat.id, 'title': chat.title, 'isGroup': chat.isGroup},
];

/// What "Read my messages" reads: the latest message of every unread,
/// unmuted conversation, newest first.
///
/// One message per conversation, with the count beside it, rather than every
/// unread line: Siri reads each item in full, and twelve messages from one
/// group is not what a driver asked for. The body goes through
/// [renderNotificationBody], so it is the notification's own wording — "Photo",
/// "Voice message" — and degrades to the hidden-preview text when the user
/// has turned previews off.
List<Map<String, Object?>> siriUnreadMessages(
  List<Chat> chats,
  NotificationPolicy policy,
  WeftNotifyStrings words,
) {
  final unread =
      [
        for (final chat in chats)
          if (chat.unreadCount > 0 &&
              !chat.muted &&
              !chat.archived &&
              chat.request == null &&
              chat.lastMessage != null &&
              !chat.lastMessage!.isOwn)
            chat,
      ]..sort(
        (a, b) => b.lastMessage!.timestamp.compareTo(a.lastMessage!.timestamp),
      );

  return [
    for (final chat in unread.take(kSiriMaxUnreadChats))
      _siriMessage(chat, policy, words),
  ];
}

/// What Siri reads for conversations it was handed by id — a conversation
/// tapped in CarPlay: the latest message of each, read or not, so tapping a
/// conversation always has something to say. Same shape and wording as
/// [siriUnreadMessages].
List<Map<String, Object?>> siriConversationMessages(
  List<Chat> chats,
  Set<String> chatIds,
  NotificationPolicy policy,
  WeftNotifyStrings words,
) => [
  for (final chat in chats)
    if (chatIds.contains(chat.id) && chat.lastMessage != null)
      _siriMessage(chat, policy, words),
];

Map<String, Object?> _siriMessage(
  Chat chat,
  NotificationPolicy policy,
  WeftNotifyStrings words,
) {
  final message = chat.lastMessage!;
  return {
    'id': message.eventId,
    'chatId': chat.id,
    'title': chat.title,
    'isGroup': chat.isGroup,
    'senderId': message.senderId,
    'senderName': disambiguatedSenderName(
      message,
      withNetwork: false,
      fallbackName: chat.isGroup ? null : chat.title,
    ),
    'text': renderNotificationBody(
      message,
      showPreview: policy.showPreviews,
      words: words,
    ),
    'timestamp': message.timestamp.millisecondsSinceEpoch,
    'unreadCount': chat.unreadCount,
  };
}

/// How many conversations CarPlay lists. Its lists take a dozen or two
/// (`CPListTemplate.maximumItemCount`, which the native side applies too).
const int kCarPlayMaxChats = 24;

/// The rows of CarPlay's Chats and Calls lists: the most recent
/// conversations, newest first, without archived chats and chat requests
/// nobody has accepted (the same ones Siri leaves out).
///
/// The line under each title is the notification's wording, so with
/// previews off the car shows "New message" and never the text.
List<Map<String, Object?>> carPlayChatRows(
  List<Chat> chats,
  NotificationPolicy policy,
  WeftNotifyStrings words, {
  required bool Function(Chat chat) callable,
}) {
  final shown = [
    for (final chat in chats)
      if (!chat.archived && chat.request == null) chat,
  ];
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);
  shown.sort(
    (a, b) => (b.lastMessage?.timestamp ?? epoch).compareTo(
      a.lastMessage?.timestamp ?? epoch,
    ),
  );
  return [
    for (final chat in shown.take(kCarPlayMaxChats))
      {
        'chatId': chat.id,
        'title': chat.title,
        'isGroup': chat.isGroup,
        'unread': chat.unreadCount > 0,
        'muted': chat.muted,
        'callable': callable(chat),
        'text': chat.lastMessage == null
            ? ''
            : renderNotificationBody(
                chat.lastMessage!,
                showPreview: policy.showPreviews,
                words: words,
              ),
        if (chat.lastMessage != null)
          'timestamp': chat.lastMessage!.timestamp.millisecondsSinceEpoch,
      },
  ];
}

/// The call a Siri or CarPlay request means: the conversation [chatId], or
/// else the one-to-one conversation with the person whose Matrix id is
/// [handle] — what a Sennit call in the Phone app's Recents carries, since
/// that is the handle CallKit was given. Null when neither can carry a call.
CallTarget? siriCallTarget(
  List<Chat> chats, {
  required CallTarget? Function(String chatId) targetOf,
  String? chatId,
  String? handle,
}) {
  if (chatId != null && chatId.isNotEmpty) {
    final target = targetOf(chatId);
    if (target != null) return target;
  }
  if (handle == null || handle.isEmpty) return null;
  for (final chat in chats) {
    if (chat.archived || chat.isGroup) continue;
    final target = targetOf(chat.id);
    if (target?.peer.matrixUserId == handle) return target;
  }
  return null;
}
