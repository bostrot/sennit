import 'package:flutter/foundation.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../schedule/outgoing_person.dart';

/// What the companion may use besides talking: Sennit's own MCP tools and
/// the MCP servers the user added. What is switched on, how much it asks
/// before it acts, and the one function that decides whether it asks.
///
/// All of it is stored under [kCompanionToolsKey], which neither syncs nor
/// goes into a backup: a permission given on this device is for this device.

/// Where [CompanionToolSettings] are stored.
const String kCompanionToolsKey = 'companion.tools';

/// When the companion last sent without asking, for the hourly limit.
const String kCompanionToolSendsKey = 'companion.tool_sends';

/// The cards that wait for the user's tap on this device, by id. A card from
/// a backup is not among them: it may have been sent since.
const String kCompanionOpenCardsKey = 'companion.open_cards';

/// Whether the chosen model turned out to use tools.
const String kCompanionToolSupportKey = 'companion.tool_support';

/// The most tool calls for one answer.
const int kCompanionMaxToolCalls = 8;

/// The characters a model's window should have left for what the tools
/// answer. With less, tools it can do without are not offered.
const int kCompanionToolRoom = 2000;

/// The same for the end of the conversation.
const int kCompanionTurnsRoom = 600;

/// The most messages sent without asking for one answer, and in an hour.
/// Past either the companion asks again.
const int kCompanionSendsPerAnswer = 3;
const int kCompanionSendsPerHour = 10;

/// The most messages one answer may put in front of the user to confirm.
const int kCompanionCardsPerAnswer = 5;

/// The longest message the companion may write to someone.
const int kCompanionMaxSendChars = 4000;

/// How long a tool of Sennit's own, and one of another server, may take.
const Duration kCompanionSennitToolTimeout = Duration(seconds: 45);
const Duration kCompanionServerToolTimeout = Duration(minutes: 2);

/// How long a question to the user stays open before it counts as a no.
const Duration kCompanionApprovalTimeout = Duration(minutes: 10);

/// How much the companion asks before it uses a tool, from every time to
/// never.
enum CompanionToolMode {
  /// Before every call, reading included.
  manual('manual'),

  /// Reading Sennit runs; sending, and a server's tool that is not allowed,
  /// asks.
  askActions('ask_actions'),

  /// Like [askActions], but sends to the chats the user picked.
  trusted('trusted'),

  /// Never.
  yolo('yolo');

  const CompanionToolMode(this.id);

  final String id;

  /// The mode stored as [id]; the strictest for anything else.
  static CompanionToolMode fromId(Object? id) {
    for (final mode in values) {
      if (mode.id == id) return mode;
    }
    return manual;
  }
}

/// What a tool call does, as far as permission goes.
enum CompanionToolUse { read, send, external, setting }

/// Whether the user is asked before a call. The only place this is decided.
///
/// [trustedChat] is a send to a chat the user picked, [allowed] a server's
/// tool the user allowed for good. [changed] is a server's tool whose
/// definition is not the one the user last said yes to, [limitReached] a
/// send past the limits: both ask in every mode. [sennitData] is a server's
/// tool called by a model that has something from Sennit in front of it and
/// could pass it on: that asks even for an allowed one, except in
/// [CompanionToolMode.yolo]. [ownTap] is a setting that others notice or that
/// is about privacy, or a value the user did not say: it asks in every mode.
bool companionToolAsks({
  required CompanionToolMode mode,
  required CompanionToolUse use,
  bool trustedChat = false,
  bool allowed = false,
  bool changed = false,
  bool limitReached = false,
  bool sennitData = false,
  bool ownTap = false,
}) {
  if (changed || limitReached || ownTap) return true;
  return switch ((mode, use)) {
    (CompanionToolMode.manual, _) => true,
    (CompanionToolMode.yolo, _) => false,
    (_, CompanionToolUse.read) => false,
    (_, CompanionToolUse.setting) => false,
    (CompanionToolMode.trusted, CompanionToolUse.send) => !trustedChat,
    (_, CompanionToolUse.send) => true,
    (_, CompanionToolUse.external) => !allowed || sennitData,
  };
}

