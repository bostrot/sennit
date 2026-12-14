import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/stores.dart';

/// The narrowest the conversation list gets beside an open chat: the header's
/// buttons and a row's name, preview and time still fit.
const double kInboxListMinWidth = 280;

/// The narrowest the open chat gets: a bubble still holds a sentence.
const double kInboxDetailMinWidth = 360;

/// The list's share of the room when nobody has dragged the divider — the
/// two-to-three split the panes always had.
const double kInboxListDefaultFraction = 0.4;

/// The conversation list's width in a two-pane window whose list and chat
/// share [room] (the divider not included).
///
/// [preferred] is what the reader dragged to, or null for the default split.
/// It is kept as asked and only squeezed here, so narrowing the window and
/// widening it again gives back the width they chose.
double inboxListWidth({required double room, double? preferred}) {
  final width = preferred ?? room * kInboxListDefaultFraction;
  final max = math.max(kInboxListMinWidth, room - kInboxDetailMinWidth);
  // A window too narrow for both minimums keeps the list at its minimum and
  // gives the chat the rest, rather than letting either collapse — and never
  // more than there is.
  return math.max(0, math.min(width.clamp(kInboxListMinWidth, max), room));
}

/// The conversation list and the open chat side by side, with a divider that
/// can be dragged to share the width between them.
///
/// The dragged width is kept per device and restored on the next start.
/// Double-clicking the divider goes back to the default split.
class InboxSplit extends ConsumerStatefulWidget {
  const InboxSplit({super.key, required this.list, required this.detail});

  final Widget list;
  final Widget detail;

  @override
  ConsumerState<InboxSplit> createState() => _InboxSplitState();
}

class _InboxSplitState extends ConsumerState<InboxSplit> {
  static const double _dividerWidth = 1;

  /// How far either side of the divider a pointer can grab it.
  static const double _grab = 4;

  double? _preferred;

  /// The width last drawn, which a drag starts from: the stored preference may
  /// be wider than the window currently allows.
  double _drawn = 0;

  bool _hovered = false;
  bool _dragging = false;

  WeftStores? get _stores {
    try {
      return ref.read(storesProvider);
    } on Object catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    final stored = _stores?.settings.getDouble(WeftSettings.inboxLastListWidth);
    // A value from another build, or typed in by hand, is trusted only as far
    // as being a width.
    if (stored != null && stored.isFinite && stored > 0) _preferred = stored;
  }

  /// The width the list and the chat last shared.
  double _room = 0;

  void _drag(double delta) {
    setState(() {
      // Held to what fits now, so dragging past a minimum and back moves the
      // divider at once rather than after the overshoot is undone.
      _drawn = inboxListWidth(room: _room, preferred: _drawn + delta);
      _preferred = _drawn;
    });
  }

  void _save() {
    final stores = _stores;
    final value = _preferred;
    if (stores == null) return;
    if (value == null) {
      stores.settings.remove(WeftSettings.inboxLastListWidth);
    } else {
      stores.settings.setDouble(
        WeftSettings.inboxLastListWidth,
        _drawn.roundToDouble(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = _room = constraints.maxWidth - _dividerWidth;
        final width = inboxListWidth(room: room, preferred: _preferred);
        _drawn = width;
        final active = _hovered || _dragging;
        final rtl = Directionality.of(context) == TextDirection.rtl;

        return Stack(
          children: [
            Row(
              children: [
                SizedBox(width: width, child: widget.list),
                VerticalDivider(
                  width: _dividerWidth,
                  color: context.palette.divider,
                ),
                Expanded(child: widget.detail),
              ],
            ),
            PositionedDirectional(
              start: width + _dividerWidth / 2 - _grab,
              width: 2 * _grab,
              top: 0,
              bottom: 0,
              child: MouseRegion(
                key: const ValueKey('inbox-split-divider'),
                cursor: SystemMouseCursors.resizeLeftRight,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  // From where the button went down, so the divider stays
                  // under the pointer instead of lagging it by the slop.
                  dragStartBehavior: DragStartBehavior.down,
                  onHorizontalDragStart: (_) =>
                      setState(() => _dragging = true),
                  // The delta is physical; in a mirrored window dragging the
                  // divider left is what widens the list.
                  onHorizontalDragUpdate: (details) =>
                      _drag(rtl ? -details.delta.dx : details.delta.dx),
                  onHorizontalDragEnd: (_) {
                    setState(() => _dragging = false);
                    _save();
                  },
                  onHorizontalDragCancel: () =>
                      setState(() => _dragging = false),
                  onDoubleTap: () {
                    setState(() => _preferred = null);
                    _save();
                  },
                  child: Center(
                    child: AnimatedContainer(
                      duration: context.motion.instant,
                      width: active ? 2 : 0,
                      color: active
                          ? context.colors.primary
                          : Colors.transparent,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
