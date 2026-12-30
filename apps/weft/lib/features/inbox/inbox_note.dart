import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// A row above the chats that says one thing once, with at most one button and
/// a way to put it away.
class InboxNote extends StatelessWidget {
  const InboxNote({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.action,
    this.onAction,
    required this.onClose,
    this.actionKey,
    this.closeKey,
  });

  final IconData icon;
  final String title;
  final String body;

  /// Null when there is nothing to do about it here.
  final String? action;

  /// Null while it is at work.
  final VoidCallback? onAction;
  final VoidCallback onClose;
  final Key? actionKey;
  final Key? closeKey;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: WeftSpace.lg,
      vertical: WeftSpace.xs,
    ),
    child: Container(
      padding: const EdgeInsetsDirectional.only(start: WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerHigh,
        borderRadius: WeftRadius.allMd,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Icon(icon, size: 20, color: context.colors.primary),
          ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: WeftSpace.sm),
                Text(
                  title,
                  style: context.text.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  body,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
                // Its label in line with the text above it.
                if (action case final action?)
                  TextButton(
                    key: actionKey,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsetsDirectional.only(
                        end: WeftSpace.md,
                      ),
                      alignment: AlignmentDirectional.centerStart,
                    ),
                    onPressed: onAction,
                    child: Text(action),
                  )
                else
                  const SizedBox(height: WeftSpace.sm),
              ],
            ),
          ),
          IconButton(
            key: closeKey,
            onPressed: onClose,
            tooltip: context.l10n.commonClose,
            color: context.colors.onSurfaceVariant,
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ),
    ),
  );
}
