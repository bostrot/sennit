import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

/// The bot of a connected network, and what the extension says when the
/// network signs an account out.
@immutable
class ShareBot {
  const ShareBot({
    required this.network,
    required this.title,
    required this.body,
    required this.bodyAccount,
    required this.phoneAwayTitle,
    required this.phoneAwayBody,
    required this.phoneAwayBodyAccount,
    this.accounts = const [],
    this.off = false,
  });

  /// What stands for the account in [bodyAccount].
  static const String accountMark = '\uFFFC';

  final ChatNetwork network;
  final String title;
  final String body;

  /// [body] for one of several accounts, with [accountMark] in it.
  final String bodyAccount;

  /// The same three for the warning before it: the app on the phone has not
  /// been opened for long.
  final String phoneAwayTitle;
  final String phoneAwayBody;
  final String phoneAwayBodyAccount;
  final List<String> accounts;

  /// The user switched the network's notifications off.
  final bool off;

  Map<String, Object?> toJson() => {
    'network': network.id,
    'title': title,
    'body': body,
    'bodyAccount': bodyAccount,
    'awayTitle': phoneAwayTitle,
    'awayBody': phoneAwayBody,
    'awayBodyAccount': phoneAwayBodyAccount,
    'accounts': accounts,
    if (off) 'off': true,
  };
}

/// Where the iOS notification service extension's share goes:
/// `com.bostrot.weft/notification_share`, `ios/Runner/NotificationShareChannel.swift`.
abstract interface class NotificationShareGateway {
  Future<bool> setSession({
    required String homeserver,
    required String userId,
    required String accessToken,
  });
  Future<bool> setDirectory(String json);
  Future<bool> setKeys(String json);
  Future<void> clear();
}

class WeftNotificationShareChannel implements NotificationShareGateway {
  WeftNotificationShareChannel({@visibleForTesting MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('com.bostrot.weft/notification_share');

  final MethodChannel _channel;

  @override
  Future<bool> setSession({
    required String homeserver,
    required String userId,
    required String accessToken,
  }) async =>
      await _invoke<bool>('setSession', {
        'homeserver': homeserver,
        'userId': userId,
        'accessToken': accessToken,
      }) ??
      false;

  @override
  Future<bool> setDirectory(String json) async =>
      await _invoke<bool>('setDirectory', {'json': json}) ?? false;

  @override
  Future<bool> setKeys(String json) async =>
      await _invoke<bool>('setKeys', {'json': json}) ?? false;

  @override
  Future<void> clear() => _invoke<void>('clear');

  /// [method], or null where the platform has nothing to answer with: every
  /// platform but iOS, a widget test, a build without the entitlements.
  Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('weft: notification share $method refused: $error');
      return null;
    }
  }
}