/// One tool of a server the user added, and what they decided about it.
@immutable
class CompanionServerTool {
  const CompanionServerTool({
    required this.name,
    required this.fingerprint,
    this.title,
    this.description = '',
    this.readOnlyHint = false,
    this.on = false,
    this.allowed = false,
    this.changed = false,
  });

  /// A tool seen for the first time: off, and asking.
  CompanionServerTool.seen(McpRemoteTool tool)
    : name = tool.name,
      title = tool.title,
      description = tool.description,
      readOnlyHint = tool.readOnlyHint,
      fingerprint = tool.fingerprint,
      on = false,
      allowed = false,
      changed = false;

  static CompanionServerTool? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    if (name is! String || name.isEmpty) return null;
    return CompanionServerTool(
      name: name,
      title: json['title'] as String?,
      description: json['description'] as String? ?? '',
      readOnlyHint: json['read_only'] == true,
      fingerprint: json['fingerprint'] as String? ?? '',
      on: json['on'] == true,
      allowed: json['allowed'] == true,
      changed: json['changed'] == true,
    );
  }

  final String name;
  final String? title;
  final String description;

  /// The server says it only reads. Shown, never relied on.
  final bool readOnlyHint;

  /// The definition [on] and [allowed] were said about.
  final String fingerprint;

  /// Whether the companion has it at all.
  final bool on;

  /// Runs without asking in the modes that ask.
  final bool allowed;

  /// The definition moved since the user last said yes.
  final bool changed;

  /// What the user sees it called.
  String get label => title ?? name;

  /// This tool as [tool] now describes it. A definition that moved takes
  /// back the permission and asks once more.
  CompanionServerTool updated(McpRemoteTool tool) {
    final same = tool.fingerprint == fingerprint;
    return CompanionServerTool(
      name: name,
      title: tool.title,
      description: tool.description,
      readOnlyHint: tool.readOnlyHint,
      fingerprint: tool.fingerprint,
      on: on,
      allowed: same && allowed,
      changed: on && (changed || !same),
    );
  }

  CompanionServerTool copyWith({bool? on, bool? allowed, bool? changed}) =>
      CompanionServerTool(
        name: name,
        title: title,
        description: description,
        readOnlyHint: readOnlyHint,
        fingerprint: fingerprint,
        on: on ?? this.on,
        allowed: allowed ?? this.allowed,
        changed: changed ?? this.changed,
      );

  Map<String, Object?> toJson() => {
    'name': name,
    'title': ?title,
    'description': description,
    if (readOnlyHint) 'read_only': true,
    'fingerprint': fingerprint,
    if (on) 'on': true,
    if (allowed) 'allowed': true,
    if (changed) 'changed': true,
  };
}

/// An MCP server the user added. Its address and token are in the keychain
/// (`CompanionServerSecret`): an address can carry a key of its own.
@immutable
class CompanionToolServer {
  const CompanionToolServer({
    required this.id,
    required this.name,
    required this.host,
    this.on = true,
    this.tools = const [],
  });

  static CompanionToolServer? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final tools = json['tools'];
    return CompanionToolServer(
      id: id,
      name: json['name'] as String? ?? '',
      host: json['host'] as String? ?? '',
      on: json['on'] != false,
      tools: [
        if (tools is List)
          for (final raw in tools) ?CompanionServerTool.fromJson(raw),
      ],
    );
  }

  final String id;
  final String name;

  /// Where it is, for the list: the address without anything secret.
  final String host;

  /// Pauses the whole server and keeps what was decided about its tools.
  final bool on;
  final List<CompanionServerTool> tools;

  /// Whether the companion gets anything from it.
  bool get inUse => on && tools.any((t) => t.on);

  CompanionServerTool? tool(String name) {
    for (final tool in tools) {
      if (tool.name == name) return tool;
    }
    return null;
  }

  /// This server with the tools it offers now: known ones as decided, new
  /// ones off, ones that are gone forgotten.
  CompanionToolServer listing(List<McpRemoteTool> now) => copyWith(
    tools: [
      for (final tool in now)
        this.tool(tool.name)?.updated(tool) ?? CompanionServerTool.seen(tool),
    ],
  );

  CompanionToolServer withTool(CompanionServerTool tool) =>
      copyWith(tools: [for (final t in tools) t.name == tool.name ? tool : t]);

  CompanionToolServer copyWith({
    String? name,
    String? host,
    bool? on,
    List<CompanionServerTool>? tools,
  }) => CompanionToolServer(
    id: id,
    name: name ?? this.name,
    host: host ?? this.host,
    on: on ?? this.on,
    tools: tools ?? this.tools,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'on': on,
    'tools': [for (final t in tools) t.toJson()],
  };
}

