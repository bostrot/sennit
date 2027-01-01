import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../data/remote_chat_repository.dart';
import 'providers.dart';
import 'session_providers.dart' show kRemoteClient;
import 'stores.dart';

/// One person on a broadcast list.
///
/// Kept by room rather than by chat id, as nicknames are: a merged contact's
/// chat id is made on each device from that device's merges, but its rooms
/// are the same rooms everywhere. Whichever chat holds one of these rooms
/// today is the person — so a list made before two of their networks were
/// merged still finds them in the merged thread, and a list synced to a
/// laptop that merged them differently still finds them there.
@immutable
class BroadcastMember {
  const BroadcastMember({
    required this.name,
    required this.rooms,
    this.network,
    this.undecided = false,
  });

  /// [chat] as a member, sending on [network] when given.
  factory BroadcastMember.ofChat(Chat chat, {ChatNetwork? network}) =>
      BroadcastMember(name: chat.title, rooms: chat.roomIds, network: network);

  /// The name the chat had when the person was added, for a member whose chat
  /// is gone from this device.
  final String name;

  /// The rooms of the chat the person was added from.
  final List<String> rooms;

  /// The network the user picked for this person, or null for the chat's own
  /// send network — the one they last wrote on or chose in the composer.
  final ChatNetwork? network;

  /// Whether the chat with [rooms] came apart and the user could not say in
  /// which part of it the person is. Until they have picked one, nothing goes
  /// to any of them.
  final bool undecided;

  BroadcastMember copyWith({
    String? name,
    List<String>? rooms,
    bool? undecided,
  }) => BroadcastMember(
    name: name ?? this.name,
    rooms: rooms ?? this.rooms,
    network: network,
    undecided: undecided ?? this.undecided,
  );

  BroadcastMember withNetwork(ChatNetwork? network) => BroadcastMember(
    name: name,
    rooms: rooms,
    network: network,
    undecided: undecided,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'rooms': rooms,
    if (network != null) 'via': network!.id,
    if (undecided) 'ask': true,
  };

  static BroadcastMember? fromJson(Object? json) {
    if (json is! Map) return null;
    final rooms = json['rooms'];
    if (rooms is! List) return null;
    final ids = rooms.whereType<String>().toList(growable: false);
    if (ids.isEmpty) return null;
    final name = json['name'];
    final via = json['via'];
    return BroadcastMember(
      name: name is String ? name : '',
      rooms: ids,
      network: via is String ? ChatNetwork.fromId(via) : null,
      undecided: json['ask'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BroadcastMember &&
      other.name == name &&
      other.network == network &&
      other.undecided == undecided &&
      const ListEquality<String>().equals(other.rooms, rooms);

  @override
  int get hashCode => Object.hash(
    name,
    network,
    undecided,
    const ListEquality<String>().hash(rooms),
  );
}

/// A named set of people to send one message to, each in their own chat.
@immutable
class BroadcastList {
  const BroadcastList({
    required this.id,
    required this.name,
    this.emoji,
    this.color,
    this.members = const [],
    required this.updatedAt,
  });

  final String id;
  final String name;

  /// One emoji shown in place of an initial, or null.
  final String? emoji;

  /// 0xAARRGGBB, or null for the theme's own colour.
  final int? color;
  final List<BroadcastMember> members;
  final DateTime updatedAt;

  BroadcastList copyWith({
    String? name,
    String? Function()? emoji,
    int? Function()? color,
    List<BroadcastMember>? members,
    DateTime? updatedAt,
  }) => BroadcastList(
    id: id,
    name: name ?? this.name,
    emoji: emoji == null ? this.emoji : emoji(),
    color: color == null ? this.color : color(),
    members: members ?? this.members,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  String encode() => jsonEncode({
    'name': name,
    if (emoji != null) 'emoji': emoji,
    if (color != null) 'color': color,
    'members': [for (final m in members) m.toJson()],
    'updated': updatedAt.millisecondsSinceEpoch,
  });

  /// The row [value] for [id], or null when it is not one this version can
  /// read — a row from a newer device is skipped, not a crash.
  static BroadcastList? decode(String id, String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map<String, Object?>) return null;
      final name = json['name'];
      final members = json['members'];
      if (name is! String || members is! List) return null;
      final emoji = json['emoji'];
      final color = json['color'];
      final updated = json['updated'];
      return BroadcastList(
        id: id,
        name: name,
        emoji: emoji is String && emoji.isNotEmpty ? emoji : null,
        color: color is int ? color : null,
        members: [for (final m in members) ?BroadcastMember.fromJson(m)],
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          updated is int ? updated : 0,
        ),
      );
    } on FormatException {
      return null;
    }
  }
}

/// Where one copy of a broadcast went, and whether it got there.
@immutable
class BroadcastDelivery {
  const BroadcastDelivery({
    required this.name,
    required this.room,
    required this.sent,
  });