/// What the extension reads to title and word a notification: each room the
/// inbox lists, under the chat it belongs to, plus the preview setting and the
/// labels in the app's language.
///
/// The shape is `WeftNotificationShare.Directory` in
/// `ios/NotificationService/Core/NotificationShare.swift`; the two are kept in
/// step by the test beside this file.
///
/// A room is keyed by its id and points at [Chat.id], which is what makes a
/// merged contact's legs one thread on iOS as on Android
/// (`notificationGroupKey`). The picture is [Chat.avatarUrl], already the
/// homeserver thumbnail the inbox draws.
///
/// [showImages] lets a photo's notification show the photo: the app passes
/// previews on and the app lock off, as Android's `notificationShowsImage`.
///
/// [quietArchived] is "Keep chats archived": a push for an archived chat is
/// then not shown.
///
/// [soundFor] names the sound file a chat plays, one the user picked and
/// that is in the App Group's `Library/Sounds`; null for the default. The
/// extension names it on the notification it shows.
///
/// [muteFor] is the mute a chat's leg has on this device alone, which the
/// homeserver pushes in spite of; the extension keeps those pushes quiet.
/// [quiet] is the main switch and quiet hours, and [bypassesQuiet] the chats
/// quiet hours do not hold for. [ownNames] is what the user is called, for
/// telling a mention that gets through any of these, and is asked only when
/// one can.
///
/// [bots] are the networks' bots by user id, whose reports of a lost sign-in
/// the extension words itself.
///
/// [people] are the merged contacts by account, which is who a message in a
/// group is said to be from.
Map<String, Object?> notificationShareDirectory({
  required Iterable<Chat> chats,
  required bool showPreviews,
  required WeftNotifyStrings words,
  bool showImages = false,
  bool quietArchived = false,
  String? Function(String chatId)? soundFor,
  DeviceMute? Function(Chat chat, ChatSource source)? muteFor,
  DeviceQuiet quiet = const DeviceQuiet(),
  bool Function(String chatId)? bypassesQuiet,
  Set<String> Function()? ownNames,
  Map<String, ShareBot> bots = const {},
  Map<String, KnownPerson> people = const {},
}) {
  var mentionsMatter = quiet.heedsMentions;
  Map<String, Object?>? muteOf(Chat chat, ChatSource source) {
    final mute = muteFor?.call(chat, source);
    if (mute?.heedsMentions ?? false) mentionsMatter = true;
    return mute?.toJson();
  }

  final rooms = {
    for (final chat in chats)
      for (final source in chat.sources)
        source.roomId: {
          'chat': chat.id,
          'title': chat.title,
          if (chat.avatarUrl case final avatar? when avatar.isNotEmpty)
            'avatar': avatar,
          'group': chat.isGroup,
          if (quietArchived && chat.archived) 'quiet': true,
          'sound': ?soundFor?.call(chat.id),
          'mute': ?muteOf(chat, source),
          if (bypassesQuiet?.call(chat.id) ?? false) 'bypassQuiet': true,
        },
  };
  return {
    'showPreviews': showPreviews,
    'showImages': showPreviews && showImages,
    'labels': {
      'hiddenPreview': words.hiddenPreview,
      'image': words.messageKind(MessageKind.image),
      'video': words.messageKind(MessageKind.video),
      'audio': words.messageKind(MessageKind.audio),
      'voice': words.messageKind(MessageKind.voice),
      'file': words.messageKind(MessageKind.file),
      'location': words.messageKind(MessageKind.location),
      'sticker': words.messageKind(MessageKind.sticker),
      'poll': words.messageKind(MessageKind.poll),
    },
    'rooms': rooms,
    ...quiet.toJson(),
    if (mentionsMatter && ownNames != null)
      'names': ownNames().toList()..sort(),
    if (bots.isNotEmpty)
      'bots': {
        for (final id in bots.keys.toList()..sort()) id: bots[id]!.toJson(),
      },
    if (people.isNotEmpty)
      'people': {
        for (final id in people.keys.toList()..sort())
          id: {'name': people[id]!.name, 'avatar': ?people[id]!.avatarUrl},
      },
  };
}

/// Keeps the iOS notification service extension supplied: the account it
/// fetches events with, the room directory it titles notifications from, and
/// the room keys it decrypts with.
///
/// Every write is skipped when it would write what is already there, so
/// calling this on every inbox tick costs a JSON encode and a string compare.
/// Room keys are exported at most once per [keyInterval]: listing them is a
/// database read of every key this device has, cheap once and not on every
/// message.
class NotificationShareWriter {
  NotificationShareWriter({
    required NotificationShareGateway gateway,
    required Future<Map<String, PushRoomKey>> Function(
      Set<String> rooms,
      Map<String, PushRoomKey> previous,
    )
    exportKeys,
    this.keyInterval = const Duration(seconds: 30),
  }) : _gateway = gateway,
       _exportKeys = exportKeys;

  final NotificationShareGateway _gateway;
  final Future<Map<String, PushRoomKey>> Function(
    Set<String> rooms,
    Map<String, PushRoomKey> previous,
  )
  _exportKeys;
  final Duration keyInterval;

  /// What the extension holds, as last written; null when it holds nothing
  /// this writer knows of.
  String? _session;
  String? _directory;
  String? _keysJson;
  Map<String, PushRoomKey> _keys = const {};
  Set<String> _rooms = const {};

