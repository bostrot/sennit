import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/first_start_page.dart';
import '../../app/first_steps.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/notifications/call_apps.dart';
import 'call_apps_screen.dart' show callAppHowTo;

/// How to silence one messenger's own app without missing its calls, right
/// after it was connected: Sennit brings the messages, the app keeps ringing.
///
/// Android opens the page with that app's switches. An iPhone app can only
/// open the other app, so there the steps say where to go in it.
class QuietAppScreen extends ConsumerWidget {
  const QuietAppScreen({super.key, required this.app});

  final InstalledCallApp app;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final network = app.app.network;
    final name = network.label;
    final settings = ref.watch(callAppSettingsProvider);
    final package = settings.canOpen ? app.package : null;

    Future<void> open() async {
      var opened = false;
      try {
        opened = package != null
            ? await settings.open(package)
            : await launchUrl(
                Uri.parse('${app.app.scheme}://'),
                mode: LaunchMode.externalApplication,
              );
      } on PlatformException {
        // Said below.
      }
      if (!opened && context.mounted) {
        showWeftMessage(
          context,
          package != null
              ? l10n.callAppsOpenFailed
              : l10n.phoneAwayNotHere(name),
        );
      }
    }

    void done() {
      final settings = ref.read(storesProvider).settings;
      AfterConnecting(settings).noteQuietDone();
      ref.read(settingsRevisionProvider.notifier).bump();
      Navigator.of(context).pop();
    }

    return FirstStartPage(
      onSkip: () => Navigator.of(context).pop(),
      mark: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          NetworkGlyph(network: network, size: 48, semanticsLabel: ''),
          const SizedBox(width: WeftSpace.sm),
          GuideTile.icon(Icons.notifications_off_rounded, size: 48),
        ],
      ),
      title: l10n.quietAppTitle,
      lead: l10n.quietAppLead(name),
      actions: [
        FilledButton.icon(
          onPressed: open,
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: Text(
            package != null
                ? l10n.quietAppOpenAndroid(name)
                : l10n.phoneAwayAction(name),
          ),
        ),
        TextButton(onPressed: done, child: Text(l10n.commonDone)),
      ],
      children: [
        GuideSteps([
          if (package != null) ...[
            (
              title: l10n.quietAppTapBelow,
              hint: l10n.quietAppTapBelowHint(name),
            ),
            (title: l10n.quietAppOffAndroid, hint: l10n.quietAppOffAndroidHint),
            (
              title: l10n.quietAppCallsAndroid,
              hint: l10n.quietAppCallsAndroidHint,
            ),
          ] else ...[
            (title: l10n.phoneAwayAction(name), hint: l10n.quietAppOpenHint),
            (title: l10n.quietAppOffIphone, hint: callAppHowTo(l10n, network)),
            (
              title: l10n.quietAppCallsIphone,
              hint: l10n.quietAppCallsIphoneHint(name),
            ),
          ],
        ]),
        const SizedBox(height: WeftSpace.lg),
        FirstStartNote(
          icon: Icons.call_rounded,
          text: l10n.quietAppCallNote(name),
        ),
      ],
    );
  }
}
