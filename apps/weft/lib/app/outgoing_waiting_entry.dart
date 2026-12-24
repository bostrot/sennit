import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import 'chat_opener.dart';
import 'localisation.dart';
import 'outgoing_requests.dart';

/// "Waiting for your OK", above the conversations while a program connected
/// to the MCP server wants to write to somebody. Gone with the last answer.
class OutgoingWaitingEntry extends ConsumerWidget {
  const OutgoingWaitingEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref.watch(waitingRequestsProvider).length;
    if (waiting == 0) return const SizedBox.shrink();
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: WeftFocusable(
        key: const ValueKey('outgoing-waiting-entry'),
        button: true,
        label: semanticsSentence([
          l10n.outgoingWaitingHeader,
          l10n.outgoingWaitingCount(waiting),
        ]),
        onTap: ref.watch(scheduledOpenerProvider),
        borderRadius: WeftRadius.allMd,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.md,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: context.colors.surfaceContainerHigh,
            borderRadius: WeftRadius.allMd,
          ),
          child: Row(
            children: [
              Icon(
                Icons.pending_actions_rounded,
                size: 20,
                color: context.colors.primary,
              ),
              const SizedBox(width: WeftSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.outgoingWaitingHeader,
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      l10n.outgoingWaitingCount(waiting),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}
