import 'dart:async';

import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_matrix/weft_matrix.dart' show bridgeStateEventTypes;

/// The chat with a bridge bot, over a real Matrix room.
///
/// What [BridgeCommandClient] types and reads. Messages are sent exactly as
/// given — no Markdown, no `/command` parsing — because what goes in here is a
/// phone number, a code or a token, and the SDK's helpful rewriting of
/// `_underscores_` or a leading slash would hand the bot something the person
/// never typed.
class MatrixBotChannel implements BridgeBotChannel {
  MatrixBotChannel({
    required sdk.Client client,
    required this.botUserId,
    this.joinTimeout = const Duration(seconds: 15),
  }) : _client = client;

  final sdk.Client _client;
  final String botUserId;

  /// How long to give the bot to accept the invitation to a new chat.
  final Duration joinTimeout;

  String? _roomId;
  StreamSubscription<sdk.Event>? _subscription;
  final _messages = StreamController<BotMessage>.broadcast();

  @override
  Future<bool> exists() async => _existingRoomId() != null;

  /// The management chat, when there already is one; see
  /// [bridgeManagementRoomId].
  String? _existingRoomId() => bridgeManagementRoomId(_client, botUserId);

  @override
  Future<void> open() async {
    if (_roomId != null && _client.getRoomById(_roomId!) != null) return;
    final roomId =
        _existingRoomId() ??
        // Not the SDK's own lookup, which would hand back the very portal
        // [bridgeManagementRoomId] turned down.
        await _client.startDirectChat(botUserId, skipExistingChat: true);
    // A freshly created chat reaches the local room list with the next sync.
    for (var i = 0; i < 40 && _client.getRoomById(roomId) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await _botJoined(roomId);
    _roomId = roomId;
    _listen();
  }

  /// Waits while the bot is invited and has not joined: it never sees what is
  /// written before that. Gives up after [joinTimeout], and leaves it to the
  /// missing reply to say that the bot is not there.
  Future<void> _botJoined(String roomId) async {
    final waited = Stopwatch()..start();
    while (waited.elapsed < joinTimeout) {
      final bot = await _client
          .getRoomById(roomId)
          ?.requestUser(botUserId, ignoreErrors: true, requestProfile: false);
      if (bot?.membership != sdk.Membership.invite) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  void _listen() {
    _subscription ??= _client.onTimelineEvent.stream.listen((event) {
      if (event.roomId != _roomId || event.senderId != botUserId) return;
      if (event.type == sdk.EventTypes.Encrypted) {
        unawaited(_decryptLater(event));
        return;
      }
      _deliver(event);
    });
  }

  /// Event ids already handed on, because the SDK reports one event more
  /// than once — sent, synced, decrypted — and the bot's answer must be read
  /// once.
  final Set<String> _delivered = {};

  void _deliver(sdk.Event event) {
    if (!_delivered.add(event.eventId)) return;
    final message = _toMessage(event);
    if (message != null && !_messages.isClosed) _messages.add(message);
  }

  /// A bot reply that arrived before its key.
  ///
  /// The chat with a bridge bot is encrypted from its first message, and the
  /// bot's first reply in a new chat routinely beats the key it was encrypted
  /// with: the SDK hands it on still encrypted and never mentions it again.
  /// Read as nothing, that reply was a sign-in that waited for an answer the
  /// bot had already given. So it is tried again while the key arrives.
  Future<void> _decryptLater(sdk.Event event) async {
    final encryption = _client.encryption;
    if (encryption == null) return;
    for (var attempt = 0; attempt < 20; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_messages.isClosed || _delivered.contains(event.eventId)) return;
      final decrypted = await encryption.decryptRoomEvent(event);
      if (decrypted.type != sdk.EventTypes.Encrypted) {
        _deliver(decrypted);
        return;
      }
    }
  }

  static BotMessage? _toMessage(sdk.Event event) {
    if (event.type == sdk.EventTypes.Redaction) {
      final redacts = event.redacts ?? event.content['redacts'] as String?;
      return redacts == null
          ? null
          : BotMessage(eventId: event.eventId, redacts: redacts);
    }
    if (event.type != sdk.EventTypes.Message) return null;

    final isEdit = event.relationshipType == sdk.RelationshipTypes.edit;
    final content = isEdit && event.content['m.new_content'] is Map
        ? (event.content['m.new_content'] as Map).cast<String, Object?>()
        : event.content;
    return BotMessage(
      eventId: event.eventId,
      body: content['body'] as String? ?? '',
      formattedBody: content['formatted_body'] as String?,
      isImage: content['msgtype'] == sdk.MessageTypes.Image,
      replaces: isEdit ? event.relationshipEventId : null,
    );
  }

  @override
  Future<void> send(String text) async {
    await open();
    final room = _client.getRoomById(_roomId!);
    if (room == null) {
      throw StateError('The chat with $botUserId is not available.');
    }
    // Listening before sending: a fast bot answers before the send returns.
    _listen();
    await room.sendTextEvent(
      text,
      parseMarkdown: false,
      parseCommands: false,
      addMentions: false,
    );
  }

  @override
  Stream<BotMessage> get messages {
    _listen();
    return _messages.stream;
  }

  @override
  Future<void> close() async {
    await _subscription?.cancel();
    _subscription = null;
    await _messages.close();
  }
}

/// The user's chat with the bridge bot [botUserId], or null when there is
/// none yet.
///
/// Only a room with nobody in it but the user and the bot, and without the
/// bridge state every portal carries. `m.direct` alone is not enough: a bridge
/// creates each contact's chat by having its bot invite the user as to a
/// direct chat, and joining such an invite records the contact's chat in
/// `m.direct` under the bot. Trusting that, the sign-in flow and the bot chat
/// typed `login`, phone numbers and codes into a contact's chat, and the
/// bridge passed them on to the contact as messages.
String? bridgeManagementRoomId(sdk.Client client, String botUserId) {
  bool isManagementRoom(sdk.Room? room, {required bool botMustBeJoined}) {
    if (room == null || room.membership != sdk.Membership.join) return false;
    if (room.isSpace) return false;
    for (final type in bridgeStateEventTypes) {
      if (room.states[type]?.isNotEmpty ?? false) return false;
    }
    final summary = room.summary;
    final joined = summary.mJoinedMemberCount;
    final invited = summary.mInvitedMemberCount ?? 0;
    if (joined != null && joined + invited > 2) return false;
    final members =
        room.states[sdk.EventTypes.RoomMember] ??
        const <String, sdk.StrippedStateEvent>{};
    for (final member in members.values) {
      final id = member.stateKey;
      if (id == client.userID || id == botUserId) continue;
      final membership = member.content['membership'];
      if (membership == 'join' || membership == 'invite') return false;
    }
    // `m.direct` already names the bot, whose membership may not have
    // loaded; a room found by scanning has only its membership to go by.
    final bot = members[botUserId]?.content['membership'];
    if (bot == 'join') return true;
    return !botMustBeJoined && (bot == null || bot == 'invite');
  }

  // `m.direct` first, which is where a chat Sennit or another client opened
  // is recorded; the most recently active, as the SDK picks.
  final direct = <sdk.Room>[
    for (final id in client.directChats[botUserId] ?? const <String>[])
      if (client.getRoomById(id) case final room?
          when isManagementRoom(room, botMustBeJoined: false))
        room,
  ];
  if (direct.isNotEmpty) {
    DateTime last(sdk.Room room) =>
        room.lastEvent?.originServerTs ?? DateTime(0);
    direct.sort((a, b) => last(b).compareTo(last(a)));
    return direct.first.id;
  }
  // Then any room of just the user and the bot, which is what a
  // bridge-created management room looks like before anyone marked it as
  // direct.
  for (final room in client.rooms) {
    if (isManagementRoom(room, botMustBeJoined: true)) return room.id;
  }
  return null;
}
