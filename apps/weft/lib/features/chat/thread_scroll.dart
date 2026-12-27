import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Scrolls a conversation, and can keep the reader's place while rows are put
/// in further down.
///
/// The list is reversed and its offset counted from the newest message, so
/// anything put in below the reader pushes away what they are reading.
/// [holdPlace] remembers the lowest message on screen, and the next layout
/// starts from that one, where it was.
class ThreadScrollController extends ScrollController {
  /// Finds the row a message is in now.
  int? Function(String eventId)? rowOf;

  /// Keeps the lowest message on screen where it is through the next layout.
  /// [drawn] are the messages the list shows now.
  ///
  /// At the newest message there is nothing to keep: what comes in below is
  /// what the reader wants to see.
  void holdPlace(Iterable<String> drawn) {
    if (!hasClients) return;
    (position as _ThreadScrollPosition).holdPlace(drawn, rowOf);
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ThreadScrollPosition(
    this,
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
  );
}

class _ThreadScrollPosition extends ScrollPositionWithSingleContext {
  _ThreadScrollPosition(
    this._controller, {
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
  });

  final ThreadScrollController _controller;

  /// The message held, its row then, and how far up its lower edge is.
  ({String eventId, int row, double above})? _held;

  /// What a row put in is taken for until somebody scrolls there. Rather too
  /// much: at the newest message the list drops what is left over without
  /// anything moving on screen, but it cannot make up for too little.
  static const double _rowHeight = 400;

  void holdPlace(Iterable<String> drawn, int? Function(String eventId)? rowOf) {
    _held = null;
    if (rowOf == null || !hasPixels || pixels <= 1) return;
    final list = _list();
    if (list == null) return;
    final ids = <int, String>{};
    for (final id in drawn) {
      if (rowOf(id) case final index?) ids[index] = id;
    }
    // The lowest one shown down to its lower edge; else, of a message higher
    // than the screen, that one.
    for (var row = list.firstChild; row != null; row = list.childAfter(row)) {
      final at = list.childScrollOffset(row);
      final id = ids[list.indexOf(row)];
      // Another row than a message, as the line that says somebody types.
      if (at == null || id == null) continue;
      final top = at + row.size.height;
      // Empty: folded into the row of another.
      if (row.size.height == 0 || top <= pixels) continue;
      if (at >= pixels + viewportDimension) return;
      if (at >= pixels || _held == null) {
        _held = (eventId: id, row: list.indexOf(row), above: at - pixels);
      }
      if (at >= pixels) return;
    }
  }

  RenderSliverList? _list() {
    RenderSliverList? found;
    void look(RenderObject object) {
      if (found != null) return;
      if (object is RenderSliverList) {
        found = object;
      } else {
        object.visitChildren(look);
      }
    }

    final object = context.notificationContext?.findRenderObject();
    if (object != null) look(object);
    return found;
  }

  /// The first thing a layout does, with the rows in their new order already.
  @override
  bool applyViewportDimension(double viewportDimension) {
    final held = _held;
    _held = null;
    if (held != null) _startAt(held);
    return super.applyViewportDimension(viewportDimension);
  }

  /// Gives the row held an offset that leaves room for those put in below it,
  /// and scrolls along. A list goes on from the first row that has an offset.
  void _startAt(({String eventId, int row, double above}) held) {
    final list = _list();
    final target = _controller.rowOf?.call(held.eventId);
    if (list == null || target == null || target <= held.row) return;
    final before = <RenderBox>[];
    for (var row = list.firstChild; row != null; row = list.childAfter(row)) {
      if (list.indexOf(row) != target) {
        before.add(row);
        continue;
      }
      correctPixels(pixels + (target - held.row) * _rowHeight);
      _place(row, pixels + held.above);
      for (final row in before) {
        _place(row, null);
      }
      return;
    }
  }

  void _place(RenderBox row, double? offset) =>
      (row.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
          offset;
}
