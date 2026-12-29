import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/analytics/daily_count.dart';
import '../../services/backup/backup_service.dart' show kSennitVersion;

/// Where the privacy policy says what usage statistics contain.
final Uri kUsageStatsPolicy = Uri.parse(
  'https://erictrenkel.com/apps/sennit/privacy.html#analytics',
);

/// Asks once whether Sennit may count this device, as this version on [system].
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
  required String system,
  required VoidCallback onChanged,
}) async {
  if (UsageConsent.answered(settings)) return false;
  // Open is asked. An answer given in Settings meanwhile stands when this is
  // closed without one.
  answerUsageStats(settings, allowed: false);
  final allowed = await showDialog<bool>(
    context: context,
    builder: (_) => UsageStatsConsentDialog(system: system),
  );
  if (allowed != null) answerUsageStats(settings, allowed: allowed);
  onChanged();
  return true;
}

/// The same for the chat list, whose turn it is only once the system's name is
/// known. Opens before anything else can happen.
Future<void> askUsageStatsInChatList(BuildContext context, Ref ref) =>
    askUsageStatsOnce(
      context,
      ref.read(storesProvider).settings,
      system:
          ref.read(systemLabelProvider).value ??
          systemLabel(defaultTargetPlatform, null),
      onChanged: ref.read(settingsRevisionProvider.notifier).bump,
    );

/// The question itself: all that is sent, and two answers of equal weight, so
/// neither looks like the one expected.
class UsageStatsConsentDialog extends StatelessWidget {
  const UsageStatsConsentDialog({super.key, required this.system});

  /// This system with its main version number, "Android 16".
  final String system;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      icon: const Icon(Icons.insights_outlined),
      title: Text(l10n.usageStatsConsentTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.usageStatsConsentBody(kSennitVersion, system)),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => launchUrl(
                  kUsageStatsPolicy,
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(l10n.usageStatsConsentPolicy),
              ),
            ),
          ],
        ),
      ),
      actions: [
        // Same width and, when one label wraps, the same height.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: FilledButton.tonal(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(l10n.usageStatsConsentDecline),
                ),
              ),
              const SizedBox(width: WeftSpace.sm),
              Expanded(
                child: FilledButton.tonal(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(l10n.usageStatsConsentAllow),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
