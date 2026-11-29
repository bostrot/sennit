import 'dart:async';
import 'dart:typed_data';

import 'package:matrix/matrix.dart' as sdk;
import 'package:meta/meta.dart';

import 'media.dart' show mediaAuthHeaders;

/// MSC2545 image packs, as far as stickers need them.
///
/// The format every Matrix client that has stickers speaks: the user's own
/// pack in [kUserEmotesType] account data, packs a room offers in
/// [kRoomEmotesType] state (one per state key), and the room packs the user
/// has switched on in [kEmoteRoomsType]. Reading and writing those three is
/// what makes a pack saved here show up in Element, FluffyChat or Cinny, and
/// theirs here.
///
/// The one thing MSC2545 has no place for is the order of the packs and a
/// name the user gave a pack someone else owns. Those live in
/// [kStickerPrefsType], account data of Sennit's own, so they still follow the
/// user to their other devices.
const kUserEmotesType = 'im.ponies.user_emotes';
const kRoomEmotesType = 'im.ponies.room_emotes';
const kEmoteRoomsType = 'im.ponies.emote_rooms';
const kStickerPrefsType = 'app.sennit.sticker_packs';

/// The id of the user's own pack in [StickerPack.id] and the prefs' order.
const kPersonalPackId = 'user';

/// One sticker: what an `m.sticker` event is made of.
@immutable
class Sticker {
  const Sticker({
    required this.url,
    required this.shortcode,
    this.body,
    this.info = const {},
  });

  factory Sticker.fromJson(Map<String, Object?> json) => Sticker(
    url: json['url'] as String,
    shortcode: json['shortcode'] as String? ?? '',
    body: json['body'] as String?,
    info: switch (json['info']) {
      final Map<String, Object?> info => info,
      _ => const {},
    },
  );

  /// The `mxc://` URI. Packs are never encrypted, so this is the picture.
  final String url;

  /// The image's key in its pack.
  final String shortcode;

  /// The description the pack gives it, read out by a screen reader.
  final String? body;

  /// `w`, `h`, `mimetype` and `size`, as the pack has them.
  final Map<String, Object?> info;

  /// What it is called: the body, else the shortcode.
  String get label {
    final b = body?.trim();
    return b == null || b.isEmpty ? shortcode : b;
  }

  /// The content of the `m.sticker` event that sends it.
  ///
  /// `m.sticker` rather than an `m.image`: the bridges turn exactly this
  /// event type into the network's own sticker message, and an image would
  /// arrive on Telegram, Signal and WhatsApp as a photo with a caption.
  Map<String, Object?> eventContent() => {
    'body': label,
    'url': url,
    'info': {...info},
  };

  Map<String, Object?> toJson() => {
    'url': url,
    'shortcode': shortcode,
    if (body != null) 'body': body,
    if (info.isNotEmpty) 'info': info,
  };

  @override
  bool operator ==(Object other) =>
      other is Sticker && other.url == url && other.shortcode == shortcode;

  @override
  int get hashCode => Object.hash(url, shortcode);

  @override
  String toString() => 'Sticker($shortcode, $url)';
}

/// A pack as the picker and Settings ▸ Stickers show it.
@immutable
class StickerPack {
  const StickerPack({
    required this.id,
    required this.name,
    required this.stickers,
    this.originalName,
    this.avatarUrl,
    this.roomId,
    this.stateKey = '',
    this.enabled = true,
  });

  /// [kPersonalPackId], or [roomPackId] of the room and state key.
  final String id;

  /// The name to show: the user's own for it, else the pack's, else the room's.
  final String name;

  /// What the pack calls itself, before the user renamed it.
  final String? originalName;

  final String? avatarUrl;
  final List<Sticker> stickers;

  /// The room offering it; null for the user's own pack.
  final String? roomId;
  final String stateKey;

  /// Whether it is in the user's packs. A room's packs show in the picker
  /// inside that room whether or not they are; elsewhere only enabled ones.
  final bool enabled;

