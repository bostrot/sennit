import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// The small "Pro" mark a locked settings row carries instead of its chevron.
class ProBadge extends StatelessWidget {
  const ProBadge({super.key, this.on});

  /// The colours of the card it is on, where the theme's own would not show.
  final WeftTodoTone? on;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.sm,
        vertical: WeftSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: on?.strong ?? colors.primaryContainer,
        borderRadius: BorderRadius.circular(WeftSpace.sm),
      ),
      child: Text(
        context.l10n.proBadge,
        style: context.text.labelSmall?.copyWith(
          color: on?.onStrong ?? colors.onPrimaryContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
