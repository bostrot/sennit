import 'dart:ui' show SemanticsRole;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../app/usage_question.dart';
import '../../services/analytics/usage_consent.dart';

/// Asks once whether Sennit may count how it is used:
/// somebody who had the app before this question. A new install has it as the
/// last page of the first start.
///
/// Each device asks for itself, unless the account has an answer to the
/// question from before. Dismissing the dialog is a "no" — the switch stays
/// off and the question is not put again; Settings → Privacy is where to
/// change it.
///
/// Returns whether the dialog was shown.
Future<bool> askUsageStatsOnce(
  BuildContext context,
  SettingsStore settings, {
  required VoidCallback onChanged,
}) async {
  if (UsageConsent.answered(settings)) return false;
  // Open is asked. An answer given in Settings meanwhile stands when this is
  // closed without one.
  answerUsageStats(settings, allowed: false);
  final allowed = await showDialog<bool>(
    context: context,
    builder: (_) => const UsageStatsConsentDialog(),
  );
  if (allowed != null) answerUsageStats(settings, allowed: allowed);
  onChanged();
  return true;
}

/// The same for the chat list. Opens before anything else can happen.
Future<void> askUsageStatsInChatList(BuildContext context, Ref ref) =>
    askUsageStatsOnce(
      context,
      ref.read(storesProvider).settings,
      onChanged: ref.read(settingsRevisionProvider.notifier).bump,
    );

/// The question itself, with all that is sent.
class UsageStatsConsentDialog extends StatelessWidget {
  const UsageStatsConsentDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = context.theme;
    final title =
        theme.dialogTheme.titleTextStyle ?? context.text.headlineSmall;
    // Not an AlertDialog: that keeps its title and buttons in place, which on
    // a small screen with large text leaves the question no room.
    return Dialog(
      semanticsRole: SemanticsRole.alertDialog,
      insetPadding: const EdgeInsets.all(WeftSpace.xl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 448),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Large text needs the room more.
              if (MediaQuery.textScalerOf(context).scale(10) <= 14) ...[
                Icon(Icons.insights_outlined, color: context.colors.secondary),
                const SizedBox(height: WeftSpace.lg),
              ],
              Semantics(
                // An iPhone reads the title anyway, and would twice.
                namesRoute: defaultTargetPlatform != TargetPlatform.iOS,
                header: true,
                child: Text(
                  l10n.usageStatsConsentTitle,
                  style: title,
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: WeftSpace.lg),
              Text(
                l10n.usageStatsConsentBody,
                style:
                    theme.dialogTheme.contentTextStyle ??
                    context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: openUsageStatsPolicy,
                  child: Text(l10n.usageStatsConsentPolicy),
                ),
              ),
              const SizedBox(height: WeftSpace.lg),
              UsageAnswers(
                onAnswer: ({required allowed}) =>
                    Navigator.of(context).pop(allowed),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
