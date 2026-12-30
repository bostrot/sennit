import 'package:flutter/material.dart';

import '../theme.dart';

/// What a control that floats over the messages stands on: a round button or
/// a pill, always opaque, with an edge under high contrast.
class WeftFloatingSurface extends StatelessWidget {
  const WeftFloatingSurface({
    super.key,
    this.radius = const BorderRadius.all(Radius.circular(24)),
    this.focusNode,
    this.color,
    required this.child,
  });

  /// Half a pill's height, so one that grows to several lines keeps the
  /// corners it had on one.
  final BorderRadius radius;

  /// The node of a field inside; while it has the focus the surface wears the
  /// ring the field itself has no room for.
  final FocusNode? focusNode;

  /// Opaque. Null is the colour every floating control has.
  final Color? color;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final node = focusNode;
    if (node == null) return _surface(context, focused: false);
    return ListenableBuilder(
      listenable: node,
      builder: (context, _) => _surface(context, focused: node.hasFocus),
    );
  }

  Widget _surface(BuildContext context, {required bool focused}) => Material(
    color: color ?? context.colors.surfaceContainerHigh,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: radius,
      side: focused
          ? BorderSide(color: context.palette.focusRing, width: 2)
          : MediaQuery.highContrastOf(context)
          ? BorderSide(color: context.colors.onSurface, width: 1.5)
          : BorderSide.none,
    ),
    child: child,
  );
}
