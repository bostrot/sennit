import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/separated_cleanup.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart' show bridgeIdentifiersKey;
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart'
    show IdentityStore, SettingsStore, WeftDatabase;

/// An account with a bridged Signal group, and chats with one of its members
/// on several networks: all invented, all offline.
///
/// Mara is in the group as [maraSignal], the stand-in the bridge made for
/// them, or as [maraMatrix], their own Matrix account, which the bridge uses
/// instead once they connect Signal on the same server.
const me = '@me:example.org';
const maraMatrix = '@marasample:example.org';
const maraWhatsApp = '@whatsapp_4915100012345:example.org';
const maraSignal = '@signal_0a1b2c3d:example.org';
const maraSecondSignal = '@signal_4e5f6a7b:example.org';
const tilman = '@signal_11111111:example.org';
const tilmanLong = '@signal_22222222:example.org';
const unknown = '@signal_33333333:example.org';
const jule = '@signal_44444444:example.org';
const signalBot = '@signalbot:example.org';

const groupRoom = '!garden:example.org';
const maraMatrixRoom = '!dm-matrix:example.org';
const maraWhatsAppRoom = '!dm-whatsapp:example.org';
const maraSignalRoom = '!dm-signal:example.org';

class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(super.clientName, {required super.database, super.httpClient})
    : super(
        // Kept loaded for every room, as the app does.
        importantStateEvents: {'m.bridge', 'uk.half-shot.bridge'},
      );

  @override
  String? get userID => me;

  /// The first sync is over: everything the account has is here.
  @override
  String? get prevBatch => 'synced';
}

class BridgedGroup {
  BridgedGroup._(this.client);

  final sdk.Client client;

  /// Bodies of the messages sent, as the homeserver got them.
  final List<Map<String, Object?>> sent = [];

  /// The rooms of [sent].
  final List<String> sentTo = [];

  /// The group's membership history, oldest first, as the homeserver keeps it.
  final List<Map<String, Object?>> memberHistory = [];

  /// Display names of accounts' global profiles.
  final Map<String, String> profiles = {};

  /// What else the bridge lists accounts by in their profiles.
  final Map<String, List<String>> identifiers = {};

  /// Requests for [memberHistory].
  int historyReads = 0;