  final String name;

  /// A room of the chat it went to, which is what opens it again — merged or
  /// not, on this device or another.
  final String room;
  final bool sent;

  Map<String, Object?> toJson() => {'name': name, 'room': room, 'ok': sent};

  static BroadcastDelivery? fromJson(Object? json) {
    if (json is! Map) return null;
    final room = json['room'];
    if (room is! String) return null;
    final name = json['name'];
    return BroadcastDelivery(
      name: name is String ? name : '',
      room: room,
      sent: json['ok'] == true,
    );
  }
}

/// "Sent to Family": one message that went to several people, kept so the
/// user can see where it went and open each chat it went to.
@immutable
class BroadcastRecord {
  const BroadcastRecord({
    required this.id,
    this.listName,
    required this.text,
    this.files = 0,
    required this.sentAt,
    required this.deliveries,
  });

  /// How many records are kept; older ones are dropped as new ones arrive.
  static const int kept = 20;

  final String id;

  /// The list it was sent to, or null for chats ticked one by one.
  final String? listName;

  /// The message as written, `{name}` and all.
  final String text;

  /// How many files went with it.
  final int files;
  final DateTime sentAt;
  final List<BroadcastDelivery> deliveries;

  int get delivered => deliveries.where((d) => d.sent).length;

  String encode() => jsonEncode({
    if (listName != null) 'list': listName,
    'text': text,
    if (files > 0) 'files': files,
    'at': sentAt.millisecondsSinceEpoch,
    'to': [for (final d in deliveries) d.toJson()],
  });

  static BroadcastRecord? decode(String id, String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map<String, Object?>) return null;
      final at = json['at'];
      final to = json['to'];
      if (at is! int || to is! List) return null;
      final list = json['list'];
      final text = json['text'];
      final files = json['files'];
      return BroadcastRecord(
        id: id,
        listName: list is String ? list : null,
        text: text is String ? text : '',
        files: files is int ? files : 0,
        sentAt: DateTime.fromMillisecondsSinceEpoch(at),
        deliveries: [for (final d in to) ?BroadcastDelivery.fromJson(d)],
      );
    } on FormatException {
      return null;
    }
  }
}

/// The chats of which the user has yet to pick the one [member] is in. Empty
/// when it is known.
///
/// One alone is asked about too: the other may only be missing on this device,
/// and be theirs.
List<Chat> openChoices(BroadcastMember member, Iterable<Chat> chats) {
  if (!member.undecided) return const [];
  final found = [
    for (final chat in chats)
      if (chat.roomIds.any(member.rooms.contains)) chat,
  ];
  // Merged again since.
  final whole = found.any(
    (chat) => chat.roomIds.toSet().containsAll(member.rooms),
  );
  return whole ? const [] : found;
}

/// The chat [member] is reached in today, or null when none of their rooms
/// is in [chats] any more, or the user has yet to say which; see
/// [openChoices].
///
/// The chat sharing the most rooms with the member wins: after an unmerge,
/// the half that still holds most of what they were added with is the
/// conversation the user meant.
Chat? resolveMember(BroadcastMember member, Iterable<Chat> chats) {
  if (openChoices(member, chats).isNotEmpty) return null;
  final rooms = member.rooms.toSet();
  Chat? best;
  var bestOverlap = 0;
  for (final chat in chats) {
    final overlap = chat.roomIds.where(rooms.contains).length;
    if (overlap > bestOverlap) {
      best = chat;
      bestOverlap = overlap;
    }
  }
  return best;
}

/// The network [member]'s copy rides in [chat]: the one picked for them on
/// the list while the chat still has it, else the chat's own.
ChatNetwork? memberNetwork(BroadcastMember member, Chat chat) {
  final picked = member.network;
  if (picked != null && chat.sources.any((s) => s.network == picked)) {
    return picked;
  }
  return chat.sendNetwork;
}

/// The token a broadcast replaces with each recipient's first name.
const String kBroadcastNameToken = '{name}';

/// The first name in [title], as a greeting would use it.
///
/// The first word, without the punctuation a display name puts after it
/// ("Lovelace, Ada" is rare enough; "Ada 🌸" and "Ada (work)" are not). A
/// title that is a number or an address has no first name, and greets as a
/// whole.
String firstName(String title) {
  final trimmed = title.trim();
  if (trimmed.isEmpty) return trimmed;
  if (trimmed.startsWith('+') ||
      trimmed.contains('@') ||
      RegExp(r'^\d').hasMatch(trimmed)) {
    return trimmed;
  }
  final word = trimmed.split(RegExp(r'\s+')).first;
  final cleaned = word.replaceAll(RegExp(r'[,;:.!?()\[\]]+$'), '');
  return cleaned.isEmpty ? trimmed : cleaned;
}

