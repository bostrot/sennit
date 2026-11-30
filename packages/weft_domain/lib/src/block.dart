/// Blocking a person: what it covers, what it does on each network, and the
/// record that lets it be undone.
///
/// One verb across very different plumbing. On Matrix a block is the account's
/// ignore list: the homeserver stops delivering the person's messages and
/// invites, to every device, and nobody tells them. A bridged contact is a
/// ghost user on the homeserver, so ignoring the ghost hides them in Sennit the
/// same way — and some bridges can also block them on the network itself,
/// which is a separate, stronger thing the user opts into. The types below
/// keep the two apart, so nothing ever claims a WhatsApp block that did not
/// happen.
library;

import 'package:meta/meta.dart';

import 'network.dart';

/// One account of the person being blocked: a DM with them on one network.
///
/// A merged contact is several of these, and a block covers all of them —
/// blocking Anna on WhatsApp while her Signal messages keep arriving in the
/// same conversation would be a block that did not work.
@immutable
class BlockLeg {
  const BlockLeg({
    required this.userId,
    required this.network,
    required this.name,
    this.roomId,
    this.canBlockOnNetwork = false,
  });

  /// The Matrix user to ignore: the person, or the bridge's ghost for them.
  final String userId;

  final ChatNetwork network;

  /// What the conversation calls them on this network.
  final String name;

  /// The DM with them, when there is one; where a network block is sent.
  final String? roomId;

  /// Whether the bridge says it can block them on [network] itself.
  ///
  /// Read from the room's features, never assumed from the network: the same
  /// WhatsApp bridge can, an older build of it cannot, and an offer the
  /// bridge then refuses is worse than no offer.
  final bool canBlockOnNetwork;

  Map<String, Object?> toJson() => {
    'user': userId,
    'net': network.id,
    'name': name,
    'room': ?roomId,
    'remote': canBlockOnNetwork,
  };

