import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/first_start_page.dart';
import '../../app/first_steps.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import 'inbox_note.dart';

void _putAway(WidgetRef ref) {
  AfterConnecting(ref.read(storesProvider).settings).endSteps();
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Above the chats after the first messenger is connected: how far the first
/// steps are, and the way to them. It goes once they are done.
class FirstStepsNote extends ConsumerWidget {
  const FirstStepsNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final steps = ref.watch(firstStepsProvider)?.steps;
    if (steps == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    return InboxNote(
      icon: Icons.checklist_rounded,
      title: l10n.firstStepsTitle,
      body: l10n.firstStepsProgress(
        steps.values.where((done) => done).length,
        steps.length,
      ),
      action: l10n.firstStepsAction,
      onAction: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const FirstStepsScreen())),
      onClose: () => _putAway(ref),
    );
  }
}

/// The few things worth doing first, each with whether it is done.
class FirstStepsScreen extends ConsumerStatefulWidget {
  const FirstStepsScreen({super.key});

  @override
  ConsumerState<FirstStepsScreen> createState() => _FirstStepsScreenState();
}

class _FirstStepsScreenState extends ConsumerState<FirstStepsScreen> {
  FirstSteps? _last;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = ref.watch(firstStepsProvider);
    if (now != null) _last = now;
    final first = _last;
    // With the last of them done there is no card any more; here they all
    // stand with their tick.
    bool isDone(FirstStep step) => now == null || now.steps[step]!;
    final parts = ref.watch(afterConnectingPartsProvider);
    void open(Widget page) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));

    return FirstStartPage(
      onBack: () => Navigator.of(context).pop(),
      onSkip: () {
        Navigator.of(context).pop();
        _putAway(ref);
      },
      title: l10n.firstStepsTitle,
      lead: l10n.firstStepsLead,
      actions: const [],
      children: [
        if (first != null && parts != null)
          Container(
            padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
            decoration: BoxDecoration(
              color: context.colors.surfaceContainerLow,
              borderRadius: WeftRadius.allLg,
            ),
            child: Column(
              children: [
                for (final step in first.steps.keys)
                  switch (step) {
                    FirstStep.connect => _StepRow(
                      icon: Icons.forum_rounded,
                      title: l10n.firstStepsConnect,
                      body: l10n.bridgeFlowConnected(
                        first.connected.first.label,
                      ),
                      done: true,
                    ),
                    FirstStep.quiet => _StepRow(
                      icon: Icons.notifications_off_rounded,
                      title: l10n.firstStepsQuiet,
                      body: l10n.firstStepsQuietBody(
                        (first.quiet?.app.network ?? first.connected.first)
                            .label,
                      ),
                      done: isDone(step),
                      onTap: first.quiet == null
                          ? null
                          : () => open(parts.quietApp(first.quiet!)),
                    ),
                    FirstStep.recoveryKey => _StepRow(
                      icon: Icons.lock_rounded,
                      title: l10n.firstStepsKey,
                      body: l10n.firstStepsKeyBody,
                      done: isDone(step),
                      onTap: () => open(parts.recoveryKey(context)),
                    ),
                    FirstStep.next => _StepRow(
                      icon: Icons.add_link_rounded,
                      title: l10n.firstStepsNext,
                      body: l10n.firstStepsNextBody,
                      done: isDone(step),
                      onTap: () => open(parts.messengers(context)),
                    ),
                  },
              ],
            ),
          ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.done,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool done;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.sm,
      ),
      child: Row(
        children: [
          if (done)
            SizedBox(
              width: 36,
              child: Icon(
                Icons.check_circle_rounded,
                size: 28,
                color: context.palette.online,
              ),
            )
          else
            GuideTile.icon(icon),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: context.text.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  body,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null && !done)
            WeftMirroredIcon(
              Icons.chevron_right_rounded,
              size: 20,
              color: context.colors.onSurfaceVariant,
            ),
        ],
      ),
    );
    if (done || onTap == null) {
      return MergeSemantics(
        child: Semantics(
          value: done ? context.l10n.commonDone : null,
          child: row,
        ),
      );
    }
    return WeftFocusable(
      onTap: onTap,
      label: semanticsSentence([title, body]),
      child: row,
    );
  }
}