/// Everything the user decided about the companion's tools. Off, and asking
/// every time, until they do.
@immutable
class CompanionToolSettings {
  const CompanionToolSettings({
    this.mode = CompanionToolMode.manual,
    this.read = false,
    this.write = false,
    this.changeSettings = false,
    this.encryptedChats = false,
    this.excludedChats = const {},
    this.trustedChats = const {},
    this.servers = const [],
  });

  factory CompanionToolSettings.fromJson(Map<String, Object?>? json) {
    if (json == null) return const CompanionToolSettings();
    final excluded = json['excluded'];
    final trusted = json['trusted'];
    final servers = json['servers'];
    return CompanionToolSettings(
      mode: CompanionToolMode.fromId(json['mode']),
      read: json['read'] == true,
      write: json['write'] == true,
      changeSettings: json['settings'] == true,
      encryptedChats: json['encrypted'] == true,
      excludedChats: {if (excluded is List) ...excluded.whereType<String>()},
      trustedChats: {
        if (trusted is Map)
          for (final MapEntry(:key, :value) in trusted.entries)
            if (key is String && value is List)
              key: {...value.whereType<String>()},
      },
      servers: [
        if (servers is List)
          for (final raw in servers) ?CompanionToolServer.fromJson(raw),
      ],
    );
  }

  final CompanionToolMode mode;

  /// "Use Sennit": search and read chats, to-dos and the calendar.
  final bool read;

  /// "Use Sennit": write to people.
  final bool write;

  /// "Use Sennit": change its settings. What needs the user's tap and what is
  /// never changed is not decided here, and in no mode: each setting says it
  /// itself (`SettingSpec.risk`).
  final bool changeSettings;

  /// Whether reading includes end-to-end encrypted chats.
  final bool encryptedChats;

  /// Chats, by id, the companion neither reads nor writes to.
  final Set<String> excludedChats;

  /// The chats [CompanionToolMode.trusted] sends to without asking: the
  /// chat's id, and the rooms behind it when it was picked. A conversation
  /// merged into it later is somebody the user did not pick.
  final Map<String, Set<String>> trustedChats;

  final List<CompanionToolServer> servers;

  bool get usesServers => servers.any((s) => s.inUse);

  /// Whether the companion has any tool.
  bool get any => read || write || changeSettings || usesServers;

  /// Whether a message to [roomId] of [chatId] goes to a trusted chat.
  bool trusts(String chatId, String roomId) =>
      trustedChats[chatId]?.contains(roomId) ?? false;

  CompanionToolServer? server(String id) {
    for (final server in servers) {
      if (server.id == id) return server;
    }
    return null;
  }

  /// These settings with [server] added, or in place of the one with its id.
  CompanionToolSettings withServer(CompanionToolServer server) => copyWith(
    servers: this.server(server.id) == null
        ? [...servers, server]
        : [for (final s in servers) s.id == server.id ? server : s],
  );

  CompanionToolSettings withoutServer(String id) => copyWith(
    servers: [
      for (final s in servers)
        if (s.id != id) s,
    ],
  );

