import 'package:flutter/material.dart';

import '../surface.dart';
import '../tap_target.dart';
import '../tokens.dart';
import 'floating_surface.dart';

/// A notice under a conversation's bar: a rounded card in line with the bar's
/// own pills, opaque because messages may run underneath.
class WeftNoticeCard extends StatelessWidget {
  const WeftNoticeCard({
    super.key,
    this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
    required this.child,
  });

  /// Null is the colour of the pills.
  final Color? color;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mac = context.isMac;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: mac ? WeftSpace.lg : WeftSpace.md,
        vertical: WeftSpace.xs,
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          // As wide as the messages, where a window is wider than those.
          constraints: BoxConstraints(
            minHeight: kWeftMinTapTarget,
            maxWidth: mac
                ? MacMetrics.readingColumn - 2 * WeftSpace.lg
                : double.infinity,
          ),
          child: WeftFloatingSurface(
            color: color,
            child: Padding(
              padding: padding,
              child: Center(heightFactor: 1, child: child),
            ),
          ),
        ),
      ),
    );
  }
}
