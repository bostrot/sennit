import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'chat_body.dart';

/// Caps how wide the thread is allowed to run, and centres what is left.
///
/// A pass-through when [enabled] is false, so the phone's full-bleed timeline
/// is untouched and there is no second layout to keep in step with this one.
class ChatReadingColumn extends StatelessWidget {
  const ChatReadingColumn({
    super.key,
    required this.enabled,
    this.overlay,
    required this.child,
  });

  final bool enabled;

  /// Floats over the bottom trailing corner of [child], on both surfaces.
  final Widget? overlay;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final overlay = this.overlay;
    final column = overlay == null
        ? child
        : Stack(
            children: [
              child,
              PositionedDirectional(
                end: WeftSpace.lg,
                bottom: WeftSpace.md + ChatInsets.of(context).bottom,
                child: overlay,
              ),
            ],
          );
    if (!enabled) return column;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: MacMetrics.readingColumn),
        child: column,
      ),
    );
  }
}
