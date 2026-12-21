import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/chat_pins.dart';
import '../../app/localisation.dart';

/// Whether [chats], the inbox in the order shown, starts with pins that a
/// drag can put in another order: two or more of them.
int reorderablePinCount(List<Chat> chats) {
  var n = 0;
  while (n < chats.length && chats[n].pinned) {
    n++;
  }
  return n >= 2 ? n : 0;
}

/// The pinned rows at the top of an inbox list, in an order a drag changes.
///
/// A mouse drags a row straight away; a finger holds it first. A finger that
/// holds and lets go without moving has asked for what holding a row always
/// meant — [onHold], the preview — so the rows it builds take no long-press
/// of their own. The order is stored on the pins themselves and synced; see
/// [movePinnedChat].
///
/// The screen reader, and anyone without a drag, gets the same as actions:
/// look, move up, move down.
class PinnedChatsSliver extends ConsumerStatefulWidget {
  const PinnedChatsSliver({
    super.key,
    required this.chats,
    required this.count,
    required this.indexOf,
    required this.rowBuilder,
    required this.onHold,
  });

  /// The whole inbox as shown; the first [count] are the pins.
  final List<Chat> chats;
  final int count;

  /// Where a row's key is in [chats], for `findChildIndexCallback`.
  final int? Function(Key key) indexOf;

  /// The row for `chats[index]`, which must not handle a long-press.
  final Widget Function(int index) rowBuilder;

  final void Function(String chatId) onHold;

  @override
  ConsumerState<PinnedChatsSliver> createState() => _PinnedChatsSliverState();
}

class _PinnedChatsSliverState extends ConsumerState<PinnedChatsSliver> {
  int? _from;
  bool _byTouch = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = widget.count;
    return SliverReorderableList(
      itemCount: count,
      findChildIndexCallback: (key) {
        final i = widget.indexOf(key);
        return i == null || i >= count ? null : i;
      },
      onReorderStart: (index) => _from = index,
      onReorderEnd: (insert) {
        final from = _from;
        _from = null;
        // The insert index counts the row being dragged, so a row let go
        // where it was picked up reads as its own index or the next.
        if (from != null &&
            _byTouch &&
            (insert == from || insert == from + 1)) {
          widget.onHold(widget.chats[from].id);
        }
      },
      onReorderItem: (from, to) {
        if (from == to) return;
        ref.moveTo(widget.chats[from].id, widget.chats, to);
      },
      proxyDecorator: (child, _, animation) => AnimatedBuilder(
        animation: animation,
        builder: (context, child) => Material(
          elevation: 6 * animation.value,
          color: Colors.transparent,
          child: child,
        ),
        child: child,
      ),
      itemBuilder: (context, i) {
        final chat = widget.chats[i];
        return Semantics(
          key: ValueKey(chat.id),
          customSemanticsActions: {
            CustomSemanticsAction(label: l10n.inboxMenuPeek): () =>
                widget.onHold(chat.id),
            if (i > 0)
              CustomSemanticsAction(label: l10n.inboxMenuMoveUp): () =>
                  ref.movePin(chat.id, widget.chats, by: -1),
            if (i < count - 1)
              CustomSemanticsAction(label: l10n.inboxMenuMoveDown): () =>
                  ref.movePin(chat.id, widget.chats, by: 1),
          },
          child: _PinDragStart(
            index: i,
            onDown: (touch) => _byTouch = touch,
            child: widget.rowBuilder(i),
          ),
        );
      },
    );
  }
}

/// Starts a drag of the row at [index]: at once for a mouse's main button,
/// after a hold for a finger or a pen.
class _PinDragStart extends StatelessWidget {
  const _PinDragStart({
    required this.index,
    required this.onDown,
    required this.child,
  });

  final int index;
  final ValueChanged<bool> onDown;
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      final mouse =
          event.kind == PointerDeviceKind.mouse ||
          event.kind == PointerDeviceKind.trackpad;
      if (mouse && event.buttons != kPrimaryButton) return;
      onDown(!mouse);
      SliverReorderableList.maybeOf(context)?.startItemDragReorder(
        index: index,
        event: event,
        recognizer: mouse
            ? ImmediateMultiDragGestureRecognizer(debugOwner: this)
            : DelayedMultiDragGestureRecognizer(debugOwner: this),
      );
    },
    child: child,
  );
}