  CompanionToolSettings copyWith({
    CompanionToolMode? mode,
    bool? read,
    bool? write,
    bool? changeSettings,
    bool? encryptedChats,
    Set<String>? excludedChats,
    Map<String, Set<String>>? trustedChats,
    List<CompanionToolServer>? servers,
  }) => CompanionToolSettings(
    mode: mode ?? this.mode,
    read: read ?? this.read,
    write: write ?? this.write,
    changeSettings: changeSettings ?? this.changeSettings,
    encryptedChats: encryptedChats ?? this.encryptedChats,
    excludedChats: excludedChats ?? this.excludedChats,
    trustedChats: trustedChats ?? this.trustedChats,
    servers: servers ?? this.servers,
  );

  Map<String, Object?> toJson() => {
    'mode': mode.id,
    'read': read,
    'write': write,
    'settings': changeSettings,
    'encrypted': encryptedChats,
    'excluded': excludedChats.toList()..sort(),
    'trusted': {
      for (final MapEntry(:key, :value) in trustedChats.entries)
        key: value.toList()..sort(),
    },
    'servers': [for (final s in servers) s.toJson()],
  };
}

/// What the user agrees to on a card.
enum CompanionCardAction {
  /// A message that goes out at once.
  send,

  /// One that goes out at its time.
  schedule,

  /// Another text, time or recipient for a scheduled one.
  change,

  /// A scheduled one that is not to be sent.
  cancel,
}

/// Where a message to somebody stands.
enum CompanionCardStatus {
  /// Waiting for the user's tap.
  pending,
  sending,
  sent,

  /// On the list of scheduled messages.
  scheduled,

  /// Taken off that list.
  unscheduled,

  /// The user said no.
  cancelled,

  /// It did not go out, or it is not known whether it did.
  failed,

  /// Sent, and deleted again from its card.
  deleted,
}

/// A message to somebody, shown in the companion's chat or, asked for by
/// another program, under "Scheduled": before it goes out, for the user to
/// agree to, or after it went out without asking. Its words are the
/// conversation line's text.
@immutable
class CompanionSendCard {
  const CompanionSendCard({
    required this.chatId,
    required this.roomId,
    required this.network,
    required this.title,
    this.status = CompanionCardStatus.pending,
    this.auto = false,
    this.overLimit = false,
    this.doneAt,
    this.action = CompanionCardAction.send,
    this.people = const [],
    this.leftOut = 0,
    this.dueAt,
    this.scheduledId,
    this.before,
    this.client,
    this.clientId,
  });

  /// To one person.
  CompanionSendCard.to(
    OutgoingPerson person, {
    CompanionCardAction action = CompanionCardAction.send,
    bool overLimit = false,
    DateTime? dueAt,
    String? scheduledId,
    CompanionCardBefore? before,
    String? client,
    String? clientId,
  }) : this(
         chatId: person.chatId,
         roomId: person.roomId,
         network: person.network,
         title: companionVisibleText(person.name),
         action: action,
         overLimit: overLimit,
         dueAt: dueAt,
         scheduledId: scheduledId,
         before: before,
         client: client,
         clientId: clientId,
       );

  /// To each of [people], who are on the list called [title].
  const CompanionSendCard.toMany(
    List<OutgoingPerson> people, {
    required String title,
    int leftOut = 0,
    CompanionCardAction action = CompanionCardAction.send,
    bool overLimit = false,
    DateTime? dueAt,
    String? scheduledId,
    CompanionCardBefore? before,
    String? client,
    String? clientId,
  }) : this(
         chatId: '',
         roomId: '',
         network: '',
         title: title,
         people: people,
         leftOut: leftOut,
         action: action,
         overLimit: overLimit,
         dueAt: dueAt,
         scheduledId: scheduledId,
         before: before,
         client: client,
         clientId: clientId,
       );

