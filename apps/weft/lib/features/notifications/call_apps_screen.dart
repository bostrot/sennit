import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../app/providers.dart';
import '../../services/notifications/call_apps.dart';

/// The setup worth recommending for the other messengers' own apps: keep them
/// for calls, with their message notifications off.
///
/// Sennit brings the messages, but a WhatsApp or Signal call still rings in
/// WhatsApp or Signal. With both apps notifying, every message arrives twice;
/// with the other app uninstalled, calls stop ringing. Turning off only the
/// other app's message notifications keeps the calls and loses the doubles.
///
/// Lists the connected networks whose apps are on this device, each with the
/// one line that says where the switch is. On Android a button opens that
/// app's notification settings; iOS only ever opens Sennit's own, so there
/// the line is all there is.
///
/// Reached from the first start and from notification settings.
class CallAppsScreen extends ConsumerStatefulWidget {
  const CallAppsScreen({super.key});

  @override
  ConsumerState<CallAppsScreen> createState() => _CallAppsScreenState();
}

class _CallAppsScreenState extends ConsumerState<CallAppsScreen> {
  Set<ChatNetwork>? _asked;
  Future<List<InstalledCallApp>>? _installed;

  Future<List<InstalledCallApp>> _installedFor(Set<ChatNetwork> networks) {
    if (_installed == null || !setEquals(_asked, networks)) {
      _asked = networks;
      _installed = ref.read(callAppSettingsProvider).installed(networks);
    }
    return _installed!;
  }

  Future<void> _open(InstalledCallApp entry) async {
    final opened = await ref.read(callAppSettingsProvider).open(entry.package!);
    if (!opened && mounted) {
      showWeftMessage(context, context.l10n.callAppsOpenFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final networks = {
      for (final entry in ref.watch(availableNetworksProvider)) entry.network,
    };
    final canOpen = ref.watch(callAppSettingsProvider).canOpen;

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.callAppsTitle)),
      body: WeftReadingPane(
        child: FutureBuilder<List<InstalledCallApp>>(
          future: _installedFor(networks),
          builder: (context, snapshot) {
            final apps = snapshot.data ?? const <InstalledCallApp>[];
            final waiting =
                snapshot.connectionState != ConnectionState.done &&
                !snapshot.hasData;
            return ListView(
              padding: const EdgeInsets.all(WeftSpace.lg),
              children: [
                ShortText(
                  l10n.callAppsIntro,
                  more: l10n.callAppsMore,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: WeftSpace.lg),
                for (final entry in apps)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: NetworkGlyph(
                      network: entry.app.network,
                      size: 32,
                      semanticsLabel: '',
                    ),
                    title: Text(entry.app.network.label),
                    subtitle: Text(callAppHowTo(l10n, entry.app.network)),
                    trailing: canOpen && entry.package != null
                        ? TextButton(
                            onPressed: () => _open(entry),
                            child: Text(l10n.callAppsOpenSettings),
                          )
                        : null,
                  ),
                if (apps.isNotEmpty && canOpen) ...[
                  const SizedBox(height: WeftSpace.sm),
                  Text(
                    l10n.callAppsAndroidHint,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
                if (apps.isEmpty && !waiting)
                  Text(
                    l10n.callAppsNone,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Where the switch is in [network]'s own app, in one line.
String callAppHowTo(AppL10n l10n, ChatNetwork network) => switch (network) {
  ChatNetwork.whatsapp => l10n.callAppsHowWhatsapp,
  ChatNetwork.signal => l10n.callAppsHowSignal,
  ChatNetwork.telegram => l10n.callAppsHowTelegram,
  _ => l10n.callAppsHowOther,
};
