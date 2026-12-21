import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/chat_repository.dart';
import 'providers.dart';

/// Every pinned chat in [chats], in the order the inbox shows them.
List<Chat> pinnedInOrder(Iterable<Chat> chats) =>
    [
      for (final c in chats)
        if (c.pinned) c,
    ]..sort((a, b) {
      final byPin = PinOrder.compare(a.pinOrder, b.pinOrder);
      return byPin != 0 ? byPin : Chat.byActivity(a, b);
    });

List<(String, double?)> _orders(List<Chat> pins) => [
  for (final c in pins) (c.id, c.pinOrder),
];

/// Pins [chatId] first among the pins in [chats], every chat the account
/// has. A newly pinned chat always goes to the top.
Future<void> pinChat(
  ChatRepository repository,
  List<Chat> chats,
  String chatId,
) async {
  final orders = PinOrder.pinFirst(_orders(pinnedInOrder(chats)), chatId);
  final own = orders.remove(chatId);
  if (orders.isNotEmpty) await repository.setPinOrders(orders);
  await repository.setPinned(chatId, pinned: true, order: own);
}

/// Moves the pinned [chatId] to [to] among [shown], the pins in the order
/// the inbox shows them right now — a network filter may hide some of the
/// pins in [chats]. Hidden pins keep their place: the chat lands right
/// after the pin shown before it, or right before the first one shown.
Future<void> movePinnedChat(
  ChatRepository repository,
  List<Chat> chats,
  List<Chat> shown,
  String chatId,
  int to,
) async {
  final all = pinnedInOrder(chats);
  final visible = [
    for (final c in shown)
      if (c.pinned && c.id != chatId) c.id,
  ];
  if (!all.any((c) => c.id == chatId) || to < 0) return;
  final rest = [
    for (final c in all)
      if (c.id != chatId) c.id,
  ];
  final int index;
  if (visible.isEmpty) {
    index = to == 0 ? 0 : rest.length;
  } else if (to == 0) {
    index = rest.indexOf(visible.first);
  } else {
    final before = visible[(to - 1).clamp(0, visible.length - 1)];
    index = rest.indexOf(before) + 1;
  }
  final orders = PinOrder.move(_orders(all), chatId, index);
  if (orders.isNotEmpty) await repository.setPinOrders(orders);
}

/// [pinChat] and [movePinnedChat] for a widget: the repository and every
/// chat the account has, read off the providers.
extension ChatPins on WidgetRef {
  Future<void> setChatPinned(String chatId, {required bool pinned}) {
    final repository = read(chatRepositoryProvider);
    if (!pinned) return repository.setPinned(chatId, pinned: false);
    final chats = read(chatsProvider).value ?? const <Chat>[];
    return pinChat(repository, chats, chatId);
  }

  /// Moves [chatId] [by] places among the pins in [shown]: -1 up, 1 down.
  Future<void> movePin(String chatId, List<Chat> shown, {required int by}) {
    final pins = [
      for (final c in shown)
        if (c.pinned) c.id,
    ];
    final from = pins.indexOf(chatId);
    final to = from + by;
    if (from < 0 || to < 0 || to >= pins.length) return Future.value();
    return moveTo(chatId, shown, to);
  }

  /// Moves [chatId] to [to] among the pins in [shown].
  Future<void> moveTo(String chatId, List<Chat> shown, int to) =>
      movePinnedChat(
        read(chatRepositoryProvider),
        read(chatsProvider).value ?? const <Chat>[],
        shown,
        chatId,
        to,
      );
}
