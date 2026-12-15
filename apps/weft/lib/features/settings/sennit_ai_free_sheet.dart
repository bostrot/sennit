import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../services/ai/sennit_ai.dart';
import 'pro_screen.dart' show pushProScreen;

/// The step before Sennit AI's free requests: what is sent where, what the
/// free requests cover, and a button to turn them on. Nothing is sent to
/// Sennit AI until the user presses it; then the account's free key is
/// fetched and Sennit AI becomes where the AI features run.
Future<void> offerSennitAiFree(BuildContext context, WidgetRef ref) async {
  final yes = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => const _FreeSheet(),
  );
  if (yes != true || !context.mounted) return;
  final result = await turnOnSennitAiFree(ref);
  if (!context.mounted) return;
  final l10n = context.l10n;
  showWeftMessage(context, switch (result) {
    SennitAiFreeResult.on => l10n.sennitAiFreeTurnedOn,
    SennitAiFreeResult.notOffered => l10n.sennitAiFreeNotOffered,
    SennitAiFreeResult.unavailable => l10n.sennitAiCheckoutUnavailable,
  });
}

class _FreeSheet extends StatelessWidget {
  const _FreeSheet();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          key: const ValueKey('sennit-ai-free-sheet'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.sennitAiFreeSheetTitle,
                style: context.text.titleLarge,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Text(l10n.sennitAiFreeSheetBody, style: context.text.bodyMedium),
            const SizedBox(height: WeftSpace.sm),
            Text(l10n.sennitAiFreeSheetLimits, style: context.text.bodyMedium),
            const SizedBox(height: WeftSpace.lg),
            FilledButton(
              key: const ValueKey('sennit-ai-free-turn-on'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.sennitAiFreeTurnOn),
            ),
            const SizedBox(height: WeftSpace.sm),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonNotNow),
            ),
          ],
        ),
      ),
    );
  }
}

/// On the Sennit AI card while it runs on free requests: how many are left
/// this month, and the trial.
class SennitAiFreeStatus extends ConsumerWidget {
  const SennitAiFreeStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final free = ref.watch(sennitAiFreeUsageProvider).value;
    final style = context.text.labelMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Column(
      key: const ValueKey('sennit-ai-free-status'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (free != null) ...[
          Text(_line(l10n, free), style: style),
          const SizedBox(height: WeftSpace.xs),
          LinearProgressIndicator(
            value: free.limit == 0 ? 1 : free.used / free.limit,
          ),
        ] else
          Text(l10n.sennitAiFreeOn, style: style),
        TextButton(
          key: const ValueKey('ai-try-trial'),
          onPressed: () => pushProScreen(context, preferYearly: true),
          child: Text(l10n.sennitAiTryTrial),
        ),
      ],
    );
  }

  static String _line(AppL10n l10n, SennitAiFree free) {
    if (free.remaining > 0) return l10n.sennitAiFreeLeft(free.remaining);
    final resets = free.resetsAt;
    return resets == null
        ? l10n.sennitAiFreeUsedUp
        : l10n.sennitAiFreeUsedUpUntil(DateFormat.MMMMd().format(resets));
  }
}