  DateTime? _keysAt;
  Timer? _keysTimer;
  Future<void>? _keysRun;
  bool _keysAgain = false;

  /// The account the extension fetches with. A new token — a refresh, a new
  /// sign-in — is written as it arrives; the files follow it, because a
  /// different account starts over with a new file key.
  Future<void> setSession({
    required String homeserver,
    required String userId,
    required String accessToken,
  }) async {
    final key = '$homeserver\n$userId\n$accessToken';
    if (key == _session) return;
    final ok = await _gateway.setSession(
      homeserver: homeserver,
      userId: userId,
      accessToken: accessToken,
    );
    if (!ok) return;
    final sameAccount = _session?.split('\n')[1] == userId;
    _session = key;
    if (!sameAccount) {
      // Sealed for nobody yet: write both again.
      _directory = null;
      _keysJson = null;
      _keys = const {};
    }
  }

  /// The inbox as it is now. Writes the directory when it changed, and asks
  /// for a key export.
  Future<void> refresh({
    required Iterable<Chat> chats,
    required bool showPreviews,
    required WeftNotifyStrings words,
    bool showImages = false,
    bool quietArchived = false,
    String? Function(String chatId)? soundFor,
    DeviceMute? Function(Chat chat, ChatSource source)? muteFor,
    DeviceQuiet quiet = const DeviceQuiet(),
    bool Function(String chatId)? bypassesQuiet,
    Set<String> Function()? ownNames,
    Map<String, ShareBot> bots = const {},
    Set<String> botRooms = const {},
    Map<String, KnownPerson> people = const {},
  }) async {
    if (_session == null) return;
    final chatList = chats.toList();
    _rooms = {
      for (final chat in chatList)
        for (final source in chat.sources) source.roomId,
      ...botRooms,
    };
    final json = jsonEncode(
      notificationShareDirectory(
        chats: chatList,
        showPreviews: showPreviews,
        words: words,
        showImages: showImages,
        quietArchived: quietArchived,
        soundFor: soundFor,
        muteFor: muteFor,
        quiet: quiet,
        bypassesQuiet: bypassesQuiet,
        ownNames: ownNames,
        bots: bots,
        people: people,
      ),
    );
    if (json != _directory && await _gateway.setDirectory(json)) {
      _directory = json;
    }
    scheduleKeyExport();
  }

  /// Exports the room keys now, or once [keyInterval] has passed since the
  /// last export; a call during an export runs one more after it.
  void scheduleKeyExport() {
    if (_session == null || _rooms.isEmpty) return;
    if (_keysRun != null) {
      _keysAgain = true;
      return;
    }
    if (_keysTimer != null) return;
    final last = _keysAt;
    final wait = last == null
        ? Duration.zero
        : keyInterval - clock.now().difference(last);
    if (wait <= Duration.zero) {
      unawaited(_runKeys());
    } else {
      _keysTimer = Timer(wait, () {
        _keysTimer = null;
        unawaited(_runKeys());
      });
    }
  }

  Future<void> _runKeys() {
    return _keysRun ??= () async {
      try {
        _keysAt = clock.now();
        final keys = await _exportKeys(_rooms, _keys);
        final json = jsonEncode({
          'keys': {
            for (final entry in keys.entries) entry.key: entry.value.toJson(),
          },
        });
        if (_session != null &&
            json != _keysJson &&
            await _gateway.setKeys(json)) {
          _keysJson = json;
          _keys = keys;
        }
      } catch (error) {
        debugPrint('weft: room keys for notifications not exported: $error');
      } finally {
        _keysRun = null;
        if (_keysAgain) {
          _keysAgain = false;
          scheduleKeyExport();
        }
      }
    }();
  }

  /// Signed out: the extension is left with nothing.
  Future<void> clear() async {
    _keysTimer?.cancel();
    _keysTimer = null;
    _keysAgain = false;
    _session = null;
    _directory = null;
    _keysJson = null;
    _keys = const {};
    _rooms = const {};
    await _gateway.clear();
  }
}