  bool get isPersonal => roomId == null;

  /// The picture that stands for the pack: its avatar, else its first sticker.
  String? get coverUrl =>
      avatarUrl ?? (stickers.isEmpty ? null : stickers.first.url);

  StickerPack copyWith({String? name, bool? enabled}) => StickerPack(
    id: id,
    name: name ?? this.name,
    originalName: originalName,
    avatarUrl: avatarUrl,
    stickers: stickers,
    roomId: roomId,
    stateKey: stateKey,
    enabled: enabled ?? this.enabled,
  );

  @override
  String toString() => 'StickerPack($id, $name, ${stickers.length})';
}

/// The id of the pack [roomId] offers under [stateKey].
String roomPackId(String roomId, String stateKey) => 'room|$roomId|$stateKey';

/// What Sennit keeps about packs beyond MSC2545: their order and the names
/// the user gave packs that are not theirs to rename.
@immutable
class StickerPrefs {
  const StickerPrefs({this.order = const [], this.names = const {}});

  factory StickerPrefs.fromJson(Map<String, Object?>? json) => StickerPrefs(
    order: [
      for (final id in (json?['order'] as List<Object?>?) ?? const [])
        if (id is String) id,
    ],
    names: {
      for (final MapEntry(:key, :value)
          in ((json?['names'] as Map<String, Object?>?) ?? const {}).entries)
        if (value is String && value.trim().isNotEmpty) key: value,
    },
  );

  final List<String> order;
  final Map<String, String> names;

  Map<String, Object?> toJson() => {'order': order, 'names': names};
}

/// The stickers in an MSC2545 pack [content], in the pack's order.
///
/// An image counts when its own `usage`, else the pack's, includes
/// `sticker` — or when neither says, which MSC2545 reads as "both". Custom
/// emoji are left out: one sent as a sticker arrives as a 256-pixel smiley.
List<Sticker> stickersIn(Map<String, Object?>? content) {
  if (content == null) return const [];
  final sdk.ImagePackContent pack;
  try {
    pack = sdk.ImagePackContent.fromJson(content);
  } on Object {
    return const [];
  }
  bool isSticker(List<sdk.ImagePackUsage>? usage) =>
      usage == null ||
      usage.isEmpty ||
      usage.contains(sdk.ImagePackUsage.sticker);
  return [
    for (final MapEntry(key: shortcode, value: image) in pack.images.entries)
      if (image.url.isScheme('mxc') &&
          isSticker(image.usage ?? pack.pack.usage))
        Sticker(
          url: image.url.toString(),
          shortcode: shortcode,
          body: image.body,
          info: image.info ?? const {},
        ),
  ];
}

/// The pack's own name in [content], or null when it gives none.
String? packNameIn(Map<String, Object?>? content) {
  final pack = content?['pack'];
  if (pack is! Map) return null;
  final name = pack['display_name'];
  return name is String && name.trim().isNotEmpty ? name.trim() : null;
}

String? _packAvatarIn(Map<String, Object?>? content) {
  final pack = content?['pack'];
  if (pack is! Map) return null;
  final url = pack['avatar_url'];
  return url is String && url.startsWith('mxc://') ? url : null;
}

/// The room packs [emoteRooms] has switched on, as (room, state key) pairs.
List<({String roomId, String stateKey})> enabledRoomPacks(
  Map<String, Object?>? emoteRooms,
) {
  final rooms = emoteRooms?['rooms'];
  if (rooms is! Map) return const [];
  return [
    for (final MapEntry(key: roomId, value: keys) in rooms.entries)
      if (roomId is String && keys is Map)
        for (final stateKey in keys.keys)
          if (stateKey is String) (roomId: roomId, stateKey: stateKey),
  ];
}