  static CompanionSendCard? fromJson(Object? json) {
    if (json is! Map) return null;
    final chat = json['chat'];
    final room = json['room'];
    final network = json['network'];
    if (chat is! String || room is! String || network is! String) return null;
    // What this version does not know is not something to say yes to.
    CompanionCardAction? action;
    for (final a in CompanionCardAction.values) {
      if (a.name == (json['action'] ?? CompanionCardAction.send.name)) {
        action = a;
      }
    }
    if (action == null) return null;
    var status = CompanionCardStatus.failed;
    for (final s in CompanionCardStatus.values) {
      if (s.name == json['status']) status = s;
    }
    final people = json['people'];
    final leftOut = json['left_out'];
    return CompanionSendCard(
      chatId: chat,
      roomId: room,
      network: network,
      title: json['title'] as String? ?? '',
      // Sennit was closed while it was going out: nobody knows.
      status: status == CompanionCardStatus.sending
          ? CompanionCardStatus.failed
          : status,
      auto: json['auto'] == true,
      overLimit: json['over_limit'] == true,
      doneAt: _time(json['done_at']),
      action: action,
      people: [
        if (people is List)
          for (final person in people) ?OutgoingPerson.fromJson(person),
      ],
      leftOut: leftOut is int ? leftOut : 0,
      dueAt: _time(json['due_at']),
      scheduledId: json['scheduled'] as String?,
      before: CompanionCardBefore.fromJson(json['before']),
      client: json['client'] as String?,
      clientId: json['client_id'] as String?,
    );
  }

  static DateTime? _time(Object? ms) =>
      ms is int ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true) : null;

  /// The chat it goes to; empty for a broadcast list.
  final String chatId;

  /// The room it goes to. Checked again when it is sent.
  final String roomId;

  /// The `ChatNetwork.id` it goes out on.
  final String network;

  /// What the chat or the list was called when the card was made.
  final String title;
  final CompanionCardStatus status;

  /// Done without asking.
  final bool auto;

  /// It waits because a limit on sending without asking was reached.
  final bool overLimit;

  /// When it was sent, scheduled or taken off the list.
  final DateTime? doneAt;

  final CompanionCardAction action;

  /// Everybody on the list who gets it. These and nobody else, whatever
  /// becomes of the list.
  final List<OutgoingPerson> people;

  /// How many on the list cannot be written to and are not in [people].
  final int leftOut;

  /// When it goes out; null for now.
  final DateTime? dueAt;

  /// The scheduled message it is about.
  final String? scheduledId;

  /// What it changes, for [CompanionCardAction.change].
  final CompanionCardBefore? before;

  /// The program that asked, by the name the user gave its key; null for the
  /// companion.
  final String? client;

  /// The id of that key; two may have the same name.
  final String? clientId;

  bool get isBroadcast => people.isNotEmpty;

  /// Everybody it goes to.
  List<OutgoingPerson> get everyone => isBroadcast
      ? people
      : [
          OutgoingPerson(
            chatId: chatId,
            roomId: roomId,
            network: network,
            name: title,
          ),
        ];

  /// Whether its time has come and gone while it waited for a yes. Then
  /// there is nothing to say yes to before it has another.
  bool isLate(DateTime now) =>
      status == CompanionCardStatus.pending &&
      action != CompanionCardAction.cancel &&
      dueAt != null &&
      !dueAt!.isAfter(now);

  /// Whether it is the same message to the same people at the same time.
  bool sameAs(CompanionSendCard other) =>
      other.action == action &&
      other.scheduledId == scheduledId &&
      other.dueAt == dueAt &&
      setEquals(
        {for (final p in everyone) p.key},
        {for (final p in other.everyone) p.key},
      );

  CompanionSendCard copyWith({
    CompanionCardStatus? status,
    DateTime? doneAt,
    bool? auto,
    DateTime? dueAt,
    String? scheduledId,
    bool? overLimit,
  }) => CompanionSendCard(
    chatId: chatId,
    roomId: roomId,
    network: network,
    title: title,
    status: status ?? this.status,
    auto: auto ?? this.auto,
    overLimit: overLimit ?? this.overLimit,
    doneAt: doneAt ?? this.doneAt,
    action: action,
    people: people,
    leftOut: leftOut,
    dueAt: dueAt ?? this.dueAt,
    scheduledId: scheduledId ?? this.scheduledId,
    before: before,
    client: client,
    clientId: clientId,
  );

  Map<String, Object?> toJson() => {
    'chat': chatId,
    'room': roomId,
    'network': network,
    'title': title,
    'status': status.name,
    if (auto) 'auto': true,
    if (overLimit) 'over_limit': true,
    'done_at': ?doneAt?.toUtc().millisecondsSinceEpoch,
    if (action != CompanionCardAction.send) 'action': action.name,
    if (people.isNotEmpty) 'people': [for (final p in people) p.toJson()],
    if (leftOut > 0) 'left_out': leftOut,
    'due_at': ?dueAt?.toUtc().millisecondsSinceEpoch,
    'scheduled': ?scheduledId,
    'before': ?before?.toJson(),
    'client': ?client,
    'client_id': ?clientId,
  };

  @override
  bool operator ==(Object other) =>
      other is CompanionSendCard &&
      other.chatId == chatId &&
      other.roomId == roomId &&
      other.network == network &&
      other.title == title &&
      other.status == status &&
      other.auto == auto &&
      other.overLimit == overLimit &&
      other.doneAt == doneAt &&
      other.action == action &&
      listEquals(other.people, people) &&
      other.leftOut == leftOut &&
      other.dueAt == dueAt &&
      other.scheduledId == scheduledId &&
      other.before == before &&
      other.client == client &&
      other.clientId == clientId;

  @override
  int get hashCode => Object.hash(
    chatId,
    roomId,
    network,
    title,
    status,
    auto,
    overLimit,
    doneAt,
    action,
    Object.hashAll(people),
    leftOut,
    dueAt,
    scheduledId,
    before,
    client,
    clientId,
  );
}