  static BlockLeg fromJson(Map<String, Object?> json) => BlockLeg(
    userId: json['user']! as String,
    network: ChatNetwork.fromId(json['net']! as String),
    name: json['name'] as String? ?? '',
    roomId: json['room'] as String?,
    canBlockOnNetwork: json['remote'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is BlockLeg &&
      other.userId == userId &&
      other.network == network &&
      other.name == name &&
      other.roomId == roomId &&
      other.canBlockOnNetwork == canBlockOnNetwork;

  @override
  int get hashCode =>
      Object.hash(userId, network, name, roomId, canBlockOnNetwork);
}

/// Who blocking a conversation would block, for the confirmation to name.
@immutable
class BlockTarget {
  const BlockTarget({
    required this.chatId,
    required this.name,
    required this.legs,
    this.canReport = false,
    this.latestEventId,
  });

  final String chatId;

  /// The person, as the inbox names them.
  final String name;

  /// Every account of theirs the block covers, never empty.
  final List<BlockLeg> legs;

  /// Whether a report can go to the homeserver's admins: a real Matrix
  /// account. A bridged ghost lives on the user's own bridge, so a report
  /// about it would reach nobody who can act on it.
  final bool canReport;

  /// Their newest message, which a report carries as its evidence.
  final String? latestEventId;

  /// The networks the bridges can block them on themselves.
  List<ChatNetwork> get networkBlockable => [
    for (final leg in legs)
      if (leg.canBlockOnNetwork) leg.network,
  ];

  /// The bridged networks where blocking only hides them in Sennit.
  List<ChatNetwork> get hiddenOnly => [
    for (final leg in legs)
      if (!leg.canBlockOnNetwork && leg.network != ChatNetwork.matrix)
        leg.network,
  ];

  Map<String, Object?> toJson() => {
    'chat': chatId,
    'name': name,
    'legs': [for (final leg in legs) leg.toJson()],
    'report': canReport,
    'latest': ?latestEventId,
  };

  static BlockTarget fromJson(Map<String, Object?> json) => BlockTarget(
    chatId: json['chat']! as String,
    name: json['name'] as String? ?? '',
    legs: [
      for (final leg in json['legs']! as List)
        BlockLeg.fromJson((leg! as Map).cast<String, Object?>()),
    ],
    canReport: json['report'] == true,
    latestEventId: json['latest'] as String?,
  );
}

/// Why a report is being sent. The words the admins read are fixed English
/// ([reportText]); only the choice is shown in the user's language.
enum ReportReason {
  spam('Spam'),
  scam('Scam or fraud'),
  harassment('Harassment or abuse'),
  inappropriate('Inappropriate content');

  const ReportReason(this.reportText);

  /// What the report says, for a homeserver admin who may read no other
  /// language than the server's.
  final String reportText;
}

/// What the user ticked in the confirmation.
@immutable
class BlockOptions {
  const BlockOptions({
    this.leave = false,
    this.report,
    this.blockOnNetwork = false,
  });

  /// Leave the conversation as well, rather than only hiding it.
  final bool leave;

  /// Report them to the homeserver's admins, for this reason; null does not.
  final ReportReason? report;

  /// Also block them on the networks whose bridges can.
  final bool blockOnNetwork;

  Map<String, Object?> toJson() => {
    'leave': leave,
    'report': ?report?.name,
    'remote': blockOnNetwork,
  };

  static BlockOptions fromJson(Map<String, Object?> json) => BlockOptions(
    leave: json['leave'] == true,
    report: switch (json['report']) {
      final String name => ReportReason.values.byName(name),
      _ => null,
    },
    blockOnNetwork: json['remote'] == true,
  );
}

/// What a block actually did, so the screen can say so and no more.
@immutable
class BlockOutcome {
  const BlockOutcome({
    this.blockedOnNetwork = const [],
    this.networkRefused = const [],
    this.reported = false,
    this.reportFailed = false,
  });

  /// Networks whose bridge confirmed the block on the network itself.
  final List<ChatNetwork> blockedOnNetwork;

  /// Networks whose bridge was asked and said no, or did not answer.
  final List<ChatNetwork> networkRefused;

  final bool reported;

  /// A report was asked for and the homeserver took none of it.
  final bool reportFailed;

  Map<String, Object?> toJson() => {
    'remote': [for (final n in blockedOnNetwork) n.id],
    'refused': [for (final n in networkRefused) n.id],
    'reported': reported,
    'reportFailed': reportFailed,
  };

  static BlockOutcome fromJson(Map<String, Object?> json) => BlockOutcome(
    blockedOnNetwork: [
      for (final n in json['remote'] as List? ?? const [])
        ChatNetwork.fromId(n! as String),
    ],
    networkRefused: [
      for (final n in json['refused'] as List? ?? const [])
        ChatNetwork.fromId(n! as String),
    ],
    reported: json['reported'] == true,
    reportFailed: json['reportFailed'] == true,
  );
}

/// Someone on the user's block list.
///
/// Name, picture and network are remembered at the time of the block: the
/// conversation may have been left, and a list of bare ghost ids — what the
/// ignore list holds — tells nobody who they unblock.
@immutable
class BlockedPerson {
  const BlockedPerson({
    required this.userId,
    required this.network,
    this.name,
    this.avatarUrl,
    this.roomId,
    this.blockedOnNetwork = false,
  });

  final String userId;
  final ChatNetwork network;
  final String? name;

  /// The picture as an `mxc://` uri, or ready to fetch once the repository
  /// has resolved it.
  final String? avatarUrl;

  /// The DM a network block went to, and where an unblock goes back to.
  final String? roomId;

  /// Whether the bridge blocked them on [network] too, which unblocking then
  /// undoes.
  final bool blockedOnNetwork;

  /// What to call them: the remembered name, else the id.
  String get displayName {
    final n = name?.trim();
    return n == null || n.isEmpty ? userId : n;
  }

  BlockedPerson copyWith({String? avatarUrl}) => BlockedPerson(
    userId: userId,
    network: network,
    name: name,
    avatarUrl: avatarUrl ?? this.avatarUrl,
    roomId: roomId,
    blockedOnNetwork: blockedOnNetwork,
  );

  Map<String, Object?> toJson() => {
    'user': userId,
    'net': network.id,
    'name': ?name,
    'avatar': ?avatarUrl,
    'room': ?roomId,
    'remote': blockedOnNetwork,
  };

  static BlockedPerson fromJson(Map<String, Object?> json) => BlockedPerson(
    userId: json['user']! as String,
    network: ChatNetwork.fromId(json['net'] as String? ?? 'unknown'),
    name: json['name'] as String?,
    avatarUrl: json['avatar'] as String?,
    roomId: json['room'] as String?,
    blockedOnNetwork: json['remote'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is BlockedPerson &&
      other.userId == userId &&
      other.network == network &&
      other.name == name &&
      other.avatarUrl == avatarUrl &&
      other.roomId == roomId &&
      other.blockedOnNetwork == blockedOnNetwork;

  @override
  int get hashCode =>
      Object.hash(userId, network, name, avatarUrl, roomId, blockedOnNetwork);
}

/// The block list as the user sees it: everyone on the account's ignore
/// list, with whatever Sennit remembered about them from [records].
///
/// The ignore list is the truth — another client can add to it or take from
/// it — so a record without an entry there is not shown, and an entry with no
/// record is shown by its id, on the network its id says.
List<BlockedPerson> blockedPeople({
  required Iterable<String> ignored,
  required Map<String, BlockedPerson> records,
  required ChatNetwork Function(String userId) networkOf,
}) {
  final out = [
    for (final userId in ignored)
      records[userId] ??
          BlockedPerson(userId: userId, network: networkOf(userId)),
  ];
  out.sort(
    (a, b) =>
        a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
  );
  return out;
}

/// `m.ignored_user_list` content with [add] in and [remove] out.
///
/// Every other entry is kept as it was, content and all: another client may
/// have written something beside the empty object the spec asks for, and
/// rewriting the list must not lose it.
Map<String, Object?> ignoredUsersContent(
  Map<String, Object?>? current, {
  Iterable<String> add = const [],
  Iterable<String> remove = const [],
}) {
  final users = <String, Object?>{
    ...?(current?['ignored_users'] as Map?)?.cast<String, Object?>(),
  };
  for (final userId in add) {
    users.putIfAbsent(userId, () => const <String, Object?>{});
  }
  for (final userId in remove) {
    users.remove(userId);
  }
  return {...?current, 'ignored_users': users};
}

/// The ids on an `m.ignored_user_list`.
Set<String> ignoredUsersOf(Map<String, Object?>? content) => {
  ...?(content?['ignored_users'] as Map?)?.keys.whereType<String>(),
};