  static Future<BridgedGroup> open() async {
    late final BridgedGroup account;
    final name = 'bridged-group-${DateTime.now().microsecondsSinceEpoch}';
    final client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(
          '${Directory.systemTemp.createTempSync('group').path}/sdk.sqlite',
        ),
      ),
      httpClient: MockClient((request) async => account._answer(request)),
    );
    account = BridgedGroup._(client);
    client.homeserver = Uri.parse('https://example.org');
    client.accessToken = 'token';
    return account;
  }

  http.Response _answer(http.Request request) {
    if (request.url.path.contains('/send/m.room.message/')) {
      final path = request.url.pathSegments;
      sentTo.add(Uri.decodeComponent(path[path.indexOf('rooms') + 1]));
      sent.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return http.Response(
        jsonEncode({'event_id': '\$sent${sent.length}'}),
        200,
      );
    }
    if (request.url.path.endsWith('/messages') &&
        request.url.path.contains(Uri.encodeComponent(groupRoom)) &&
        request.url.queryParameters['filter'] ==
            '{"types":["m.room.member"]}') {
      historyReads++;
      return http.Response(
        jsonEncode({
          'chunk': memberHistory.reversed.toList(),
          'start': 'end-of-room',
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (request.url.path.endsWith('/messages') &&
        request.url.query.isNotEmpty) {
      final path = request.url.pathSegments;
      return _messages(
        Uri.decodeComponent(path[path.indexOf('rooms') + 1]),
        request.url.queryParameters,
      );
    }
    if (request.url.path.contains('/profile/')) {
      if (offline) throw const SocketException('offline');
      final id = Uri.decodeComponent(request.url.pathSegments.last);
      return http.Response(
        jsonEncode({
          'displayname': ?profiles[id],
          bridgeIdentifiersKey: ?identifiers[id],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (!request.url.path.endsWith('/members')) return http.Response('{}', 200);
    if (membersOffline) throw const SocketException('offline');
    final room = client.getRoomById(
      Uri.decodeComponent(
        request.url.pathSegments[request.url.pathSegments.length - 2],
      ),
    );
    final only = request.url.queryParameters['membership'];
    return http.Response(
      jsonEncode({
        'chunk': [
          for (final event
              in room?.states[sdk.EventTypes.RoomMember]?.values ??
                  const <sdk.StrippedStateEvent>[])
            if (only == null || event.content['membership'] == only)
              {
                'type': 'm.room.member',
                'state_key': event.stateKey,
                'sender': event.stateKey,
                'event_id': '\$member-${event.stateKey}',
                'origin_server_ts': 1764000000000,
                'content': event.content,
              },
        ],
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  /// The history of the chats with one person, as the homeserver keeps it.
  final List<sdk.Event> _history = [];

  /// Whether it cannot be asked who is in a room.
  bool membersOffline = false;

  /// Whether the homeserver cannot be asked for the history of chats.
  bool offline = false;

  /// What it answers instead, by room, or null for what it holds.
  http.Response? Function(String roomId)? historyOf;

  /// The rooms it was asked about.
  final List<String> historyAsked = [];

  http.Response _messages(String roomId, Map<String, String> query) {
    if (offline) throw const SocketException('offline');
    historyAsked.add(roomId);
    if (historyOf?.call(roomId) case final other?) return other;
    final filter = jsonDecode(query['filter']!) as Map;
    final room = client.getRoomById(roomId);
    final events = {
      for (final event in [
        ...?room?.states[sdk.EventTypes.RoomMember]?.values
            .whereType<sdk.Event>()
            .where(
              (e) => !_history.any(
                (h) => h.room.id == roomId && h.stateKey == e.stateKey,
              ),
            ),
        ..._history.where((e) => e.room.id == roomId),
        ?room?.lastEvent,
      ])
        event.eventId: event,
    }.values.toList();
    events.sort((a, b) => a.originServerTs.compareTo(b.originServerTs));
    final wanted = [
      for (final event in query['dir'] == 'b' ? events.reversed : events)
        if ((filter['types'] as List).contains(event.type) &&
            ((filter['senders'] as List?)?.contains(event.senderId) ?? true) &&
            !((filter['not_senders'] as List?)?.contains(event.senderId) ??
                false))
          event,
    ].take(int.parse(query['limit']!));
    return http.Response(
      jsonEncode({
        'chunk': [for (final event in wanted) event.toJson()],
        'start': 'here',
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  sdk.Event _state(
    sdk.Room room,
    String type,
    String key,
    Map<String, Object?> content, {
    String sender = signalBot,
  }) => sdk.Event(
    type: type,
    stateKey: key,
    content: content,
    eventId: '\$$type$key${room.id}',
    senderId: type == sdk.EventTypes.RoomMember ? key : sender,
    originServerTs: DateTime(2026, 11, 1),
    room: room,
  );

  void member(sdk.Room room, String userId, String? name, {String? picture}) {
    final content = {
      'membership': 'join',
      'displayname': ?name,
      'avatar_url': ?picture,
    };
    room.setState(_state(room, sdk.EventTypes.RoomMember, userId, content));
    if (room.id == groupRoom) return;
    final first = !_history.any(
      (e) => e.room.id == room.id && e.stateKey == userId,
    );
    _history.add(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: userId,
        content: content,
        eventId: '\$member${_history.length}',
        senderId: userId,
        originServerTs: first
            ? DateTime(2026, 11)
            : DateTime(2026, 12, 20, 9, _minute++),
        room: room,
      ),
    );
  }

  /// The bridge filing [room] under [id] on its own network, or [sender]
  /// posing as it.
  void portal(sdk.Room room, String network, String id, {String? sender}) {
    final bot = '@${network}bot:example.org';
    room.setState(
      _state(room, 'm.bridge', network, {
        'bridgebot': bot,
        'protocol': {'id': network},
        'channel': {'id': id},
      }, sender: sender ?? bot),
    );
  }

  /// The topic of [room], written by its bridge unless [by] somebody else.
  void topic(sdk.Room room, String text, {String by = signalBot}) =>
      room.setState(
        sdk.Event(
          type: sdk.EventTypes.RoomTopic,
          stateKey: '',
          content: {'topic': text},
          eventId: '\$topic${room.id}',
          senderId: by,
          originServerTs: DateTime(2026, 11, 1),
          room: room,
        ),
      );

  /// The bridge taking [userId] out of [room], and why.
  void left(sdk.Room room, String userId, {String? reason}) => room.setState(
    _state(room, sdk.EventTypes.RoomMember, userId, {
      'membership': 'leave',
      'reason': ?reason,
    }),
  );

  /// A chat with [peer] alone, called [name] by their network.
  sdk.Room direct(String roomId, String peer, String? name, {String? picture}) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': [peer],
      }),
    );
    member(room, me, 'Robin');
    member(room, peer, name, picture: picture);
    client.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: {
        ...?client.accountData['m.direct']?.content,
        peer: [roomId],
      },
    );
    client.rooms.add(room);
    return room;
  }

  /// [direct] as a bridge makes it, which also files the chat.
  sdk.Room bridged(String roomId, String peer, String? name) {
    final room = direct(roomId, peer, name);
    final [network, id] = peer.substring(1, peer.indexOf(':')).split('_');
    portal(room, network, id);
    return room;
  }

  /// The Signal group "Garden club" with the user, the bridge's bot and
  /// [members], by name. Without [bridged], the same group on Matrix, which
  /// unlike Signal has threads.
  sdk.Room group(
    Map<String, String?> members, {
    Map<String, String>? pictures,
    bool bridged = true,
  }) {
    final room = sdk.Room(
      id: groupRoom,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': members.length + (bridged ? 2 : 1),
        'm.invited_member_count': 0,
        'm.heroes': [...members.keys.take(5)],
      }),
    );
    room.setState(
      _state(room, sdk.EventTypes.RoomName, '', {'name': 'Garden club'}),
    );
    if (bridged) {
      room
        ..setState(
          _state(room, 'm.bridge', 'signal', {
            'bridgebot': signalBot,
            'protocol': {'id': 'signal', 'displayname': 'Signal'},
          }),
        )
        ..setState(
          _state(room, sdk.EventTypes.RoomPowerLevels, '', {
            'users': {signalBot: 100},
          }),
        );
      member(room, signalBot, 'Signal bridge bot');
    }
    member(room, me, 'Robin');
    for (final MapEntry(key: id, value: name) in members.entries) {
      member(room, id, name, picture: pictures?[id]);
    }
    client.rooms.add(room);
    return room;
  }

  var _changes = 0;

  /// A membership event in the group's history, [after] the start of it.
  void change(
    String userId,
    String membership, {
    required Duration after,
    String? sender,
    Map<String, Object?> content = const {},
  }) => memberHistory.add({
    'type': 'm.room.member',
    'state_key': userId,
    'sender': sender ?? userId,
    'event_id': '\$change${_changes++}',
    'origin_server_ts': DateTime(2026, 12, 1).add(after).millisecondsSinceEpoch,
    'content': {'membership': membership, ...content},
  });

  /// The bridge putting [account] into the group in place of [standIn], step
  /// by step as it does on a real server.
  void swap(
    String account,
    String? standIn, {
    String? name,
    Duration after = const Duration(hours: 1),
  }) {
    change(
      account,
      'invite',
      after: after,
      sender: signalBot,
      content: {'fi.mau.will_auto_accept': true},
    );
    change(account, 'join', after: after + const Duration(milliseconds: 60));
    if (standIn == null) return;
    change(
      standIn,
      'leave',
      after: after + const Duration(milliseconds: 120),
      sender: signalBot,
      content: {'displayname': ?name, 'reason': 'User is not in remote chat'},
    );
  }

  var _minute = 0;

  /// [content] arriving in [room] from [sender], as sync brings it.
  Future<sdk.Event> arrive(
    sdk.Room room,
    String id,
    String sender,
    Map<String, Object?> content, {
    String type = sdk.EventTypes.Message,
  }) async {
    final event = sdk.Event(
      type: type,
      content: content,
      eventId: id,
      senderId: sender,
      originServerTs: DateTime(2026, 12, 20, 9, _minute++),
      room: room,
    );
    await client.database.storeEventUpdate(
      room.id,
      event,
      sdk.EventUpdateType.timeline,
      client,
    );
    if (type == sdk.EventTypes.Message) room.lastEvent = event;
    if (room.id != groupRoom) _history.add(event);
    client.onTimelineEvent.add(event);
    await settle();
    return event;
  }

  /// A message of the user's in [room] that could not be sent.
  sdk.Event unsent(sdk.Room room, String body) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: {'msgtype': 'm.text', 'body': body},
    eventId: 'weft-${_minute++}',
    senderId: me,
    originServerTs: DateTime(2026, 12, 20, 9, _minute),
    room: room,
    status: sdk.EventStatus.error,
  );

  Future<sdk.Event> say(
    sdk.Room room,
    String id,
    String sender,
    String body, {
    String? html,
    String? replyTo,
    String? thread,
  }) => arrive(room, id, sender, {
    'msgtype': 'm.text',
    'body': body,
    if (html != null) ...{
      'format': 'org.matrix.custom.html',
      'formatted_body': html,
    },
    if (thread != null)
      'm.relates_to': {
        'rel_type': 'm.thread',
        'event_id': thread,
        'is_falling_back': true,
        'm.in_reply_to': {'event_id': thread},
      }
    else if (replyTo != null)
      'm.relates_to': {
        'm.in_reply_to': {'event_id': replyTo},
      },
  });

  Future<void> react(sdk.Room room, String id, String sender, String target) =>
      arrive(room, id, sender, {
        'm.relates_to': {
          'rel_type': 'm.annotation',
          'event_id': target,
          'key': '👍',
        },
      }, type: sdk.EventTypes.Reaction);

  Future<MatrixChatRepository> repository({
    IdentityStore? store,
    SettingsStore? settings,
    SmsChatRepository? sms,
    bool tidies = true,
    bool settingsCurrent = true,
  }) async {
    final repository = MatrixChatRepository(
      _OfflineSession(client),
      store: store,
      settings: settings,
      sms: sms,
      onSeparated: settings == null || !tidies
          ? null
          : (separated) => holdBackFromSeparated(settings, separated),
      onSeparatedHere: settings == null || !tidies
          ? null
          : (separated) => takeBackFromSeparated(settings, separated),
      onSeparatedUnsure: settings == null || !tidies
          ? null
          : (separated) => askAboutSeparated(settings, separated),
      settingsCurrent: settingsCurrent,
    );
    await settle();
    repository.debugRebuild();
    return repository;
  }

  /// What this device stored when it once merged the accounts [a] and [b] by
  /// itself.
  static IdentityStore mergedBefore(String a, String b) =>
      IdentityStore(WeftDatabase.openAt(':memory:'))..saveDecision((
        pair: pairKey(a, b),
        verdict: MergeVerdict.merged.name,
        source: MergeDecisionSource.auto.name,
        decidedAt: DateTime.utc(2026, 12),
      ));

  static Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

/// A link that mentions [userId] as the other side's app writes it.
String mentionOf(String userId, String label) =>
    '<a href="https://matrix.to/#/$userId">$label</a>';
