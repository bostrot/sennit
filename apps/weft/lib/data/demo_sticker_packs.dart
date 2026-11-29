import 'dart:async';
import 'dart:typed_data';

import 'package:weft_matrix/weft_matrix.dart';

/// [StickerPacks] held in memory: demo mode's packs, and the tests' fake.
///
/// Behaves like the Matrix one where the screens can tell — the user's packs
/// in their order, a room's own packs offered inside it, saving into the
/// personal pack — with nothing behind it but lists.
class DemoStickerPacks implements StickerPacks {
  DemoStickerPacks({
    List<StickerPack>? mine,
    Map<String, List<StickerPack>>? offered,
    Map<String, Uint8List>? images,
  }) : _mine = mine ?? _demoPacks(),
       _offered = offered ?? _demoOffered(),
       _images = images ?? const {};

  List<StickerPack> _mine;
  final Map<String, List<StickerPack>> _offered;
  final Map<String, Uint8List> _images;
  final _changes = StreamController<void>.broadcast();

  /// What [send] sent, in order, for tests to read.
  final List<(String, Sticker)> sent = [];

  /// Rooms [addPacksFromRoom] was asked for.
  final List<String> joined = [];

  void _changed() => _changes.add(null);

  @override
  List<StickerPack> packs({String? roomId}) => [
    for (final pack in _mine)
      if (pack.stickers.isNotEmpty) pack,
    if (roomId != null)
      for (final pack in offeredBy(roomId))
        if (!pack.enabled) pack,
  ];

  @override
  List<StickerPack> offeredBy(String roomId) => [
    for (final pack in _offered[roomId] ?? const <StickerPack>[])
      pack.copyWith(enabled: _mine.any((p) => p.id == pack.id)),
  ];

  @override
  List<StickerPack> offeredElsewhere() => [
    for (final roomId in _offered.keys)
      for (final pack in offeredBy(roomId))
        if (!pack.enabled) pack,
  ];

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<void> addPack(StickerPack pack) async {
    if (_mine.any((p) => p.id == pack.id)) return;
    _mine = [..._mine, pack.copyWith(enabled: true)];
    _changed();
  }

  @override
  Future<void> removePack(StickerPack pack) async {
    _mine = [
      for (final p in _mine)
        if (p.id != pack.id) p,
    ];
    _changed();
  }

  @override
  Future<void> renamePack(StickerPack pack, String? name) async {
    final trimmed = name?.trim() ?? '';
    _mine = [
      for (final p in _mine)
        if (p.id == pack.id)
          p.copyWith(name: trimmed.isEmpty ? (p.originalName ?? '') : trimmed)
        else
          p,
    ];
    _changed();
  }

  @override
  Future<void> reorder(List<String> ids) async {
    _mine = inOrder(_mine, ids);
    _changed();
  }

  @override
  Future<bool> saveSticker(
    String roomId,
    String eventId, {
    required String packName,
  }) async {
    final sticker = Sticker(url: 'mxc://demo/$eventId', shortcode: eventId);
    final personal = _mine.where((p) => p.isPersonal).firstOrNull;
    if (personal != null && personal.stickers.contains(sticker)) return false;
    final updated = StickerPack(
      id: kPersonalPackId,
      name: personal?.name ?? '',
      originalName: personal?.originalName,
      stickers: [...?personal?.stickers, sticker],
    );
    _mine = personal == null
        ? [updated, ..._mine]
        : [
            for (final p in _mine)
              if (p.isPersonal) updated else p,
          ];
    _changed();
    return true;
  }

  @override
  Future<int> addPacksFromRoom(
    String roomIdOrAlias, {
    List<String> via = const [],
  }) async {
    joined.add(roomIdOrAlias);
    final offered = [
      for (final pack in offeredBy(roomIdOrAlias))
        if (!pack.enabled) pack,
    ];
    for (final pack in offered) {
      await addPack(pack);
    }
    return offered.length;
  }

  @override
  Future<void> send(
    String roomId,
    Sticker sticker, {
    String? threadRootId,
  }) async {
    sent.add((roomId, sticker));
  }

  @override
  Future<Uint8List?> image(String mxc, {required bool download}) async =>
      _images[mxc];
}

List<Sticker> _stickers(String pack, List<String> names) => [
  for (final name in names)
    Sticker(url: 'mxc://demo/$pack-$name', shortcode: name, body: name),
];

List<StickerPack> _demoPacks() => [
  StickerPack(
    id: kPersonalPackId,
    name: '',
    stickers: _stickers('mine', ['wave', 'thanks', 'coffee']),
  ),
  StickerPack(
    id: roomPackId('!cats:demo', ''),
    name: 'Cats',
    originalName: 'Cats',
    roomId: '!cats:demo',
    stickers: _stickers('cats', ['loaf', 'blep', 'zoom', 'sleepy']),
  ),
];

Map<String, List<StickerPack>> _demoOffered() => {
  '!birds:demo': [
    StickerPack(
      id: roomPackId('!birds:demo', ''),
      name: 'Birds',
      originalName: 'Birds',
      roomId: '!birds:demo',
      enabled: false,
      stickers: _stickers('birds', ['parrot', 'owl']),
    ),
  ],
};
