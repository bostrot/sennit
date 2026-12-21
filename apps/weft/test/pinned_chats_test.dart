import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_pins.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/inbox/pinned_chats_sliver.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// Pins in the user's own order: where a new pin goes, what a move writes,
/// and the drag and the actions that make one.
class _Pins extends DemoChatRepository {
  _Pins() : super(uploadTick: Duration.zero);

  final writes = <Map<String, double>>[];
  final pins = <(String, bool, double?)>[];

  @override
  Future<void> setPinned(String chatId, {required bool pinned, double? order}) {
    pins.add((chatId, pinned, order));
    return super.setPinned(chatId, pinned: pinned, order: order);
  }

  @override
  Future<void> setPinOrders(Map<String, double> orders) {
    writes.add(orders);
    return super.setPinOrders(orders);
  }
}

Chat _pin(String id, double? order, {ChatNetwork net = ChatNetwork.whatsapp}) =>
    Chat(
      id: id,
      title: id,
      sources: [ChatSource(roomId: id, network: net)],
      pinned: true,
      pinOrder: order,
    );

void main() {
  group('pinChat and movePinnedChat', () {
    late _Pins repo;
    setUp(() => repo = _Pins());
    tearDown(() => repo.dispose());

    test('a new pin goes to the top, writing only itself', () async {
      final chats = [
        _pin('a', 0.4),
        _pin('b', 0.6),
        const Chat(id: 'n', title: 'n', sources: []),
      ];
      await pinChat(repo, chats, 'n');
      expect(repo.writes, isEmpty);
      expect(repo.pins.single.$1, 'n');
      expect(repo.pins.single.$2, isTrue);
      expect(repo.pins.single.$3, closeTo(0.2, 1e-12));
    });

    test('a move writes one order, between the neighbours shown', () async {
      final chats = [_pin('a', 0.2), _pin('b', 0.4), _pin('c', 0.6)];
      await movePinnedChat(repo, chats, chats, 'c', 0);
      expect(repo.writes, [
        {'c': closeTo(0.1, 1e-12)},
      ]);
    });

    test('pins a filter hides keep their place', () async {
      final hidden = _pin('h', 0.3, net: ChatNetwork.signal);
      final chats = [_pin('a', 0.2), hidden, _pin('b', 0.4), _pin('c', 0.6)];
      final shown = [chats[0], chats[2], chats[3]];
      // "c" dropped between "a" and "b" as shown: right after "a", so
      // before the hidden "h" as well.
      await movePinnedChat(repo, chats, shown, 'c', 1);
      expect(repo.writes.single['c'], closeTo(0.25, 1e-12));
    });
  });

  group('PinnedChatsSliver', () {
    late _Pins repo;
    setUp(() => repo = _Pins());
    tearDown(() => repo.dispose());

    Future<void> pump(WidgetTester tester, List<Chat> chats) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(repo),
            chatsProvider.overrideWith((ref) => Stream.value(chats)),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            // Watched, as the inbox does, so a move reads the account's chats.
            home: Consumer(
              builder: (context, ref, _) {
                ref.watch(chatsProvider);
                return Scaffold(
                  body: CustomScrollView(
                    slivers: [
                      PinnedChatsSliver(
                        chats: chats,
                        count: reorderablePinCount(chats),
                        indexOf: (key) => key is ValueKey<String>
                            ? chats.indexWhere((c) => c.id == key.value)
                            : null,
                        rowBuilder: (i) => SizedBox(
                          key: ValueKey(chats[i].id),
                          height: 60,
                          child: Text(chats[i].title),
                        ),
                        onHold: (_) {},
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a mouse drags a pin to another place', (tester) async {
      final chats = [_pin('a', 0.2), _pin('b', 0.4), _pin('c', 0.6)];
      await pump(tester, chats);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('c')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(0, -15));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      // Dropped above "b": "c" now sits between "a" and "b" — one write.
      expect(repo.writes, hasLength(1));
      expect(repo.writes.single.keys, ['c']);
    });

    testWidgets('a screen reader moves a pin up or down', (tester) async {
      final handle = tester.ensureSemantics();
      final chats = [_pin('a', 0.2), _pin('b', 0.4)];
      await pump(tester, chats);
      final node = tester.getSemantics(find.text('b'));
      final moveUp = node
          .getSemanticsData()
          .customSemanticsActionIds!
          .map(CustomSemanticsAction.getAction)
          .firstWhere((a) => a!.label == 'Move up')!;
      expect(
        node
            .getSemanticsData()
            .customSemanticsActionIds!
            .map(CustomSemanticsAction.getAction)
            .map((a) => a!.label),
        isNot(contains('Move down')),
      );
      node.owner!.performAction(
        node.id,
        SemanticsAction.customAction,
        CustomSemanticsAction.getIdentifier(moveUp),
      );
      await tester.pumpAndSettle();
      expect(repo.writes.single['b'], closeTo(0.1, 1e-12));
      handle.dispose();
    });
  });
}
