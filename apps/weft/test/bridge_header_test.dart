import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_bar.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';

const _room = '!bridge:example.org';
const _second = '!second:example.org';
const _picture = 'https://example.org/_matrix/media/bridge.png';

/// An invented `m.bridge` state, read the way a room's is.
ChatSource _leg(String roomId, String id, {String? name, String? picture}) {
  final content = <String, Object?>{
    'bridgebot': '@${id}bot:example.org',
    'protocol': {'id': id, 'displayname': ?name},
  };
  final bridge = unknownBridgeFromStateContent(content);
  return ChatSource(
    roomId: roomId,
    network: networkFromBridgeStateContent(content),
    bridge: bridge == null || picture == null
        ? bridge
        : BridgeIdentity(id: bridge.id, name: bridge.name, avatarUrl: picture),
  );
}

class _Repository extends DemoChatRepository {
  _Repository(this.chat);

  final Chat chat;

  @override
  Stream<List<Chat>> watchChats() =>
      super.watchChats().map((chats) => [...chats, chat]);

  @override
  Future<MergedTimeline> timelineFor(String chatId) async =>
      MergedTimeline(sources: [_NoMessages()]);
}

class _NoMessages extends TimelineSource {
  @override
  String get roomId => _room;

  @override
  ChatNetwork get network => ChatNetwork.unknown;

  @override
  List<WeftMessage> get loaded => const [];

  @override
  bool get hasMore => false;

  @override
  Future<int> loadMore({int count = 30}) async => 0;
}

Chat _chat(List<ChatSource> sources, {bool group = false}) => Chat(
  id: _room,
  title: 'Relay friend',
  sources: sources,
  isGroup: group,
  participantCount: group ? 4 : null,
  activityAt: DemoChatRepository.fixtureNow,
);

Future<void> _open(
  WidgetTester tester,
  Chat chat, {
  Size size = const Size(390, 780),
  WeftThemeMode mode = WeftThemeMode.light,
  WeftGoldenVariant variant = weftGoldenBaseline,
}) => pumpWeft(
  tester,
  ChatView(chatId: chat.id),
  size: size,
  mode: mode,
  variant: variant,
  repository: _Repository(chat),
);

Finder _inBar(Finder finder) =>
    find.descendant(of: find.byType(ChatBarShell), matching: finder);

Finder _barText(String text) => _inBar(find.textContaining(text));

void main() {
  setUpAll(loadGoldenFonts);
  tearDown(() => weftAvatarImageOverride = null);

  testWidgets('a bridge of its own is named in the header, with a radio '
      'icon for MeshCore', (tester) async {
    await _open(tester, _chat([_leg(_room, 'meshcore', name: 'MeshCore')]));
    expect(_barText('MeshCore'), findsOneWidget);
    expect(_barText('Unknown'), findsNothing);
    expect(_inBar(find.byIcon(Icons.cell_tower_rounded)), findsOneWidget);
  });

  testWidgets('a group keeps its member count', (tester) async {
    await _open(
      tester,
      _chat([_leg(_room, 'meshcore', name: 'MeshCore')], group: true),
    );
    expect(_barText('MeshCore'), findsOneWidget);
    expect(_barText('5'), findsOneWidget);
  });

  testWidgets('a merged chat names and counts its bridges as the inbox does', (
    tester,
  ) async {
    final chat = _chat([
      _leg(_room, 'meshcore', name: 'MeshCore'),
      _leg(_second, 'fancynewapp', name: 'Fancy Chat'),
    ]);
    expect(chat.inboxNetworks, hasLength(2));
    await _open(tester, chat, size: const Size(900, 780));
    expect(_barText('Unknown'), findsNothing);
    final countsNetworks = tester
        .element(find.byType(ChatBarShell))
        .design
        .bar
        .countsNetworks;
    if (countsNetworks) {
      expect(_barText('2 networks'), findsOneWidget);
    } else {
      expect(_barText('MeshCore'), findsOneWidget);
      expect(_barText('Fancy Chat'), findsOneWidget);
    }
  });

  testWidgets('a bridge calling itself Signal is not Signal', (tester) async {
    final chat = _chat([_leg(_room, 'notsignal', name: 'Signal')]);
    expect(chat.sources.single.network, ChatNetwork.unknown);
    await _open(tester, chat);
    expect(_barText('Signal'), findsOneWidget);
    final badge = tester.widget<NetworkGlyph>(
      _inBar(find.byType(NetworkGlyph)),
    );
    expect(badge.network, ChatNetwork.unknown);
    expect(_inBar(find.byIcon(Icons.hub_rounded)), findsOneWidget);
  });

  testWidgets('the bridge\'s own picture is shown', (tester) async {
    final asked = <String>[];
    weftAvatarImageOverride = (url) {
      asked.add(url);
      return MemoryImage(kPixel);
    };
    await _open(
      tester,
      _chat([_leg(_room, 'meshcore', name: 'MeshCore', picture: _picture)]),
    );
    await tester.runAsync(
      () => precacheImage(
        MemoryImage(kPixel),
        tester.element(find.byType(ChatBarShell)),
      ),
    );
    await tester.pumpAndSettle();
    expect(asked, contains(_picture));
    expect(_inBar(find.byType(Image)), findsOneWidget);
    expect(_inBar(find.byIcon(Icons.cell_tower_rounded)), findsNothing);
  });

  for (final (id, icon) in [
    ('meshcore', Icons.cell_tower_rounded),
    ('fancynewapp', Icons.hub_rounded),
  ]) {
    testWidgets('a picture that fails to load falls back for $id', (
      tester,
    ) async {
      weftAvatarImageOverride = (_) => MemoryImage(Uint8List.fromList([1, 2]));
      await _open(tester, _chat([_leg(_room, id, picture: _picture)]));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(_inBar(find.byIcon(icon)), findsOneWidget);
    });
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    for (final locale in ['en', 'ar']) {
      testWidgets('a long name stays on one line: 360 px, 200 % text, '
          '$locale, ${mode.name}', (tester) async {
        final chat = _chat([
          _leg(
            _room,
            'meshcore',
            name: 'Mesh\u202ECore long range radio\nrelay of the north',
          ),
        ], group: true);
        final name = chat.sources.single.bridge!.name;
        expect(name.runes.length, lessThanOrEqualTo(24));
        expect(name, isNot(contains('\u202E')));
        expect(name, isNot(contains('\n')));
        await _open(
          tester,
          chat,
          size: const Size(360, 740),
          mode: mode,
          variant: WeftGoldenVariant(
            name: 'large-$locale',
            locale: Locale(locale),
            textScale: 2,
          ),
        );
        expect(tester.takeException(), isNull);
        final line = _barText('MeshCore long');
        expect(line, findsOneWidget);
        final text = tester.widget<Text>(line);
        expect(text.maxLines, 1);
        expect(text.overflow, TextOverflow.ellipsis);
        final box = tester.getRect(line);
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(360));
      });
    }
  }
}