/// [emoteRooms] with the pack [roomId] offers under [stateKey] switched on or
/// off. Everything else in it — other clients' keys included — is kept.
Map<String, Object?> withRoomPack(
  Map<String, Object?>? emoteRooms,
  String roomId,
  String stateKey, {
  required bool enabled,
}) {
  final rooms = <String, Object?>{
    ...?(emoteRooms?['rooms'] as Map<String, Object?>?),
  };
  final keys = <String, Object?>{...?(rooms[roomId] as Map<String, Object?>?)};
  if (enabled) {
    keys.putIfAbsent(stateKey, () => <String, Object?>{});
  } else {
    keys.remove(stateKey);
  }
  if (keys.isEmpty) {
    rooms.remove(roomId);
  } else {
    rooms[roomId] = keys;
  }
  return {...?emoteRooms, 'rooms': rooms};
}

/// [userEmotes] with [sticker] added, or null when it is in there already.
///
/// The shortcode is the sticker's own unless the pack uses it for another
/// picture, then numbered. Marked `sticker` by itself, so a personal pack
/// another client made for custom emoji does not hide it from the picker.
Map<String, Object?>? withStickerSaved(
  Map<String, Object?>? userEmotes,
  Sticker sticker, {
  required String packName,
}) {
  final images = <String, Object?>{
    ...?(userEmotes?['images'] as Map<String, Object?>?),
  };
  for (final image in images.values) {
    if (image is Map && image['url'] == sticker.url) return null;
  }
  final base = _shortcodeFrom(
    sticker.shortcode.isNotEmpty ? sticker.shortcode : sticker.label,
  );
  var shortcode = base;
  for (var n = 2; images.containsKey(shortcode); n++) {
    shortcode = '$base-$n';
  }
  images[shortcode] = {
    'url': sticker.url,
    if (sticker.body != null && sticker.body!.isNotEmpty) 'body': sticker.body,
    if (sticker.info.isNotEmpty) 'info': sticker.info,
    'usage': ['sticker'],
  };
  final pack = <String, Object?>{
    ...?(userEmotes?['pack'] as Map<String, Object?>?),
  };
  pack.putIfAbsent('display_name', () => packName);
  return {...?userEmotes, 'images': images, 'pack': pack};
}

/// [userEmotes] without its stickers; custom emoji in it stay.
Map<String, Object?> withoutStickers(Map<String, Object?>? userEmotes) {
  final stickers = {for (final s in stickersIn(userEmotes)) s.shortcode};
  final images = <String, Object?>{
    ...?(userEmotes?['images'] as Map<String, Object?>?),
  }..removeWhere((key, _) => stickers.contains(key));
  return {...?userEmotes, 'images': images};
}

/// [userEmotes] with the pack renamed, or its name dropped for a null [name].
Map<String, Object?> withPackName(Map<String, Object?>? content, String? name) {
  final pack = <String, Object?>{
    ...?(content?['pack'] as Map<String, Object?>?),
  };
  if (name == null || name.trim().isEmpty) {
    pack.remove('display_name');
  } else {
    pack['display_name'] = name.trim();
  }
  return {...?content, 'pack': pack};
}

