import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// The MSC2545 rules, without a homeserver: which images are stickers, and
/// what saving, adding, removing and renaming write into account data.
void main() {
  const parrot = Sticker(
    url: 'mxc://example.org/parrot',
    shortcode: 'parrot',
    body: 'Party parrot',
    info: {'w': 256, 'h': 256, 'mimetype': 'image/webp'},
  );

  group('stickersIn', () {
    test('keeps stickers and images with no usage, drops custom emoji', () {
      final stickers = stickersIn({
        'pack': {'display_name': 'Mixed'},
        'images': {
          'wave': {
            'url': 'mxc://a/wave',
            'usage': ['sticker'],
          },
          'smile': {
            'url': 'mxc://a/smile',
            'usage': ['emoticon'],
          },
          'both': {'url': 'mxc://a/both'},
        },
      });
      expect([for (final s in stickers) s.shortcode], ['wave', 'both']);
    });

    test("an image's own usage overrides the pack's", () {
      final stickers = stickersIn({
        'pack': {
          'usage': ['emoticon'],
        },
        'images': {
          'smile': {'url': 'mxc://a/smile'},
          'cat': {
            'url': 'mxc://a/cat',
            'usage': ['sticker'],
          },
        },
      });
      expect([for (final s in stickers) s.shortcode], ['cat']);
    });

    test('ignores broken images instead of failing the pack', () {
      final stickers = stickersIn({
        'images': {
          'bad': {'body': 'no url'},
          'web': {'url': 'https://example.org/x.png'},
          'ok': {'url': 'mxc://a/ok'},
        },
      });
      expect([for (final s in stickers) s.shortcode], ['ok']);
    });

    test('reads the legacy short map', () {
      final stickers = stickersIn({
        'short': {':cat:': 'mxc://a/cat'},
      });
      expect(stickers.single.shortcode, 'cat');
    });
  });

  group('Sticker', () {
    test('sends as m.sticker content with its info', () {
      expect(parrot.eventContent(), {
        'body': 'Party parrot',
        'url': 'mxc://example.org/parrot',
        'info': {'w': 256, 'h': 256, 'mimetype': 'image/webp'},
      });
    });

    test('round-trips through json for the recents', () {
      expect(Sticker.fromJson(parrot.toJson()), parrot);
      expect(Sticker.fromJson(parrot.toJson()).info, parrot.info);
    });

    test('is labelled by its shortcode when it has no body', () {
      const bare = Sticker(url: 'mxc://a/b', shortcode: 'blob');
      expect(bare.label, 'blob');
      expect(bare.eventContent()['body'], 'blob');
    });
  });

  group('withStickerSaved', () {
    test('creates the personal pack, marked for stickers', () {
      final saved = withStickerSaved(null, parrot, packName: 'My stickers')!;
      expect(saved['pack'], {'display_name': 'My stickers'});
      final image = (saved['images']! as Map)['parrot'] as Map;
      expect(image['url'], parrot.url);
      expect(image['usage'], ['sticker']);
      expect(stickersIn(saved).single.url, parrot.url);
    });

    test('keeps the pack name, other images and unknown keys', () {
      final saved = withStickerSaved(
        {
          'pack': {'display_name': 'Mine'},
          'images': {
            'smile': {
              'url': 'mxc://a/smile',
              'usage': ['emoticon'],
            },
          },
          'x.custom': true,
        },
        parrot,
        packName: 'My stickers',
      )!;
      expect((saved['pack']! as Map)['display_name'], 'Mine');
      expect((saved['images']! as Map).keys, ['smile', 'parrot']);
      expect(saved['x.custom'], true);
    });

    test('returns null for a sticker already saved', () {
      final once = withStickerSaved(null, parrot, packName: 'p');
      expect(withStickerSaved(once, parrot, packName: 'p'), isNull);
    });

    test('numbers a shortcode another picture already uses', () {
      final once = withStickerSaved(null, parrot, packName: 'p');
      final twice = withStickerSaved(
        once,
        const Sticker(url: 'mxc://b/other', shortcode: 'parrot'),
        packName: 'p',
      )!;
      expect((twice['images']! as Map).keys, ['parrot', 'parrot-2']);
    });

    test('makes a shortcode out of a description', () {
      final saved = withStickerSaved(
        null,
        const Sticker(url: 'mxc://a/b', shortcode: 'Thumbs up! 👍'),
        packName: 'p',
      )!;
      expect((saved['images']! as Map).keys.single, 'thumbs-up');
    });
  });

  group('withoutStickers', () {
    test('removes the stickers and keeps custom emoji', () {
      final content = withoutStickers({
        'images': {
          'smile': {
            'url': 'mxc://a/smile',
            'usage': ['emoticon'],
          },
          'cat': {
            'url': 'mxc://a/cat',
            'usage': ['sticker'],
          },
        },
      });
      expect((content['images']! as Map).keys, ['smile']);
    });
  });

  group('room packs', () {
    test('enabling adds the room and state key, keeping the rest', () {
      final rooms = withRoomPack(
        {
          'rooms': {
            '!a:x': {'': {}},
          },
        },
        '!b:x',
        'cats',
        enabled: true,
      );
      expect(enabledRoomPacks(rooms), [
        (roomId: '!a:x', stateKey: ''),
        (roomId: '!b:x', stateKey: 'cats'),
      ]);
    });

    test('disabling the last pack of a room drops the room', () {
      final rooms = withRoomPack(
        {
          'rooms': {
            '!a:x': {'': {}},
          },
        },
        '!a:x',
        '',
        enabled: false,
      );
      expect(rooms['rooms'], isEmpty);
    });

    test('ids are stable per room and state key', () {
      expect(roomPackId('!a:x', ''), isNot(roomPackId('!a:x', 'cats')));
    });
  });

  group('names and order', () {
    test('renaming sets and clears the display name', () {
      final named = withPackName({'images': {}}, '  Cats ');
      expect(packNameIn(named), 'Cats');
      expect(packNameIn(withPackName(named, ' ')), isNull);
    });

    test('prefs round-trip and drop blank names', () {
      final prefs = StickerPrefs.fromJson({
        'order': ['b', 'a', 3],
        'names': {'a': 'Alpha', 'b': ' '},
      });
      expect(prefs.order, ['b', 'a']);
      expect(prefs.names, {'a': 'Alpha'});
      expect(StickerPrefs.fromJson(prefs.toJson()).order, ['b', 'a']);
    });

    test('orders named packs first, the rest as they came', () {
      StickerPack pack(String id) =>
          StickerPack(id: id, name: id, stickers: const [parrot]);
      final ordered = inOrder(
        [pack('a'), pack('b'), pack('c'), pack('d')],
        ['c', 'gone', 'a'],
      );
      expect([for (final p in ordered) p.id], ['c', 'a', 'b', 'd']);
    });
  });
}