/// [text] for [recipient]: every [kBroadcastNameToken] replaced by their
/// first name.
String personalise(String text, String recipient) =>
    text.contains(kBroadcastNameToken)
    ? text.replaceAll(kBroadcastNameToken, firstName(recipient))
    : text;

/// Writes the row a browser sent through `broadcast.save`.
///
/// Only rows under `broadcast.`: a browser that could set any setting on the
/// phone could turn off its lock or point its AI at another server.
void saveBroadcastRow(SettingsStore settings, Map<String, Object?> params) {
  final key = params['key'];
  final value = params['value'];
  if (key is! String ||
      !(key.startsWith(WeftSettings.broadcastListPrefix) ||
          key.startsWith(WeftSettings.broadcastSentPrefix))) {
    throw ArgumentError.value(key, 'key', 'not a broadcast row');
  }
  if (value is String) {
    settings.setString(key, value);
  } else {
    settings.remove(key);
  }
}

/// Every list in [settings], by name.
List<BroadcastList> readBroadcastLists(SettingsStore settings) {
  const prefix = WeftSettings.broadcastListPrefix;
  return [
    for (final MapEntry(:key, :value) in settings.all().entries)
      if (key.startsWith(prefix))
        ?BroadcastList.decode(key.substring(prefix.length), value),
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// Every record in [settings], the newest first.
List<BroadcastRecord> readBroadcastRecords(SettingsStore settings) {
  const prefix = WeftSettings.broadcastSentPrefix;
  return [
    for (final MapEntry(:key, :value) in settings.all().entries)
      if (key.startsWith(prefix))
        ?BroadcastRecord.decode(key.substring(prefix.length), value),
  ]..sort((a, b) => b.sentAt.compareTo(a.sentAt));
}

/// The user's broadcast lists, by name, re-read when settings change —
/// including when device sync brings one in from another device.
final broadcastListsProvider = Provider<List<BroadcastList>>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  return readBroadcastLists(settings);
});

/// What was recently sent to several people, the newest first.
final broadcastRecordsProvider = Provider<List<BroadcastRecord>>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  return readBroadcastRecords(settings);
});

/// Writes lists and records.
///
/// The rows are settings under `broadcast.`, which device sync carries sealed
/// like the rest. Sennit Web has no settings of its own — it mirrors the
/// phone's — so there a write is also handed to the phone, which keeps it and
/// mirrors it back; written here as well so the browser shows it at once.
class BroadcastListStore {
  BroadcastListStore(this._ref);

  final Ref _ref;

  static final Random _random = Random();

  /// A fresh id for a list or a record.
  static String newId() {
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return String.fromCharCodes([
      for (var i = 0; i < 12; i++)
        alphabet.codeUnitAt(_random.nextInt(alphabet.length)),
    ]);
  }

  void save(BroadcastList list) =>
      _write(WeftSettings.broadcastListPrefix + list.id, list.encode());

  void delete(String id) => _write(WeftSettings.broadcastListPrefix + id, null);

  /// Keeps [record], dropping the oldest beyond [BroadcastRecord.kept].
  void record(BroadcastRecord record) {
    _write(WeftSettings.broadcastSentPrefix + record.id, record.encode());
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final records = readBroadcastRecords(settings);
    for (final old in records.skip(BroadcastRecord.kept)) {
      _write(WeftSettings.broadcastSentPrefix + old.id, null);
    }
  }

  void forgetRecord(String id) =>
      _write(WeftSettings.broadcastSentPrefix + id, null);

  void _write(String key, String? value) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings != null) {
      if (value == null) {
        settings.remove(key);
      } else {
        settings.setString(key, value);
      }
      _ref.read(settingsRevisionProvider.notifier).bump();
    }
    if (!kRemoteClient) return;
    final repository = _ref.read(chatRepositoryProvider);
    if (repository is RemoteChatRepository) {
      unawaited(repository.setPhoneSetting(key, value));
    }
  }
}

final broadcastListStoreProvider = Provider<BroadcastListStore>(
  BroadcastListStore.new,
);

/// How a broadcast waits between people on a bridged network. A seam for
/// tests, which do not wait.
final broadcastPauseProvider = Provider<Future<void> Function(Duration)>(
  (ref) => Future<void>.delayed,
);