String _shortcodeFrom(String text) {
  final cleaned = text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}_-]+', unicode: true), '-')
      .replaceAll(RegExp('-+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
  return cleaned.isEmpty ? 'sticker' : cleaned;
}

/// [packs] in the user's [order]; packs it does not name follow, as they came.
List<StickerPack> inOrder(List<StickerPack> packs, List<String> order) {
  final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
  final indexed = [for (var i = 0; i < packs.length; i++) (i, packs[i])];
  indexed.sort((a, b) {
    final ra = rank[a.$2.id];
    final rb = rank[b.$2.id];
    if (ra != null && rb != null) return ra.compareTo(rb);
    if (ra != null) return -1;
    if (rb != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  return [for (final (_, pack) in indexed) pack];
}

/// The user's sticker packs, and what a chat can do with them.
///
/// An interface for the same reason as `DeviceManager`: the picker and the
/// settings screen are built and tested against a fake, and demo mode has one.
abstract class StickerPacks {
  /// The user's packs in their order, then — when [roomId] is given — the
  /// packs that room offers and the user has not added, which MSC2545 makes
  /// available inside the room. Packs without stickers are left out.
  List<StickerPack> packs({String? roomId});

  /// Every pack [roomId] offers, [StickerPack.enabled] saying which the user
  /// has added.
  List<StickerPack> offeredBy(String roomId);

  /// Packs offered by the user's rooms that they have not added.
  List<StickerPack> offeredElsewhere();

  /// Fires when packs, their order or their names changed, here or on
  /// another device.
  Stream<void> get changes;

  Future<void> addPack(StickerPack pack);

  /// Takes a room pack out of the user's packs. For the user's own pack it
  /// deletes the stickers saved in it.
  Future<void> removePack(StickerPack pack);

  /// Names [pack] [name]; null or blank goes back to the pack's own name.
  Future<void> renamePack(StickerPack pack, String? name);

  /// Puts the packs in the order of [ids].
  Future<void> reorder(List<String> ids);

  /// Adds the sticker of event [eventId] to the user's own pack. False when
  /// it is there already.
  Future<bool> saveSticker(
    String roomId,
    String eventId, {
    required String packName,
  });

  /// Joins [roomIdOrAlias] when the user is not in it yet and adds every
  /// pack it offers. Returns how many were added.
  Future<int> addPacksFromRoom(
    String roomIdOrAlias, {
    List<String> via = const [],
  });

  /// Sends [sticker] into [roomId] as an `m.sticker` event, into the thread
  /// under [threadRootId] when there is one.
  Future<void> send(String roomId, Sticker sticker, {String? threadRootId});

  /// The picture behind [mxc], from the cache, or fetched when [download].
  Future<Uint8List?> image(String mxc, {required bool download});
}

/// [StickerPacks] over a Matrix client.
class MatrixStickerPacks implements StickerPacks {
  MatrixStickerPacks(this._client) {
    _sync = _client.onSync.stream.where(_touchesPacks).listen((update) {
      // What `/sync` brought back is the truth from here on.
      for (final event in update.accountData ?? const <sdk.BasicEvent>[]) {
        _written.remove(event.type);
      }
      _changes.add(null);
    });
  }

  final sdk.Client _client;
  late final StreamSubscription<sdk.SyncUpdate> _sync;
  final _changes = StreamController<void>.broadcast();

  void dispose() {
    unawaited(_sync.cancel());
    unawaited(_changes.close());
  }

  /// Account data written here and not yet back from `/sync`, so a reorder
  /// or a saved sticker shows at once rather than after the round trip.
  final Map<String, Map<String, Object?>> _written = {};

  Map<String, Object?>? _accountData(String type) =>
      _written[type] ?? _client.accountData[type]?.content;

  Future<void> _write(String type, Map<String, Object?> content) async {
    _written[type] = content;
    _changes.add(null);
    try {
      await _client.setAccountData(_client.userID!, type, content);
    } on Object {
      _written.remove(type);
      _changes.add(null);
      rethrow;
    }
  }

  StickerPrefs get _prefs =>
      StickerPrefs.fromJson(_accountData(kStickerPrefsType));

  StickerPack? _personal() {
    final content = _accountData(kUserEmotesType);
    final stickers = stickersIn(content);
    if (stickers.isEmpty) return null;
    final own = packNameIn(content);
    return StickerPack(
      id: kPersonalPackId,
      name: own ?? '',
      originalName: own,
      avatarUrl: _packAvatarIn(content),
      stickers: stickers,
    );
  }

  StickerPack? _roomPack(
    sdk.Room room,
    String stateKey, {
    required bool enabled,
  }) {
    final content = room.getState(kRoomEmotesType, stateKey)?.content;
    final stickers = stickersIn(content);
    if (stickers.isEmpty) return null;
    final own = packNameIn(content);
    final id = roomPackId(room.id, stateKey);
    return StickerPack(
      id: id,
      name: _prefs.names[id] ?? own ?? room.getLocalizedDisplayname(),
      originalName: own ?? room.getLocalizedDisplayname(),
      avatarUrl: _packAvatarIn(content) ?? room.avatar?.toString(),
      stickers: stickers,
      roomId: room.id,
      stateKey: stateKey,
      enabled: enabled,
    );
  }

  Set<String> get _enabledIds => {
    for (final p in enabledRoomPacks(_accountData(kEmoteRoomsType)))
      roomPackId(p.roomId, p.stateKey),
  };

  @override
  List<StickerPack> packs({String? roomId}) {
    final mine = <StickerPack>[
      ?_personal(),
      for (final p in enabledRoomPacks(_accountData(kEmoteRoomsType)))
        if (_client.getRoomById(p.roomId) case final room?)
          ?_roomPack(room, p.stateKey, enabled: true),
    ];
    return [
      ...inOrder(mine, _prefs.order),
      if (roomId != null)
        for (final pack in offeredBy(roomId))
          if (!pack.enabled) pack,
    ];
  }

  @override
  List<StickerPack> offeredBy(String roomId) {
    final room = _client.getRoomById(roomId);
    if (room == null) return const [];
    final enabled = _enabledIds;
    final states = room.states[kRoomEmotesType] ?? const {};
    return [
      for (final stateKey in states.keys)
        ?_roomPack(
          room,
          stateKey,
          enabled: enabled.contains(roomPackId(roomId, stateKey)),
        ),
    ];
  }

  @override
  List<StickerPack> offeredElsewhere() => [
    for (final room in _client.rooms)
      if (room.membership == sdk.Membership.join)
        for (final pack in offeredBy(room.id))
          if (!pack.enabled) pack,
  ];

  @override
  Stream<void> get changes => _changes.stream;

  static bool _touchesPacks(sdk.SyncUpdate update) {
    if (update.accountData?.any((e) => _types.contains(e.type)) ?? false) {
      return true;
    }
    for (final room
        in update.rooms?.join?.values ?? const <sdk.JoinedRoomUpdate>[]) {
      final events = [...?room.state, ...?room.timeline?.events];
      if (events.any((e) => e.type == kRoomEmotesType)) return true;
    }
    return false;
  }

  static const _types = {kUserEmotesType, kEmoteRoomsType, kStickerPrefsType};

  @override
  Future<void> addPack(StickerPack pack) async {
    final roomId = pack.roomId;
    if (roomId == null) return;
    await _write(
      kEmoteRoomsType,
      withRoomPack(
        _accountData(kEmoteRoomsType),
        roomId,
        pack.stateKey,
        enabled: true,
      ),
    );
  }

  @override
  Future<void> removePack(StickerPack pack) async {
    final roomId = pack.roomId;
    if (roomId == null) {
      await _write(
        kUserEmotesType,
        withoutStickers(_accountData(kUserEmotesType)),
      );
      return;
    }
    await _write(
      kEmoteRoomsType,
      withRoomPack(
        _accountData(kEmoteRoomsType),
        roomId,
        pack.stateKey,
        enabled: false,
      ),
    );
  }

  @override
  Future<void> renamePack(StickerPack pack, String? name) async {
    // The user's own pack carries its name where every client reads it. A
    // room's pack is the room's to name; the user's name for it stays theirs.
    if (pack.isPersonal) {
      await _write(
        kUserEmotesType,
        withPackName(_accountData(kUserEmotesType), name),
      );
      return;
    }
    final prefs = _prefs;
    final names = {...prefs.names};
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == pack.originalName) {
      names.remove(pack.id);
    } else {
      names[pack.id] = trimmed;
    }
    await _write(
      kStickerPrefsType,
      StickerPrefs(order: prefs.order, names: names).toJson(),
    );
  }

  @override
  Future<void> reorder(List<String> ids) async {
    final prefs = _prefs;
    await _write(
      kStickerPrefsType,
      StickerPrefs(order: ids, names: prefs.names).toJson(),
    );
  }

  @override
  Future<bool> saveSticker(
    String roomId,
    String eventId, {
    required String packName,
  }) async {
    final room = _client.getRoomById(roomId);
    final event = await room?.getEventById(eventId);
    if (room == null || event == null) {
      throw StateError('Sticker $eventId not found');
    }
    final content = event.content;
    var url = content['url'] as String?;
    if (url == null && content['file'] is Map) {
      // A bridge that encrypts its uploads sends the sticker as ciphertext,
      // and a pack cannot hold that: decrypt it and put the picture up as is.
      final file = await event.downloadAndDecryptAttachment();
      url = (await _client.uploadContent(
        file.bytes,
        filename: file.name,
        contentType: file.mimeType,
      )).toString();
    }
    if (url == null) throw StateError('Sticker $eventId has no picture');
    final eventInfo = content['info'];
    final info = <String, Object?>{
      if (eventInfo is Map<String, Object?>)
        for (final key in const ['w', 'h', 'mimetype', 'size'])
          key: ?eventInfo[key],
    };
    final body = content['body'] as String?;
    final saved = withStickerSaved(
      _accountData(kUserEmotesType),
      Sticker(url: url, shortcode: body ?? '', body: body, info: info),
      packName: packName,
    );
    if (saved == null) return false;
    await _write(kUserEmotesType, saved);
    return true;
  }

  @override
  Future<int> addPacksFromRoom(
    String roomIdOrAlias, {
    List<String> via = const [],
  }) async {
    var room = roomIdOrAlias.startsWith('#')
        ? _client.getRoomByAlias(roomIdOrAlias)
        : _client.getRoomById(roomIdOrAlias);
    if (room == null || room.membership != sdk.Membership.join) {
      final roomId = await _client.joinRoom(roomIdOrAlias, via: via);
      room = _client.getRoomById(roomId);
      if (room == null || room.membership != sdk.Membership.join) {
        await _client.waitForRoomInSync(roomId, join: true);
        room = _client.getRoomById(roomId);
      }
      if (room == null) return 0;
    }
    final offered = offeredBy(room.id).where((p) => !p.enabled).toList();
    var emoteRooms = _accountData(kEmoteRoomsType);
    for (final pack in offered) {
      emoteRooms = withRoomPack(
        emoteRooms,
        room.id,
        pack.stateKey,
        enabled: true,
      );
    }
    if (offered.isNotEmpty) await _write(kEmoteRoomsType, emoteRooms!);
    return offered.length;
  }

  @override
  Future<void> send(
    String roomId,
    Sticker sticker, {
    String? threadRootId,
  }) async {
    final room = _client.getRoomById(roomId);
    if (room == null) throw StateError('Room $roomId not found');
    await room.sendEvent(
      sticker.eventContent(),
      type: sdk.EventTypes.Sticker,
      threadRootEventId: threadRootId,
    );
  }

  @override
  Future<Uint8List?> image(String mxc, {required bool download}) async {
    final uri = Uri.tryParse(mxc);
    if (uri == null || !uri.isScheme('mxc')) return null;
    // Cached under its own key: the SDK keeps originals under the bare mxc
    // URI, and a 256-pixel thumbnail must not stand in for one of those.
    final key = uri.replace(queryParameters: {'sticker': '256'});
    final database = _client.database;
    final cached = await database.getFile(key);
    if (cached != null) return cached;
    if (!download) return null;
    final url = await uri.getThumbnailUri(
      _client,
      width: 256,
      height: 256,
      method: sdk.ThumbnailMethod.scale,
      animated: true,
    );
    final response = await _client.httpClient.get(
      url,
      headers: mediaAuthHeaders(_client),
    );
    if (response.statusCode != 200) return null;
    final bytes = response.bodyBytes;
    await database.storeFile(key, bytes, DateTime.now().millisecondsSinceEpoch);
    return bytes;
  }
}