/// A scheduled message as it was before the change on a card.
@immutable
class CompanionCardBefore {
  const CompanionCardBefore({
    required this.title,
    required this.text,
    required this.dueAt,
  });

  static CompanionCardBefore? fromJson(Object? json) {
    if (json is! Map) return null;
    final due = json['due_at'];
    if (due is! int) return null;
    return CompanionCardBefore(
      title: json['title'] as String? ?? '',
      text: json['text'] as String? ?? '',
      dueAt: DateTime.fromMillisecondsSinceEpoch(due, isUtc: true),
    );
  }

  final String title;
  final String text;
  final DateTime dueAt;

  Map<String, Object?> toJson() => {
    'title': title,
    'text': text,
    'due_at': dueAt.toUtc().millisecondsSinceEpoch,
  };

  @override
  bool operator ==(Object other) =>
      other is CompanionCardBefore &&
      other.title == title &&
      other.text == text &&
      other.dueAt.isAtSameMomentAs(dueAt);

  @override
  int get hashCode => Object.hash(title, text, dueAt.millisecondsSinceEpoch);
}

/// Where cards are kept until the user answers them, and after.
abstract interface class CompanionCardShelf {
  /// Every card with its words, oldest first.
  List<({String id, String text, DateTime at, CompanionSendCard card})>
  get cards;

  /// Keeps [card] and returns its id.
  String addCard(CompanionSendCard card, String text);

  /// Stores [card], and [text] when it was edited, under [id].
  void updateCard(String id, CompanionSendCard card, {String? text});
}

/// Characters that make a line read differently from what it is (direction
/// overrides), or that nobody can see. The joiners emoji and Hindi are
/// written with are not among them.
final RegExp _unseen = RegExp(
  '[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u00AD\u200B\u200E'
  '\u200F\u202A-\u202E\u2060-\u2069\uFEFF]|\uDB40[\uDC00-\uDC7F]',
);

/// [text] as it may be put on a card and sent: without what [_unseen] finds.
String companionVisibleText(String text) => text.replaceAll(_unseen, '').trim();

/// [text] with what [_unseen] finds written out, for showing exactly what a
/// server would be sent.
String companionSpelledOut(String text) => text.replaceAllMapped(
  _unseen,
  (m) => [
    for (final unit in m[0]!.codeUnits)
      '\\u${unit.toRadixString(16).padLeft(4, '0')}',
  ].join(),
);
